-- ENT: cortes privados y aislados del cierre U+ y de conexión.
create table seguimiento_escuela.ent_cortes (
 id uuid primary key default gen_random_uuid(),
 periodo text not null check(periodo ~ '^20[0-9]{2}-(0[1-9]|10)$'),
 corte date not null,
 tipo text not null check(tipo in ('general','detalle')),
 huella bytea not null,
 filas jsonb not null check(jsonb_typeof(filas)='array'),
 creado_por uuid not null,
 creado timestamptz not null default clock_timestamp(),
 unique(periodo,corte,tipo,huella)
);
alter table seguimiento_escuela.ent_cortes enable row level security;
revoke all on seguimiento_escuela.ent_cortes from public,anon,authenticated;
create function public.seguimiento_ent(accion text,datos jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u jsonb; p text; d date; t text; cid uuid; arr jsonb; payload jsonb; h bytea; a jsonb; k text;
begin
 if auth.uid() is null then raise exception 'Autenticación requerida' using errcode='42501';end if;
 u:=public.seguimiento_academico('inicio','{}'::jsonb);
 if u->>'role' is distinct from 'Dirección' then raise exception 'Acción reservada a Dirección' using errcode='42501';end if;
 if accion='historial' then
  return coalesce((select jsonb_agg(jsonb_build_object('id',c.id,'periodo',c.periodo,'corte',c.corte,'tipo',c.tipo,'creado',c.creado,'filas',jsonb_array_length(c.filas)) order by c.corte desc,c.creado desc) from seguimiento_escuela.ent_cortes c),'[]'::jsonb);
 end if;
 if accion='leer' then
  cid:=(datos->>'id')::uuid;
  select c.periodo,c.corte,c.tipo,c.filas into p,d,t,arr from seguimiento_escuela.ent_cortes c where c.id=cid;
  if not found then raise exception 'Corte ENT inexistente';end if;
  return jsonb_build_object('periodo',p,'corte',d,'tipo',t,'rows',arr);
 end if;
 if accion<>'importar' then raise exception 'Acción inválida';end if;
 p:=datos->>'periodo';d:=(datos->>'corte')::date;t:=datos->>'tipo';arr:=datos->'rows';
 if p is null or p !~ '^20[0-9]{2}-(0[1-9]|10)$' or d is null or extract(year from d)::int<>left(p,4)::int or d>(now() at time zone 'America/Santiago')::date or t is null or t not in ('general','detalle') or jsonb_typeof(arr) is distinct from 'array' then raise exception 'Período, corte, tipo o filas inválidos';end if;
 if jsonb_array_length(arr) not between 1 and 50000 then raise exception 'Cantidad de filas inválida';end if;
 for a in select value from jsonb_array_elements(arr) loop
  if jsonb_typeof(a) is distinct from 'object' or coalesce(a->>'rut','') !~ '^[0-9]{1,9}-[0-9K]$' or coalesce(length(a->>'career'),0) not between 1 and 250 or coalesce(length(a->>'subject'),0) not between 1 and 250 or coalesce(a->>'state','') not in ('rindio','no_rindio','no_obligado','desconocido') then raise exception 'Identificación o estado ENT inválidos';end if;
  foreach k in array array['name','careerCode','site','modality','subjectCode','section','application','stateOriginal','unit','criterion','question'] loop
   if jsonb_typeof(a->k) is distinct from 'string' or length(a->>k)>250 then raise exception 'Campo ENT inválido';end if;
  end loop;
  if jsonb_typeof(a->'description') is distinct from 'string' or length(a->>'description')>1000 then raise exception 'Descripción inválida';end if;
  foreach k in array array['obtained','entered','official'] loop
   if jsonb_typeof(a->k) is distinct from 'null' then
    if jsonb_typeof(a->k) is distinct from 'number' or (a->>k)::numeric not between 0 and 7 then raise exception 'Nota ENT inválida';end if;
   end if;
  end loop;
  if t='detalle' then
   if length(a->>'criterion')=0 or jsonb_typeof(a->'max') is distinct from 'number' or (a->>'max')::numeric<=0 or (a->>'max')::numeric>1000000 then raise exception 'Criterio o puntaje máximo inválido';end if;
   if jsonb_typeof(a->'score') is distinct from 'null' then
    if jsonb_typeof(a->'score') is distinct from 'number' or (a->>'score')::numeric not between 0 and (a->>'max')::numeric then raise exception 'Puntaje obtenido inválido';end if;
   end if;
  else
   if a->'max' is distinct from 'null'::jsonb or a->'score' is distinct from 'null'::jsonb or a->>'criterion'<>'' or a->>'question'<>'' or a->>'unit'<>'' then raise exception 'No mezcle detalle con resultados generales';end if;
  end if;
 end loop;
 if exists(select 1 from jsonb_array_elements(arr) x group by x->>'rut',coalesce(nullif(x->>'careerCode',''),x->>'career'),coalesce(nullif(x->>'subjectCode',''),x->>'subject'),x->>'section',x->>'application',x->>'unit',x->>'criterion',x->>'question' having count(*)>1) then raise exception 'Filas ENT duplicadas';end if;
 -- Solo campos permitidos; la planilla y los contactos no salen del navegador.
 select jsonb_agg(jsonb_build_object('rut',x->>'rut','name',x->>'name','career',x->>'career','careerCode',x->>'careerCode','site',x->>'site','modality',x->>'modality','subject',x->>'subject','subjectCode',x->>'subjectCode','section',x->>'section','application',x->>'application','state',x->>'state','stateOriginal',x->>'stateOriginal','unit',x->>'unit','criterion',x->>'criterion','description',x->>'description','question',x->>'question','max',x->'max','score',x->'score','obtained',x->'obtained','entered',x->'entered','official',x->'official') order by x->>'rut',coalesce(nullif(x->>'careerCode',''),x->>'career'),coalesce(nullif(x->>'subjectCode',''),x->>'subject'),x->>'section',x->>'application',x->>'unit',x->>'criterion',x->>'question') into payload from jsonb_array_elements(arr) x;
 h:=sha256(convert_to(payload::text,'UTF8'));
 perform pg_advisory_xact_lock(hashtext('ent'),hashtext(p));
 insert into seguimiento_escuela.ent_cortes(periodo,corte,tipo,huella,filas,creado_por) values(p,d,t,h,payload,auth.uid()) on conflict(periodo,corte,tipo,huella) do nothing returning id into cid;
 if cid is null then select id into cid from seguimiento_escuela.ent_cortes where periodo=p and corte=d and tipo=t and huella=h;end if;
 return jsonb_build_object('id',cid);
end;$$;
revoke all on function public.seguimiento_ent(text,jsonb) from public,anon;
grant execute on function public.seguimiento_ent(text,jsonb) to authenticated;
