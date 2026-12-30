-- Cola privada: preparar no equivale a enviar ni a gestionar. El envío real exige confirmación del proveedor.
create table if not exists seguimiento_escuela.contacto_inicial_envios (
 id uuid primary key default gen_random_uuid(),
 rut text not null,
 estado text not null default 'pendiente_correo' check(estado in ('pendiente_correo','preparado','enviado','error','requiere_revision','cancelado')),
 destinatario text check(destinatario is null or destinatario ~* '^[a-z0-9._%+-]+@alumnos[.]ipg[.]cl$'),
 asunto text not null, cuerpo text not null, preparado_por text not null, preparado_en timestamptz not null default now(),
 enviado_en timestamptz, proveedor_id text,
 check(estado<>'enviado' or (enviado_en is not null and nullif(proveedor_id,'') is not null and destinatario is not null))
);
alter table seguimiento_escuela.contacto_inicial_envios enable row level security;
revoke all on seguimiento_escuela.contacto_inicial_envios from public,anon,authenticated;
create unique index if not exists contacto_inicial_proveedor_unico on seguimiento_escuela.contacto_inicial_envios(proveedor_id) where proveedor_id is not null;
create table if not exists seguimiento_escuela.contacto_inicial_motivos (
 rut text not null, ck text not null, fuente text not null check(fuente in ('notas','conexion','ent')), periodo text not null,
 corte date not null, envio_id uuid not null references seguimiento_escuela.contacto_inicial_envios(id),
 primary key(rut,ck,fuente,periodo)
);
create index if not exists contacto_inicial_motivos_envio on seguimiento_escuela.contacto_inicial_motivos(envio_id);
alter table seguimiento_escuela.contacto_inicial_motivos enable row level security;
revoke all on seguimiento_escuela.contacto_inicial_motivos from public,anon,authenticated;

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
 jsonb_build_object('sin_participar',count(*) filter(where (x->>'grade')::numeric=0),'no_rindio',count(*) filter(where (x->>'grade')::numeric=1),'reprobadas',count(*) filter(where (x->>'grade')::numeric>1 and (x->>'grade')::numeric<4), 'asignaturas_riesgo',count(distinct coalesce(nullif(x->>'subjectCode',''),nullif(x->>'subject',''),x->>'section')) filter(where (x->>'grade')::numeric<4)) extra,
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
-- El cierre NIMBI nunca es una gestión de Escuela. Solo acciones concretas por RUT, carrera, motivo y período
-- desde el corte de detección (o cierre explícito anterior de un caso integral del mismo período).
riesgos as materialized (
 select f.rut,f.ck,f.periodo,f.corte,f.fuente from fuentes f
 where f.riesgo is true and f.periodo=case f.fuente when 'notas' then (select notas from periodos) when 'conexion' then (select conexion from periodos) else (select ent from periodos) end
),
riesgo_estado as (
 select r.*,
 case when exists(select 1 from seguimiento_escuela.integral_casos c where c.rut=r.rut and c.clave_carrera=r.ck and c.cerrado and c.periodo>=r.periodo) then 'cerrado_escuela'
      when g.resultado in ('Cerrado','Cerrado por no respuesta','Cerrado por reconexión','Cierre manual') then 'cerrado_escuela'
      when g.resultado is null or g.resultado='Reabierto' then 'pendiente'
      else 'gestion_iniciada' end estado,
 g.resultado,g.fecha ultima,
 (select e.estado from seguimiento_escuela.contacto_inicial_motivos m join seguimiento_escuela.contacto_inicial_envios e on e.id=m.envio_id where m.rut=r.rut and m.ck=r.ck and m.fuente=r.fuente and m.periodo=r.periodo) contacto_inicial
 from riesgos r
 left join lateral (
  select e.resultado,e.fecha from (
   select z.resultado,z.fecha,z.id from seguimiento_escuela.gestiones z
   join vinculos v on v.origen='notas' and v.periodo=z.periodo and v.clave_rut=z.rut
   where r.fuente='notas' and v.rut=r.rut and v.ck=r.ck and z.periodo=r.periodo
   union all
   select z.resultado,z.fecha,z.id from seguimiento_escuela.conexion_gestiones z
   where r.fuente='conexion' and seguimiento_escuela.integral_rut(z.rut)=r.rut and seguimiento_escuela.integral_carrera(z.carrera)=r.ck and z.periodo=r.periodo
   union all
   select z.resultado,z.fecha,z.id from seguimiento_escuela.integral_gestiones z
   where z.rut=r.rut and z.clave_carrera=r.ck and r.fuente=any(z.causas) and z.periodo>=r.periodo
   union all
   select 'Correo inicial enviado'::text,e.enviado_en,e.id
   from seguimiento_escuela.contacto_inicial_motivos m join seguimiento_escuela.contacto_inicial_envios e on e.id=m.envio_id
   where m.rut=r.rut and m.ck=r.ck and m.fuente=r.fuente and m.periodo=r.periodo and e.estado='enviado'
  ) e where (e.fecha at time zone 'America/Santiago')::date>=r.corte
  order by e.fecha desc,e.id desc limit 1
 ) g on true
),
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
 and exists(select 1 from vinculos v where v.rut=g.rut and v.ck=g.ck)
 union all
 select m.rut,m.ck,max(m.periodo),'correo_inicial',e.id,'escuela.gestion@ipg.cl',e.enviado_en,'Correo institucional','Correo inicial enviado',
 'Primer contacto por correo registrado con confirmación del proveedor. No acredita respuesta ni resolución del riesgo.',
 '','','',null::date,array_agg(distinct m.fuente order by m.fuente)
 from seguimiento_escuela.contacto_inicial_motivos m join seguimiento_escuela.contacto_inicial_envios e on e.id=m.envio_id
 where objetivo is not null and m.rut=objetivo and e.estado='enviado' and (dir or exists(select 1 from vinculos v where v.rut=m.rut and v.ck=m.ck))
 group by m.rut,m.ck,e.id,e.enviado_en)
