-- NIMBI: versiones auditables, sin almacenar contactos personales del estudiante.
create table seguimiento_escuela.nimbi_gestiones (
 id uuid primary key default gen_random_uuid(),
 id_gestion text not null check(id_gestion ~ '^[0-9]{1,18}$'),
 rut text not null, ck text not null, periodo text not null,
 fecha date not null, ingreso date not null, ultima date not null,
 estado text not null check(estado in ('Cerrado','Contactado','Seguimiento')),
 tipo text not null, tema text not null, canal text not null,
 gestor text not null, nota text not null,
 huella bytea not null, importado timestamptz not null default clock_timestamp(),
 unique(id_gestion,huella)
);
create index nimbi_gestiones_ficha on seguimiento_escuela.nimbi_gestiones(rut,ck,ultima desc);
create index nimbi_gestiones_fuente on seguimiento_escuela.nimbi_gestiones(id_gestion,ultima desc,importado desc);
alter table seguimiento_escuela.nimbi_gestiones enable row level security;
revoke all on seguimiento_escuela.nimbi_gestiones from public,anon,authenticated;
create table seguimiento_escuela.nimbi_importaciones (
 id uuid not null, lote integer not null, fecha timestamptz not null default clock_timestamp(),
 autor text not null, filas integer not null, nuevas integer not null, repetidas integer not null, revisiones integer not null, excluidas integer not null, antiguas integer not null,
 primary key(id,lote)
);
alter table seguimiento_escuela.nimbi_importaciones enable row level security;
revoke all on seguimiento_escuela.nimbi_importaciones from public,anon,authenticated;
create view seguimiento_escuela.nimbi_actual with (security_invoker=true) as
 select distinct on(id_gestion) g.* from seguimiento_escuela.nimbi_gestiones g order by id_gestion,ultima desc,importado desc,id desc;
revoke all on seguimiento_escuela.nimbi_actual from public,anon,authenticated;
create function seguimiento_escuela.nimbi_tema(tema text) returns boolean
 language sql immutable strict set search_path to '' as $$
 select tema in ('Seguimiento conexión','Respuesta Seguimiento Conexión','Seguimiento académico','Calificaciones','Evaluaciones','Acceso plataformas','Inscripción de asignaturas','Opciones de pago o repactación','Solicitud de Retiro','Solicitud de Suspensión','Solicitud de Reincorporación','Solicitud de rendición Recuperativa y/o Remedial','Consejeros/as de Acompañamiento','Inicio de clases','Docentes','Seguimiento de asistencia','Matrículas','Solicitud de Cambio de Carrera')
$$;
revoke all on function seguimiento_escuela.nimbi_tema(text) from public,anon,authenticated;
create function seguimiento_escuela.nimbi_resumen(mail text,dir boolean) returns jsonb
 language sql stable set search_path to '' as $$
 with v as materialized (select rut,ck,bool_or(abierto) abierto from seguimiento_escuela.integral_vinculos(mail,dir) group by rut,ck),
 g as (select n.*,v.abierto from seguimiento_escuela.nimbi_actual n join v using(rut,ck)
 where dir or exists(select 1 from seguimiento_escuela.equipo e where e.email=mail and e.rol='Jefatura' and e.activo)),
 latest as (select distinct on(rut,ck) rut,ck,estado,tema,ultima,abierto from g order by rut,ck,ultima desc,fecha desc,id_gestion desc),
 counts as (select rut,ck,count(*) cantidad from g group by rut,ck)
 select coalesce(jsonb_agg(to_jsonb(l)||jsonb_build_object('cantidad',c.cantidad,'revisar',l.abierto and l.estado='Cerrado' and l.tema in ('Seguimiento conexión','Respuesta Seguimiento Conexión','Seguimiento académico','Calificaciones','Evaluaciones'))),'[]'::jsonb) from latest l join counts c using(rut,ck)
