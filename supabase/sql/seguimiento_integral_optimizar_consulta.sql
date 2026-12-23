create or replace function seguimiento_escuela.integral_vinculos(mail text, dir boolean)
returns table(rut text, ck text, periodo text, carrera text,nombre text,responsable text,supervisor text,abierto boolean,origen text,estado text,proximo date,clave_rut text)
language sql stable set search_path='' as $$
 with visible_conn as materialized (select d.* from seguimiento_escuela.conexion_derivaciones d where dir or d.responsable=mail or d.supervisor=mail),
 nombres_conn as materialized (select c.id,x->>'rut' rut,x->>'career' carrera,min(x->>'name') nombre from (select distinct corte_id from visible_conn) d join seguimiento_escuela.conexion_cortes c on c.id=d.corte_id cross join lateral jsonb_array_elements(c.filas) x group by c.id,x->>'rut',x->>'career')
 select seguimiento_escuela.integral_rut(f.rut),seguimiento_escuela.integral_carrera(f.carrera),f.periodo,f.carrera,f.nombre,f.responsable,f.supervisor,
 f.vigente and not f.cerrado,'notas',case when f.cerrado then 'Cerrado' when not f.vigente then 'Archivado' else coalesce(g.resultado,'Pendiente') end,f.proximo,f.rut
 from seguimiento_escuela.fichas f left join lateral
 (select e.resultado from seguimiento_escuela.gestiones e where e.periodo=f.periodo and e.rut=f.rut order by e.fecha desc,e.id desc limit 1) g on true
 where dir or f.responsable=mail or f.supervisor=mail
 union all
 select seguimiento_escuela.integral_rut(d.rut),seguimiento_escuela.integral_carrera(d.carrera),d.periodo,d.carrera,coalesce(a.nombre,d.rut),d.responsable,d.supervisor,
 coalesce(g.resultado,'Pendiente') not in ('Cerrado por reconexión','Cerrado por no respuesta','Cierre manual'),'conexion',coalesce(g.resultado,'Pendiente'),
 coalesce(g.proxima,case when g.resultado is null then seguimiento_escuela.plazo_habil((d.creado at time zone 'America/Santiago')::date,5) end),d.rut
 from visible_conn d
 left join lateral (select e.resultado,e.proxima from seguimiento_escuela.conexion_gestiones e where e.periodo=d.periodo and e.rut=d.rut and e.carrera=d.carrera order by e.fecha desc,e.id desc limit 1) g on true
 left join nombres_conn a on a.id=d.corte_id and a.rut=d.rut and a.carrera=d.carrera
 union all
 select c.rut,c.clave_carrera,c.periodo,c.carrera,c.nombre,c.responsable,c.supervisor,not c.cerrado,'integral',case when c.cerrado then 'Cerrado' else coalesce(g.resultado,'Pendiente') end,c.proximo,c.rut
 from seguimiento_escuela.integral_casos c left join lateral (select e.resultado from seguimiento_escuela.integral_gestiones e where e.rut=c.rut and e.clave_carrera=c.clave_carrera order by e.fecha desc,e.id desc limit 1) g on true
 where dir or c.responsable=mail or c.supervisor=mail;
$$;
create or replace function seguimiento_escuela.integral_datos(mail text, dir boolean, objetivo text default null)
returns jsonb language sql stable set search_path='' as $$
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
 where objetivo is not null)
select jsonb_build_object('periodos',(select to_jsonb(p) from periodos p),'fuentes',coalesce((select jsonb_agg(to_jsonb(f) order by f.rut,f.ck,f.periodo,f.fuente) from fuentes f),'[]'::jsonb),
 'vinculos',coalesce((select jsonb_agg(to_jsonb(v) order by v.periodo desc,v.origen) from vinculos v),'[]'::jsonb),
 'historial',coalesce((select jsonb_agg(to_jsonb(h) order by h.fecha desc,h.id) from hist h),'[]'::jsonb),
 'casos',coalesce((select jsonb_agg(to_jsonb(c)) from seguimiento_escuela.integral_casos c join vinculos v on v.origen='integral' and v.rut=c.rut and v.ck=c.clave_carrera),'[]'::jsonb));
$$;

