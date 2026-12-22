-- Incremento aislado: no altera cierres, fichas, gestiones ni sus RPC.
create table seguimiento_escuela.conexion_cortes (
 id uuid primary key default gen_random_uuid(),
 periodo text not null check(periodo ~ '^20[0-9]{2}-(0[1-9]|10)$'),
 corte date not null,
 huella bytea not null,
 filas jsonb not null check(jsonb_typeof(filas)='array'),
 creado_por uuid not null,
 creado timestamptz not null default now(),
 unique(periodo,corte,huella)
);
create table seguimiento_escuela.conexion_derivaciones (
 periodo text not null, rut text not null, carrera text not null,
 corte_id uuid not null references seguimiento_escuela.conexion_cortes(id),
 responsable text not null, supervisor text, creado timestamptz not null default now(),
 primary key(periodo,rut,carrera)
);
alter table seguimiento_escuela.conexion_cortes enable row level security;
alter table seguimiento_escuela.conexion_derivaciones enable row level security;
revoke all on seguimiento_escuela.conexion_cortes,seguimiento_escuela.conexion_derivaciones from public,anon,authenticated;
-- Único acceso: identidad y rol verificados por el RPC existente. No expone tablas.
create function public.seguimiento_conexion(accion text, datos jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u jsonb; dir boolean; correo text; p text; d date; cid uuid; arr jsonb; payload jsonb; h bytea; n int;
begin
 if auth.uid() is null then raise exception 'Autenticación requerida' using errcode='42501'; end if;
 u:=public.seguimiento_academico('inicio','{}'::jsonb);
 dir:=u->>'role'='Dirección'; correo:=u->>'email';
 if accion='derivaciones' then
  return coalesce((select jsonb_agg(jsonb_build_object('periodo',x.periodo,'rut',x.rut,'carrera',x.carrera,'responsable',x.responsable,'supervisor',x.supervisor,'creado',x.creado) order by x.creado desc)
  from seguimiento_escuela.conexion_derivaciones x where dir or x.responsable=correo or x.supervisor=correo),'[]'::jsonb);
 end if;
 if not dir then raise exception 'Acción reservada a Dirección' using errcode='42501';end if;
 if accion='historial' then
  return coalesce((select jsonb_agg(jsonb_build_object('id',c.id,'periodo',c.periodo,'corte',c.corte,'creado',c.creado,'inscripciones',jsonb_array_length(c.filas)) order by c.corte desc,c.creado desc) from seguimiento_escuela.conexion_cortes c),'[]'::jsonb);
 end if;
 if accion='importar' then
  p:=datos->>'periodo'; d:=(datos->>'corte')::date; arr:=datos->'rows';
  if p is null or p !~ '^20[0-9]{2}-(0[1-9]|10)$' or d is null or extract(year from d)::int<>left(p,4)::int or d>(now() at time zone 'America/Santiago')::date or jsonb_typeof(arr) is distinct from 'array' then raise exception 'Período, corte o filas inválidos'; end if;
  if jsonb_array_length(arr) not between 1 and 25000 then raise exception 'Cantidad de filas inválida';end if;
  if exists(select 1 from jsonb_array_elements(arr) a where coalesce(a->>'rut','') !~ '^[0-9]{1,9}-[0-9K]$' or coalesce(length(a->>'name'),0) not between 1 and 250 or coalesce(length(a->>'career'),0) not between 1 and 250 or coalesce(length(a->>'sede'),0) not between 1 and 100 or coalesce(a->>'course','') !~ ('_'||left(p,4)||'_0?'||right(p,2)::int||'$') or jsonb_typeof(a->'never') is distinct from 'boolean' or jsonb_typeof(a->'risk') is distinct from 'boolean' or jsonb_typeof(a->'reportedRisk') is distinct from 'boolean' or case when a->>'never'='true' then a->'days' is distinct from 'null'::jsonb or a->>'risk'<>'true' else coalesce(a->>'days','') !~ '^[0-9]{1,5}$' or (a->>'risk'='true') is distinct from (case when coalesce(a->>'days','') ~ '^[0-9]{1,5}$' then (a->>'days')::int>=7 else null end) end) then raise exception 'Filas inválidas';end if;
  if exists(select 1 from jsonb_array_elements(arr) a group by a->>'rut',a->>'career',a->>'course' having count(*)>1) then raise exception 'Inscripciones duplicadas'; end if;
  select jsonb_agg(jsonb_build_object('rut',a->>'rut','name',a->>'name','career',a->>'career','sede',a->>'sede','course',a->>'course','days',a->'days','never',a->'never','risk',a->'risk','reportedRisk',a->'reportedRisk') order by a->>'rut',a->>'career',a->>'course') into payload from jsonb_array_elements(arr) a;
  h:=sha256(convert_to(payload::text,'UTF8'));
  perform pg_advisory_xact_lock(hashtext('conexion'),hashtext(p));
  insert into seguimiento_escuela.conexion_cortes(periodo,corte,huella,filas,creado_por) values(p,d,h,payload,auth.uid()) on conflict(periodo,corte,huella) do nothing returning id into cid;
  if cid is null then select id into cid from seguimiento_escuela.conexion_cortes where periodo=p and corte=d and huella=h;end if;
  return jsonb_build_object('id',cid);
 end if;
 cid:=(datos->>'id')::uuid;
 select c.periodo,c.filas into p,arr from seguimiento_escuela.conexion_cortes c where c.id=cid;
 if not found then raise exception 'Corte inexistente';end if;
 if accion='leer' then return jsonb_build_object('periodo',p,'rows',arr);end if;
 if accion='derivar' then
  perform pg_advisory_xact_lock(hashtext('conexion'),hashtext(p));
  if cid is distinct from (select id from seguimiento_escuela.conexion_cortes where periodo=p order by corte desc,creado desc,id desc limit 1) then raise exception 'Seleccione el último corte del período';end if;
  insert into seguimiento_escuela.conexion_derivaciones(periodo,rut,carrera,corte_id,responsable,supervisor)
   select distinct p,a->>'rut',a->>'career',cid,seguimiento_escuela.responsable_carrera(a->>'career'),seguimiento_escuela.supervisor_carrera(a->>'career')
   from jsonb_array_elements(arr) a where a->>'risk'='true'
   and exists(select 1 from seguimiento_escuela.equipo e where e.email=seguimiento_escuela.responsable_carrera(a->>'career') and e.activo and e.user_id is not null)
   on conflict(periodo,rut,carrera) do nothing;
  get diagnostics n=row_count;return jsonb_build_object('created',n);
 end if;
 raise exception 'Acción inválida';
end;$$;
revoke all on function public.seguimiento_conexion(text,jsonb) from public,anon;
grant execute on function public.seguimiento_conexion(text,jsonb) to authenticated;
