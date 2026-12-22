-- Incremento 2: gestiones de conexión separadas de las fichas del cierre.
create table seguimiento_escuela.conexion_gestiones (
 id uuid primary key,
 periodo text not null,
 rut text not null,
 carrera text not null,
 autor text not null,
 fecha timestamptz not null default clock_timestamp(),
 canal text not null check(canal in ('Correo institucional','Llamada','Aula virtual','Reunión','Otro')),
 resultado text not null check(resultado in ('Intento sin respuesta','Contacto efectivo','Seguimiento','Derivado','Cerrado por reconexión','Cerrado por no respuesta','Cierre manual','Reabierto')),
 nota text not null check(length(btrim(nota)) between 3 and 1000),
 proxima date,
 foreign key(periodo,rut,carrera) references seguimiento_escuela.conexion_derivaciones(periodo,rut,carrera)
);
create index conexion_gestiones_caso_fecha_idx on seguimiento_escuela.conexion_gestiones(periodo,rut,carrera,fecha desc,id);
alter table seguimiento_escuela.conexion_gestiones enable row level security;
revoke all on seguimiento_escuela.conexion_gestiones from public,anon,authenticated;
create function public.seguimiento_conexion_gestion(accion text, datos jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u jsonb; dir boolean; correo text; p text; r text; c text; cid uuid; arr jsonb;
 x seguimiento_escuela.conexion_derivaciones%rowtype; ultimo text; v_resultado text; v_nota text; v_canal text; v_proxima date; v_id uuid; v_intentos int; v_actual text;
begin
 if auth.uid() is null then raise exception 'Autenticación requerida' using errcode='42501'; end if;
 u:=public.seguimiento_academico('inicio','{}'::jsonb);
 dir:=u->>'role'='Dirección'; correo:=u->>'email';
 if accion='previsualizar' then
  if not dir then raise exception 'Acción reservada a Dirección' using errcode='42501';end if;
  cid:=(datos->>'id')::uuid;
  select periodo,filas into p,arr from seguimiento_escuela.conexion_cortes where id=cid;
  if not found then raise exception 'Corte inexistente';end if;
  return (with casos as (
   select distinct a->>'rut' rut,a->>'career' carrera,seguimiento_escuela.responsable_carrera(a->>'career') responsable from jsonb_array_elements(arr) a where a->>'risk'='true'
  ), clasificados as (
   select k.*,case when d.rut is not null then 'existente' when exists(select 1 from seguimiento_escuela.equipo e where e.email=k.responsable and e.activo and e.user_id is not null) then 'asignable' else 'sin_responsable' end estado
   from casos k left join seguimiento_escuela.conexion_derivaciones d on d.periodo=p and d.rut=k.rut and d.carrera=k.carrera
  ) select jsonb_build_object('casos',count(*),'personas',count(distinct rut),'asignables',count(*) filter(where estado='asignable'),'existentes',count(*) filter(where estado='existente'),'sinResponsable',count(*) filter(where estado='sin_responsable'),'pendientes',coalesce((select jsonb_agg(jsonb_build_object('carrera',k.carrera,'cantidad',k.n) order by k.carrera) from (select carrera,count(*) n from clasificados where estado='sin_responsable' group by carrera) k),'[]'::jsonb)) from clasificados);
 end if;
 if accion='cola' then
  return coalesce((with visibles as (
   select d.* from seguimiento_escuela.conexion_derivaciones d where dir or d.responsable=correo or d.supervisor=correo
  ), cortes as (
   select distinct on (k.periodo) k.periodo,k.id,k.corte,k.filas from seguimiento_escuela.conexion_cortes k join (select distinct periodo from visibles) v using(periodo) order by k.periodo,k.corte desc,k.creado desc,k.id desc
  ), actual as (
   select k.periodo,a->>'rut' rut,a->>'career' carrera,bool_or(a->>'risk'='true') riesgo,bool_or(a->>'never'='true') nunca,count(*) filter(where a->>'risk'='true') aulas,max((a->>'days')::int) dias,k.corte
   from cortes k cross join lateral jsonb_array_elements(k.filas) a group by k.periodo,a->>'rut',a->>'career',k.corte
  ), inicial as (
   select k.id,a->>'rut' rut,a->>'career' carrera,min(a->>'name') nombre from seguimiento_escuela.conexion_cortes k join (select distinct corte_id from visibles) v on v.corte_id=k.id cross join lateral jsonb_array_elements(k.filas) a group by k.id,a->>'rut',a->>'career'
  )
  select jsonb_agg(jsonb_build_object('periodo',d.periodo,'rut',d.rut,'carrera',d.carrera,'nombre',i.nombre,'responsable',d.responsable,'supervisor',d.supervisor,'creado',d.creado,'corte',a.corte,
   'riesgo',case when a.rut is null then 'Sin registro en último corte' when a.riesgo and a.nunca then 'Nunca conectado a alguna aula' when a.riesgo then 'En riesgo' else 'Sin riesgo actual' end,
   'aulas',a.aulas,'dias',a.dias,'estado',coalesce(g.resultado,'Pendiente'),'plazo',coalesce(g.proxima,seguimiento_escuela.plazo_habil((d.creado at time zone 'America/Santiago')::date,5)), 
   'ficha',case when f.rut is null then null else jsonb_build_object('cerrada',f.cerrado,'vigente',f.vigente) end,
   'puedeGestionar',dir or d.responsable=correo or d.supervisor=correo) order by d.creado desc,d.rut,d.carrera)
   from visibles d left join actual a on a.periodo=d.periodo and a.rut=d.rut and a.carrera=d.carrera
   left join inicial i on i.id=d.corte_id and i.rut=d.rut and i.carrera=d.carrera
   left join seguimiento_escuela.fichas f on f.periodo=d.periodo and f.rut=d.rut and (dir or f.responsable=correo or f.supervisor=correo)
   left join lateral (select e.resultado,e.proxima from seguimiento_escuela.conexion_gestiones e where e.periodo=d.periodo and e.rut=d.rut and e.carrera=d.carrera order by e.fecha desc,e.id desc limit 1) g on true),'[]'::jsonb);
 end if;
 p:=datos->>'periodo'; r:=datos->>'rut'; c:=datos->>'carrera';
 if accion not in ('historial','registrar') then raise exception 'Acción inválida';end if;
 select * into x from seguimiento_escuela.conexion_derivaciones d where d.periodo=p and d.rut=r and d.carrera=c;
 if not found or not (dir or x.responsable=correo or x.supervisor=correo) then raise exception 'Caso no disponible para esta cuenta' using errcode='42501';end if;
 if accion='historial' then
  return coalesce((select jsonb_agg(jsonb_build_object('id',e.id,'autor',e.autor,'fecha',e.fecha,'canal',e.canal,'resultado',e.resultado,'nota',e.nota,'proxima',e.proxima) order by e.fecha desc,e.id desc) from seguimiento_escuela.conexion_gestiones e where e.periodo=p and e.rut=r and e.carrera=c),'[]'::jsonb);
 end if;
 v_id:=(datos->>'id')::uuid; v_resultado:=datos->>'resultado';v_canal:=datos->>'canal';v_nota:=btrim(datos->>'nota');v_proxima:=nullif(datos->>'proxima','')::date;
 if v_id is null or v_resultado is null or v_resultado not in ('Intento sin respuesta','Contacto efectivo','Seguimiento','Derivado','Cerrado por reconexión','Cerrado por no respuesta','Cierre manual','Reabierto') or v_canal is null or v_canal not in ('Correo institucional','Llamada','Aula virtual','Reunión','Otro') or v_nota is null or length(v_nota) not between 3 and 1000 then raise exception 'Complete los datos de gestión';end if;
 if v_proxima is not null and v_proxima < (now() at time zone 'America/Santiago')::date then raise exception 'La fecha de seguimiento no puede estar en el pasado';end if;
 -- Serializa cambios del mismo caso; no toca fichas ni gestiones de cierre.
 perform 1 from seguimiento_escuela.conexion_derivaciones d where d.periodo=p and d.rut=r and d.carrera=c for update;
 if exists(select 1 from seguimiento_escuela.conexion_gestiones e where e.id=v_id and e.periodo=p and e.rut=r and e.carrera=c and e.autor=correo) then return jsonb_build_object('id',v_id,'existente',true);end if;
 select e.resultado into ultimo from seguimiento_escuela.conexion_gestiones e where e.periodo=p and e.rut=r and e.carrera=c order by e.fecha desc,e.id desc limit 1;
 if ultimo in ('Cerrado por reconexión','Cerrado por no respuesta','Cierre manual') and (v_resultado<>'Reabierto' or not dir) then raise exception 'Caso cerrado; solo Dirección puede reabrirlo';end if;
 if v_resultado='Reabierto' and (not dir or coalesce(ultimo,'') not in ('Cerrado por reconexión','Cerrado por no respuesta','Cierre manual')) then raise exception 'Solo Dirección puede reabrir un caso cerrado';end if;
 if v_resultado='Cierre manual' and not dir then raise exception 'Cierre manual reservado a Dirección' using errcode='42501';end if;
 if v_resultado='Cerrado por no respuesta' then
  select count(*) into v_intentos from seguimiento_escuela.conexion_gestiones e where e.periodo=p and e.rut=r and e.carrera=c and e.resultado='Intento sin respuesta' and e.fecha>coalesce((select max(z.fecha) from seguimiento_escuela.conexion_gestiones z where z.periodo=p and z.rut=r and z.carrera=c and z.resultado in ('Contacto efectivo','Reabierto')),'-infinity'::timestamptz);
  if v_intentos<3 then raise exception 'Se requieren tres intentos registrados desde el último contacto efectivo o reapertura';end if;
 end if;
 if v_resultado='Cerrado por reconexión' then
  select case when count(*)=0 then 'sin_datos' when bool_or(a->>'risk'='true') then 'riesgo' else 'ok' end into v_actual from (select k.filas from seguimiento_escuela.conexion_cortes k where k.periodo=p order by k.corte desc,k.creado desc,k.id desc limit 1) k cross join lateral jsonb_array_elements(k.filas) a where a->>'rut'=r and a->>'career'=c;
  if v_actual<>'ok' then raise exception 'El último corte no confirma reconexión sin riesgo; registre seguimiento o solicite cierre manual';end if;
 end if;
 if v_resultado in ('Cerrado por reconexión','Cerrado por no respuesta','Cierre manual') then v_proxima:=null;end if;
 insert into seguimiento_escuela.conexion_gestiones(id,periodo,rut,carrera,autor,canal,resultado,nota,proxima) values(v_id,p,r,c,correo,v_canal,v_resultado,v_nota,v_proxima);
 return jsonb_build_object('id',v_id,'existente',false);
end;$$;
revoke all on function public.seguimiento_conexion_gestion(text,jsonb) from public,anon;
grant execute on function public.seguimiento_conexion_gestion(text,jsonb) to authenticated;