$$;
revoke all on function seguimiento_escuela.nimbi_resumen(text,boolean) from public,anon,authenticated;
create function public.seguimiento_nimbi(accion text,datos jsonb default '{}'::jsonb) returns jsonb
 language plpgsql security definer set search_path to '' as $$
 declare u jsonb; mail text; arr jsonb; bid uuid; v_lote integer; resultado jsonb; n integer; repetidas integer; revisiones integer; excluidas integer; antiguas integer; nuevas integer; insertadas integer; prev seguimiento_escuela.nimbi_importaciones%rowtype;
 begin
 u:=public.seguimiento_academico('inicio','{}'::jsonb);
 if u->>'role' is distinct from 'Dirección' then raise exception 'Carga NIMBI reservada a Dirección' using errcode='42501';end if;
 mail:=u->>'email';
 if accion='cartera' then
  return coalesce((select jsonb_agg(to_jsonb(v)) from (select distinct rut,ck from seguimiento_escuela.integral_vinculos(mail,true)) v),'[]'::jsonb);
 end if;
 if accion='historial' then
  return coalesce((select jsonb_agg(to_jsonb(t) order by t.fecha desc) from (select id,max(fecha) fecha,sum(filas) filas,sum(nuevas) nuevas,sum(repetidas) repetidas,sum(revisiones) revisiones,sum(excluidas) excluidas,sum(antiguas) antiguas,count(*) lotes from seguimiento_escuela.nimbi_importaciones group by id order by max(fecha) desc limit 30) t),'[]'::jsonb);
 end if;
 if accion not in ('previsualizar','importar') then raise exception 'Acción NIMBI inválida';end if;
 arr:=datos->'rows';
 if jsonb_typeof(arr) is distinct from 'array' or jsonb_array_length(arr) not between 1 and 500 then raise exception 'Lote NIMBI inválido (1-500 filas)';end if;
 if exists(select 1 from jsonb_array_elements(arr) x where jsonb_typeof(x)<>'object' or coalesce(x->>'id_gestion','') !~ '^[0-9]{1,18}$' or coalesce(x->>'rut','') !~ '^[0-9]{1,9}-[0-9K]$' or coalesce(x->>'ck','') !~ '^[a-z0-9]{1,250}$'
 or coalesce(x->>'estado','') not in ('Cerrado','Contactado','Seguimiento') or not coalesce(seguimiento_escuela.nimbi_tema(x->>'tema'),false)
 or coalesce(x->>'tipo','') not in ('Orientación','Seguimiento','Derivación','Solicitud') or coalesce(x->>'canal','') not in ('Email','WhatsApp','Presencial','Call','Moodle')
 or coalesce(length(x->>'gestor'),0) not between 1 and 250 or coalesce(length(x->>'nota'),0) not between 1 and 5000
 or coalesce(x->>'fecha','') !~ '^20[0-9]{2}-[0-9]{2}-[0-9]{2}$' or coalesce(x->>'ingreso','') !~ '^20[0-9]{2}-[0-9]{2}-[0-9]{2}$' or coalesce(x->>'ultima','') !~ '^20[0-9]{2}-[0-9]{2}-[0-9]{2}$'
 or (x->>'ultima')::date<(x->>'fecha')::date or (x->>'ingreso')::date<(x->>'fecha')::date
 or greatest((x->>'fecha')::date,(x->>'ingreso')::date,(x->>'ultima')::date)>(now() at time zone 'America/Santiago')::date) then raise exception 'Datos NIMBI inválidos';end if;
 if (select count(distinct x->>'id_gestion') from jsonb_array_elements(arr) x)<>jsonb_array_length(arr) then raise exception 'Identificadores duplicados en el lote';end if;
 if accion='importar' then
  if datos->'confirmado' is distinct from 'true'::jsonb then raise exception 'Confirme la importación';end if;
  bid:=(datos->>'id')::uuid;v_lote:=(datos->>'lote')::integer;
  if bid is null or v_lote is null or v_lote<0 then raise exception 'Identificación del lote requerida';end if;
  perform pg_advisory_xact_lock(hashtext('seguimiento_nimbi_importacion'));
  select * into prev from seguimiento_escuela.nimbi_importaciones a where a.id=bid and a.lote=v_lote;
  if found then return jsonb_build_object('filas',prev.filas,'nuevas',prev.nuevas,'repetidas',prev.repetidas,'revisiones',prev.revisiones,'excluidas',prev.excluidas,'antiguas',prev.antiguas,'yaProcesado',true);end if;
 end if;
 with scope as materialized (select rut,ck,max(periodo) periodo from seguimiento_escuela.integral_vinculos(mail,true) group by rut,ck),
 parsed as (select x->>'id_gestion' id_gestion,seguimiento_escuela.integral_rut(x->>'rut') rut,x->>'ck' ck,(x->>'fecha')::date fecha,(x->>'ingreso')::date ingreso,(x->>'ultima')::date ultima,x->>'estado' estado,x->>'tipo' tipo,x->>'tema' tema,x->>'canal' canal,x->>'gestor' gestor,x->>'nota' nota from jsonb_array_elements(arr) x),
 input as (select p.*,s.periodo,sha256(convert_to(to_jsonb(p)::text,'UTF8')) huella from parsed p left join scope s using(rut,ck)),
 clasif as materialized (select a.*,case when a.periodo is null or (g.id is not null and (g.rut<>a.rut or g.ck<>a.ck)) then 'excluida'
  when exists(select 1 from seguimiento_escuela.nimbi_gestiones z where z.id_gestion=a.id_gestion and z.huella=a.huella) then 'repetida'
  when g.id is null then 'nueva' when g.ultima>a.ultima then 'antigua' else 'revision' end clase
 from input a left join seguimiento_escuela.nimbi_actual g using(id_gestion)),
 ins as (insert into seguimiento_escuela.nimbi_gestiones(id_gestion,rut,ck,periodo,fecha,ingreso,ultima,estado,tipo,tema,canal,gestor,nota,huella)
 select id_gestion,rut,ck,periodo,fecha,ingreso,ultima,estado,tipo,tema,canal,gestor,nota,huella from clasif where accion='importar' and clase in ('nueva','revision') on conflict(id_gestion,huella) do nothing returning id)
 select count(*),count(*) filter(where clase='nueva'),count(*) filter(where clase='revision'),count(*) filter(where clase='repetida'),count(*) filter(where clase='excluida'),count(*) filter(where clase='antigua'),(select count(*) from ins)
 into n,nuevas,revisiones,repetidas,excluidas,antiguas,insertadas from clasif;
 if accion='importar' then
  if insertadas<>nuevas+revisiones then raise exception 'Lote NIMBI concurrente; vuelva a validar';end if;
  insert into seguimiento_escuela.nimbi_importaciones(id,lote,autor,filas,nuevas,repetidas,revisiones,excluidas,antiguas) values(bid,v_lote,mail,n,nuevas,repetidas,revisiones,excluidas,antiguas);
 end if;
 return jsonb_build_object('filas',n,'nuevas',nuevas,'repetidas',repetidas,'revisiones',revisiones,'excluidas',excluidas,'antiguas',antiguas);
 end;
 $$;