select jsonb_build_object('periodos',(select to_jsonb(p) from periodos p),'fuentes',coalesce((select jsonb_agg(to_jsonb(f) order by f.rut,f.ck,f.periodo,f.fuente) from fuentes f),'[]'::jsonb),
 'gestiones_riesgo',coalesce((select jsonb_agg(to_jsonb(g) order by g.rut,g.ck,g.fuente) from riesgo_estado g),'[]'::jsonb),
 'vinculos',coalesce((select jsonb_agg(to_jsonb(v) order by v.periodo desc,v.origen) from vinculos v),'[]'::jsonb),
 'historial',coalesce((select jsonb_agg(to_jsonb(h) order by h.fecha desc,h.id) from hist h),'[]'::jsonb),
 'casos',coalesce((select jsonb_agg(to_jsonb(c)) from seguimiento_escuela.integral_casos c join vinculos v on v.origen='integral' and v.rut=c.rut and v.ck=c.clave_carrera),'[]'::jsonb));
$function$;


create or replace function public.seguimiento_contacto_inicial(accion text,datos jsonb default '{}'::jsonb) returns jsonb
 language plpgsql security definer set search_path to '' as $$
 declare u jsonb; cartera jsonb; actor text; filas jsonb; resultado jsonb; student record; envio uuid; causas text[]; n int:=0; motivos_n int:=0; total int; falta int; cuerpo text;
 begin
 if auth.uid() is null then raise exception 'Autenticación requerida' using errcode='42501';end if;
 u:=public.seguimiento_academico('inicio','{}'::jsonb);
 if u->>'role' is distinct from 'Dirección' then raise exception 'Preparación de correo inicial reservada a Dirección' using errcode='42501';end if;
 actor:=u->>'email';
 if accion not in ('previsualizar','preparar') then raise exception 'Acción inválida';end if;
 if accion='preparar' then
  if datos->'confirmado' is distinct from 'true'::jsonb then raise exception 'Confirme la preparación de la cola';end if;
  perform pg_advisory_xact_lock(hashtext('contacto_inicial_preparacion'));
 end if;
 cartera:=seguimiento_escuela.integral_datos(actor,true,null);
 select coalesce(jsonb_agg(z),'[]'::jsonb) into filas from jsonb_array_elements(cartera->'gestiones_riesgo') z
 where z->>'estado'='pendiente' and not exists(select 1 from seguimiento_escuela.contacto_inicial_motivos m where m.rut=z->>'rut' and m.ck=z->>'ck' and m.fuente=z->>'fuente' and m.periodo=z->>'periodo');
 if accion='preparar' then
  for student in select z->>'rut' rut,array_agg(distinct z->>'fuente' order by z->>'fuente') motivos,jsonb_agg(z) riesgos
     from jsonb_array_elements(filas) z group by z->>'rut' order by z->>'rut' loop
    causas:=student.motivos;
    cuerpo:='Estimada/o estudiante,'||chr(10)||chr(10)||'Desde la Escuela de Gestión, Negocios y Marítima queremos acompañarte en tu progreso académico. Te invitamos a revisar tu situación académica en el portal institucional.';
    if 'notas'=any(causas) then cuerpo:=cuerpo||chr(10)||'- Revisa tus resultados y contacta a tu jefatura para orientar las acciones académicas que correspondan.';end if;
    if 'conexion'=any(causas) then cuerpo:=cuerpo||chr(10)||'- Revisa el Campus Virtual y retoma tus actividades. Si tienes dificultades de acceso, indícanos cómo podemos apoyarte.';end if;
    if 'ent'=any(causas) then cuerpo:=cuerpo||chr(10)||'- Revisa tus resultados ENT y las alternativas de reforzamiento disponibles en el CSD.';end if;
    cuerpo:=cuerpo||chr(10)||chr(10)||'Si existe alguna dificultad académica o personal que esté afectando tu avance, te invitamos a responder este correo para orientarte. Puedes acceder a los recursos del CSD en https://csd-ipg.github.io/Simulador/.'||chr(10)||chr(10)||'Saludos cordiales,'||chr(10)||'Escuela de Gestión, Negocios y Marítima · IPG';
    insert into seguimiento_escuela.contacto_inicial_envios(rut,asunto,cuerpo,preparado_por)
    values(student.rut,'Acompañamiento y seguimiento académico · IPG',cuerpo,actor) returning id into envio;
    insert into seguimiento_escuela.contacto_inicial_motivos(rut,ck,fuente,periodo,corte,envio_id)
    select z->>'rut',z->>'ck',z->>'fuente',z->>'periodo',(z->>'corte')::date,envio from jsonb_array_elements(student.riesgos) z;
    n:=n+1;motivos_n:=motivos_n+jsonb_array_length(student.riesgos);
  end loop;
  filas:='[]'::jsonb;
 end if;
 select count(distinct z->>'rut') into total from jsonb_array_elements(filas) z;
 select count(*) into falta from seguimiento_escuela.contacto_inicial_envios e where estado='pendiente_correo';
 return jsonb_build_object('estudiantes_elegibles',total,'motivos_elegibles',jsonb_array_length(filas),
  'notas',(select count(distinct z->>'rut') from jsonb_array_elements(filas) z where z->>'fuente'='notas'),
  'conexion',(select count(distinct z->>'rut') from jsonb_array_elements(filas) z where z->>'fuente'='conexion'),
  'ent',(select count(distinct z->>'rut') from jsonb_array_elements(filas) z where z->>'fuente'='ent'),
  'preparados_ahora',n,'motivos_preparados_ahora',motivos_n,
  'sin_correo_verificado',falta,'enviados',(select count(*) from seguimiento_escuela.contacto_inicial_envios e where estado='enviado'),
  'transportador_habilitado',false);
 end $$;
 revoke all on function public.seguimiento_contacto_inicial(text,jsonb) from public,anon;
 grant execute on function public.seguimiento_contacto_inicial(text,jsonb) to authenticated;