revoke all on function public.seguimiento_nimbi(text,jsonb) from public,anon;
grant execute on function public.seguimiento_nimbi(text,jsonb) to authenticated;

CREATE OR REPLACE FUNCTION seguimiento_escuela.integral_datos(mail text, dir boolean, objetivo text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
with vinculos as materialized (select * from seguimiento_escuela.integral_vinculos(mail,dir) v where objetivo is null or v.rut=objetivo),
open_scope as materialized (select distinct rut,ck from vinculos where abierto),
period_scope as materialized (select distinct rut,ck,periodo from vinculos),
periodos as (
 select (select max(periodo) from seguimiento_escuela.cierres) notas,
 (select max(periodo) from seguimiento_escuela.conexion_cortes) conexion,
 (select max(periodo) from seguimiento_escuela.ent_cortes) ent),
cortes_con as materialized (select distinct on(periodo) periodo,corte,filas from seguimiento_escuela.conexion_cortes order by periodo,corte desc,creado desc,id desc),
cortes_ent as materialized (select distinct on(periodo,tipo) periodo,corte,tipo,filas from seguimiento_escuela.ent_cortes order by periodo,tipo,corte desc,creado desc,id desc),
base as (
 select 'notas'::text fuente,c.periodo,(c.actualizado at time zone 'America/Santiago')::date corte,''::text tipo,x
 from seguimiento_escuela.cierres c cross join lateral jsonb_array_elements(c.filas) x
 where objetivo is not null or c.periodo=(select notas from periodos)
 union all
 select 'conexion',c.periodo,c.corte,'',x from cortes_con c cross join lateral jsonb_array_elements(c.filas) x
 where objetivo is not null or c.periodo=(select conexion from periodos)
 union all
 select 'ent',c.periodo,c.corte,c.tipo,x from cortes_ent c cross join lateral jsonb_array_elements(c.filas) x
 where objetivo is not null or c.periodo=(select ent from periodos)),
identificado as (
 select b.*,seguimiento_escuela.integral_rut(x->>'rut') rut,seguimiento_escuela.integral_carrera(x->>'career') ck,x->>'career' carrera
 from base b where (x->>'rut') ~ '^[0-9]{1,9}-[0-9K]$' and coalesce(x->>'career','')<>''),
visibles as materialized (
 select i.* from identificado i left join open_scope os on os.rut=i.rut and os.ck=i.ck left join period_scope ps on ps.rut=i.rut and ps.ck=i.ck and ps.periodo=i.periodo
 where (objetivo is null or i.rut=objetivo) and (dir or os.rut is not null or ps.rut is not null)),
-- Los puntajes se ponderan por criterio y aplicación; falta de evidencia no equivale a 0%.
ent_criterios as (
 select rut,ck,periodo,corte,x->>'career' carrera,x->>'subject' asignatura,x->>'subjectCode' codigo,x->>'section' seccion,x->>'application' aplicacion,x->>'unit' unidad,x->>'criterion' criterio,
 case when bool_and(x->'score' is not null and x->'score'<>'null'::jsonb and x->>'state' not in ('no_rindio','no_obligado')) and sum((x->>'max')::numeric)>0 then sum((x->>'score')::numeric)/sum((x->>'max')::numeric) end logro
 from visibles where fuente='ent' and tipo='detalle'
 group by rut,ck,periodo,corte,x->>'career',x->>'subject',x->>'subjectCode',x->>'section',x->>'application',x->>'unit',x->>'criterion'),
ent_apps_tipo as (
 select rut,ck,periodo,tipo,x->>'subject' asignatura,x->>'subjectCode' codigo,x->>'section' seccion,x->>'application' aplicacion,
 case when count(distinct (x->>'obtained')::numeric) filter(where (x->>'obtained')::numeric>=1)=1 and not bool_or(x->>'state' in ('no_rindio','no_obligado')) then min((x->>'obtained')::numeric) filter(where (x->>'obtained')::numeric>=1) end nota,
 bool_or(x->>'state'='no_rindio') no_rindio,bool_and(x->>'state'='no_obligado') no_obligado,
 count(distinct x->>'state') filter(where x->>'state'<>'desconocido')>1 conflicto
 from visibles where fuente='ent' group by rut,ck,periodo,tipo,x->>'subject',x->>'subjectCode',x->>'section',x->>'application'),
ent_apps as (select distinct on(rut,ck,periodo,coalesce(nullif(codigo,''),asignatura),seccion,aplicacion) * from ent_apps_tipo order by rut,ck,periodo,coalesce(nullif(codigo,''),asignatura),seccion,aplicacion, (nota is not null and not conflicto) desc, (not conflicto) desc,(tipo='general') desc),
notas_res as (
 select rut,ck,periodo,max(corte) corte,min(carrera) carrera,min(x->>'name') nombre,'notas' fuente,
 bool_or((x->>'grade')::numeric<4) riesgo,count(*) total,count(*) filter(where (x->>'grade')::numeric<4) alertas,
 jsonb_build_object('sin_participar',count(*) filter(where (x->>'grade')::numeric=0),'no_rindio',count(*) filter(where (x->>'grade')::numeric=1),'reprobadas',count(*) filter(where (x->>'grade')::numeric>1 and (x->>'grade')::numeric<4)) extra,
 case when objetivo is not null then jsonb_agg(jsonb_build_object('asignatura',x->>'subject','seccion',x->>'section','nota',x->'grade') order by x->>'subject',x->>'section') end detalle
 from visibles where fuente='notas' group by rut,ck,periodo),
conn_res as (
 select rut,ck,periodo,max(corte) corte,min(carrera) carrera,min(x->>'name') nombre,'conexion' fuente,
 bool_or(x->>'never'='true' or (x->>'days')::integer>=7) riesgo,count(*) total,count(*) filter(where x->>'never'='true' or (x->>'days')::integer>=7) alertas,
 jsonb_build_object('nunca',count(*) filter(where x->>'never'='true'),'dias',max((x->>'days')::integer)) extra,
 case when objetivo is not null then jsonb_agg(jsonb_build_object('aula',x->>'course','dias',x->'days','nunca',x->'never','riesgo',x->'risk') order by x->>'course') end detalle
 from visibles where fuente='conexion' group by rut,ck,periodo),
ent_base as (select rut,ck,periodo,max(corte) corte,min(carrera) carrera,min(nullif(x->>'name','')) nombre,'ent' fuente,count(*) total from visibles where fuente='ent' group by rut,ck,periodo),
ent_cal as (select rut,ck,periodo,count(*) filter(where nota<4 and not conflicto) bajas,min(nota) filter(where not conflicto) nota_min,count(*) filter(where nota is not null and not conflicto) calificadas,count(*) filter(where no_rindio and not conflicto) no_rindieron,count(*) filter(where no_obligado and not conflicto) no_obligados,
 case when objetivo is not null then jsonb_agg(jsonb_build_object('tipo',tipo,'asignatura',asignatura,'seccion',seccion,'nota',nota,'no_rindio',no_rindio,'no_obligado',no_obligado,'conflicto',conflicto)) end detalle_nota
 from ent_apps group by rut,ck,periodo),
ent_log as (select rut,ck,periodo,count(*) filter(where logro<0.6) brechas,min(logro) logro_min,count(logro) medibles,
 case when objetivo is not null then jsonb_agg(jsonb_build_object('asignatura',asignatura,'unidad',unidad,'criterio',criterio,'logro',logro)) end detalle_criterio
 from ent_criterios group by rut,ck,periodo),
ent_res as (select b.rut,b.ck,b.periodo,b.corte,b.carrera,b.nombre,b.fuente,
 case when coalesce(c.bajas,0)+coalesce(l.brechas,0)>0 then true when coalesce(c.calificadas,0)+coalesce(l.medibles,0)>0 then false else null end riesgo,b.total,coalesce(c.bajas,0)+coalesce(l.brechas,0) alertas,
 jsonb_build_object('notas_bajas',coalesce(c.bajas,0),'nota_min',c.nota_min,'calificadas',coalesce(c.calificadas,0),'brechas',coalesce(l.brechas,0),'logro_min',l.logro_min,'medibles',coalesce(l.medibles,0),'no_rindieron',coalesce(c.no_rindieron,0),'no_obligados',coalesce(c.no_obligados,0)) extra,
 case when objetivo is not null then jsonb_build_object('resultados',coalesce(c.detalle_nota,'[]'::jsonb),'criterios',coalesce(l.detalle_criterio,'[]'::jsonb)) end detalle
 from ent_base b left join ent_cal c using(rut,ck,periodo) left join ent_log l using(rut,ck,periodo)),
fuentes as (select * from notas_res union all select * from conn_res union all select * from ent_res),
hist as (
 select seguimiento_escuela.integral_rut(g.rut) rut,v.ck,g.periodo,'notas' origen,g.id,g.autor,g.fecha,g.canal,g.resultado,g.nota,g.csd,g.evidencia,g.derivacion,g.proxima,null::text[] causas
 from seguimiento_escuela.gestiones g join vinculos v on v.origen='notas' and v.periodo=g.periodo and v.clave_rut=g.rut
 where objetivo is not null
 union all
 select seguimiento_escuela.integral_rut(g.rut),v.ck,g.periodo,'conexion',g.id,g.autor,g.fecha,g.canal,g.resultado,g.nota,'','', '',g.proxima,null::text[]
 from seguimiento_escuela.conexion_gestiones g join vinculos v on v.origen='conexion' and v.periodo=g.periodo and v.clave_rut=g.rut and v.carrera=g.carrera
 where objetivo is not null
 union all
 select g.rut,g.clave_carrera,g.periodo,'integral',g.id,g.autor,g.fecha,g.canal,g.resultado,g.nota,g.csd,g.evidencia,g.derivacion,g.proxima,g.causas
 from seguimiento_escuela.integral_gestiones g join vinculos v on v.origen='integral' and v.rut=g.rut and v.ck=g.clave_carrera
 where objetivo is not null
 union all
 select g.rut,g.ck,g.periodo,'nimbi',g.id,g.gestor,(g.fecha::timestamp at time zone 'America/Santiago'),g.canal,g.estado,
 'NIMBI · ID '||g.id_gestion||' · '||g.tipo||' / '||g.tema||' · Última gestión: '||g.ultima||'. '||g.nota,'','','',null::date,null::text[]
 from seguimiento_escuela.nimbi_actual g
 where objetivo is not null and g.rut=objetivo and (dir or exists(select 1 from seguimiento_escuela.equipo e where e.email=mail and e.rol='Jefatura' and e.activo))
 and exists(select 1 from vinculos v where v.rut=g.rut and v.ck=g.ck))
select jsonb_build_object('periodos',(select to_jsonb(p) from periodos p),'fuentes',coalesce((select jsonb_agg(to_jsonb(f) order by f.rut,f.ck,f.periodo,f.fuente) from fuentes f),'[]'::jsonb),
 'vinculos',coalesce((select jsonb_agg(to_jsonb(v) order by v.periodo desc,v.origen) from vinculos v),'[]'::jsonb),
 'historial',coalesce((select jsonb_agg(to_jsonb(h) order by h.fecha desc,h.id) from hist h),'[]'::jsonb),
 'casos',coalesce((select jsonb_agg(to_jsonb(c)) from seguimiento_escuela.integral_casos c join vinculos v on v.origen='integral' and v.rut=c.rut and v.ck=c.clave_carrera),'[]'::jsonb));
$function$;

CREATE OR REPLACE FUNCTION public.seguimiento_integral(accion text, datos jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare u jsonb; dir boolean; mail text; r text:=datos->>'rut'; k text:=datos->>'ck'; p text; persona jsonb; carrera text; nombre text; v seguimiento_escuela.integral_casos%rowtype; origen record; idv uuid; res text; canal text; nota text; csd text; derivacion text; v_evidencia text; fecha date; hoy date:=(now() at time zone 'America/Santiago')::date; causas text[]; asignado text; sup text; intentos int; ultimo text;
begin
 if auth.uid() is null then raise exception 'Autenticación requerida' using errcode='42501';end if;
 u:=public.seguimiento_academico('inicio','{}'::jsonb); dir:=u->>'role'='Dirección';mail:=u->>'email';
 if accion='listar' then
  persona:=seguimiento_escuela.integral_datos(mail,dir,null);
  return persona||jsonb_build_object('csd_accesos',seguimiento_escuela.csd_accesos_cartera(persona))||jsonb_build_object('nimbi',seguimiento_escuela.nimbi_resumen(mail,dir))||jsonb_build_object('observaciones',coalesce((select jsonb_agg(jsonb_build_object('rut',o.rut,'ck',o.clave_carrera,'estado',o.estado,'revisar_el',o.revisar_el)) from seguimiento_escuela.estado_observaciones o where dir or exists(select 1 from jsonb_array_elements(persona->'vinculos') x where x->>'rut'=o.rut and x->>'ck'=o.clave_carrera)),'[]'::jsonb));
 end if;
 if accion='actividad' then
  if not dir then raise exception 'Acción reservada a Dirección' using errcode='42501';end if;
  return coalesce((with eventos as (
   select autor,periodo,rut,'notas' fuente from seguimiento_escuela.gestiones
   union all select autor,periodo,rut,'conexion' from seguimiento_escuela.conexion_gestiones
   union all select autor,periodo,rut,'integral' from seguimiento_escuela.integral_gestiones
  ), resumen as (select autor,count(*) filter(where fuente='notas') notas,count(*) filter(where fuente='conexion') conexion,count(*) filter(where fuente='integral') integral,count(*) total,count(distinct seguimiento_escuela.integral_rut(rut)) estudiantes from eventos where nullif(datos->>'periodo','') is null or periodo=datos->>'periodo' group by autor)
   select jsonb_agg(to_jsonb(x) order by total desc,autor) from resumen x),'[]'::jsonb);
 end if;
 if r is null or r !~ '^[0-9]{1,9}-[0-9K]$' then raise exception 'RUT inválido';end if;
 r:=seguimiento_escuela.integral_rut(r);
 if accion='ficha' then
  persona:=seguimiento_escuela.integral_datos(mail,dir,r);
  if jsonb_array_length(persona->'fuentes')+jsonb_array_length(persona->'vinculos')=0 then raise exception 'Ficha no disponible' using errcode='42501';end if;
  return persona||jsonb_build_object('csd_accesos',seguimiento_escuela.csd_accesos_cartera(persona))||jsonb_build_object('nimbi',seguimiento_escuela.nimbi_resumen(mail,dir));
 end if;
 if accion not in ('asignar','registrar','reabrir','cerrar_sin_respuesta','cerrar') or k is null or k !~ '^[a-z0-9]{1,250}$' then raise exception 'Acción inválida';end if;
 if accion='asignar' then raise exception 'La asignación es automática por carrera; no se modifica desde la ficha' using errcode='42501';end if;
 perform pg_advisory_xact_lock(hashtext('integral:'||r),hashtext(k));
 select * into v from seguimiento_escuela.integral_casos c where c.rut=r and c.clave_carrera=k for update;
 if found and not dir and mail is distinct from v.responsable and mail is distinct from v.supervisor then raise exception 'Caso no disponible para esta cuenta' using errcode='42501';end if;
 if not found then
  select v0.* into origen from seguimiento_escuela.integral_vinculos(mail,dir) v0 where v0.rut=r and v0.ck=k and v0.abierto and v0.origen<>'integral' order by v0.periodo desc,v0.origen limit 1;
  if accion<>'asignar' and not (dir and accion='cerrar') and not found then raise exception 'Debe existir una asignación vigente; solicite a Dirección' using errcode='42501';end if;
  persona:=seguimiento_escuela.integral_datos(mail,dir,r);
  select x->>'carrera',coalesce(nullif(x->>'nombre',''),r),x->>'periodo' into carrera,nombre,p from jsonb_array_elements(persona->'fuentes') x where x->>'ck'=k order by x->>'periodo' desc,x->>'corte' desc limit 1;
  if carrera is null then select x->>'carrera',coalesce(nullif(x->>'nombre',''),r),x->>'periodo' into carrera,nombre,p from jsonb_array_elements(persona->'vinculos') x where x->>'ck'=k order by x->>'periodo' desc limit 1;end if;
  if carrera is null then raise exception 'Ficha no disponible' using errcode='42501';end if;
  asignado:=origen.responsable;sup:=origen.supervisor;

  if asignado is null and sup is null and not (dir and accion='cerrar') then raise exception 'Asigne al menos un responsable o supervisor';end if;
  if (asignado is not null and not exists(select 1 from seguimiento_escuela.equipo e where e.email=asignado and e.activo)) or (sup is not null and not exists(select 1 from seguimiento_escuela.equipo e where e.email=sup and e.activo)) then raise exception 'Responsable o supervisor no habilitado';end if;
  insert into seguimiento_escuela.integral_casos(rut,clave_carrera,carrera,nombre,responsable,supervisor,periodo,proximo)
    values(r,k,carrera,nombre,asignado,sup,p,seguimiento_escuela.plazo_habil(hoy,5)) returning * into v;
 end if;
 idv:=(datos->>'id')::uuid;
 if idv is null then raise exception 'Identificador de gestión requerido';end if;
 if exists(select 1 from seguimiento_escuela.integral_gestiones g where g.id=idv and g.rut=r and g.clave_carrera=k and g.autor=mail) then return jsonb_build_object('id',idv);end if;
 if v.cerrado and accion<>'reabrir' then raise exception 'Gestión integral cerrada; debe reabrirla';end if;
 if accion='reabrir' and not v.cerrado then raise exception 'El caso ya está abierto';end if;
 p:=v.periodo;canal:=datos->>'canal';nota:=trim(coalesce(datos->>'nota',''));csd:=trim(coalesce(datos->>'csd',''));derivacion:=trim(coalesce(datos->>'derivacion',''));v_evidencia:=coalesce(nullif(datos->>'evidencia',''),v.evidencia);
 if canal is null or canal not in ('Correo institucional','Llamada','Reunión','Aula virtual','Otro') or length(nota) not between 1 and 4000 or length(csd)>300 or length(derivacion)>300 or v_evidencia not in ('No solicitada','Pendiente','Recibida','Revisada','No recibida') then raise exception 'Complete los datos de gestión';end if;
 select coalesce(array_agg(distinct x order by x),'{}'::text[]) into causas from jsonb_array_elements_text(coalesce(datos->'causas','[]'::jsonb)) x;
 if cardinality(causas)=0 or not (causas <@ array['notas','conexion','ent']::text[]) then raise exception 'Seleccione al menos un motivo de seguimiento';end if;
 persona:=seguimiento_escuela.integral_datos(mail,dir,r);
 select coalesce(max(x->>'periodo'),v.periodo) into p from jsonb_array_elements(persona->'fuentes') x where x->>'ck'=k and x->>'fuente'=any(causas);
 res:=datos->>'resultado';
 if accion='reabrir' then res:='Reabierto';end if;
 if accion='cerrar' then
  if datos->'confirmado' is distinct from 'true'::jsonb or coalesce(datos->>'motivo_cierre','') not in ('Gestión concluida','Situación resuelta','Derivación a evaluación de estado académico','Acción académica alternativa','Otro motivo documentado') then raise exception 'Confirme el cierre e indique el motivo';end if;
  if csd<>'' then raise exception 'No asigne un reforzamiento nuevo al mismo tiempo que cierra el caso';end if;
  if v.evidencia='Recibida' and v_evidencia<>'Revisada' then raise exception 'Registre la revisión de la evidencia recibida antes de cerrar';end if;
  if v.evidencia='Pendiente' and v_evidencia not in ('No recibida','Revisada') then raise exception 'Registre la revisión o no recepción de la evidencia pendiente';end if;
  res:='Cerrado';nota:='Cierre: '||(datos->>'motivo_cierre')||'. '||nota;
 end if;
 if accion='cerrar_sin_respuesta' then
  select count(*) into intentos from seguimiento_escuela.integral_gestiones g where g.rut=r and g.clave_carrera=k and g.resultado='Intento sin respuesta' and g.fecha>coalesce((select max(z.fecha) from seguimiento_escuela.integral_gestiones z where z.rut=r and z.clave_carrera=k and z.resultado in ('Contacto efectivo','Reabierto')),'-infinity'::timestamptz);
  if intentos<3 or v.evidencia='Recibida' then raise exception 'Se requieren tres intentos de la bitácora integral desde el último contacto y revisar evidencia recibida';end if;
  res:='Cerrado por no respuesta';nota:='Intentos registrados: '||intentos||'. '||nota;v_evidencia:=case when v.evidencia='Pendiente' then 'No recibida' else v.evidencia end;
 end if;
 if res is null or res not in ('Intento sin respuesta','Contacto efectivo','Seguimiento','Derivado','Cerrado','Cerrado por no respuesta','Reabierto') or (res='Reabierto' and accion<>'reabrir') or (res='Cerrado por no respuesta' and accion<>'cerrar_sin_respuesta') or (res='Derivado' and derivacion='') then raise exception 'Resultado o derivación inválidos';end if;
 if csd<>'' then v_evidencia:='Pendiente';end if;
 if res in ('Cerrado','Cerrado por no respuesta') then
  if v_evidencia in ('Pendiente','Recibida') then raise exception 'Revise la evidencia antes de cerrar';end if;
  fecha:=null;
 else
  fecha:=coalesce(nullif(datos->>'proxima','')::date,case when csd<>'' then hoy+28 else seguimiento_escuela.plazo_habil(hoy,5) end);
  if fecha<hoy then raise exception 'La fecha no puede ser anterior a hoy';end if;
 end if;
 insert into seguimiento_escuela.integral_gestiones(id,rut,clave_carrera,periodo,autor,canal,resultado,nota,causas,csd,evidencia,proxima,derivacion)
 values(idv,r,k,p,mail,canal,res,nota,causas,csd,v_evidencia,fecha,derivacion);
 update seguimiento_escuela.integral_casos c set cerrado=res in ('Cerrado','Cerrado por no respuesta'),evidencia=v_evidencia,proximo=fecha,periodo=p where c.rut=r and c.clave_carrera=k;
 return jsonb_build_object('id',idv);
end;$function$;
