-- Seguimiento integral: las fuentes y sus fichas históricas permanecen intactas.
create function seguimiento_escuela.integral_rut(v text) returns text language sql immutable strict set search_path='' as $$
 select coalesce(nullif(ltrim(split_part(upper(regexp_replace(v,'[.\\s]','','g')),'-',1),'0'),''),'0')||'-'||split_part(upper(regexp_replace(v,'[.\\s]','','g')),'-',2)
$$;
create function seguimiento_escuela.integral_carrera(v text) returns text language sql immutable strict set search_path='' as $$
 select regexp_replace(translate(lower(trim(v)),'áéíóúüñ','aeiouun'),'[^a-z0-9]','','g')
$$;
create table seguimiento_escuela.integral_casos(
 rut text not null, clave_carrera text not null, carrera text not null, nombre text not null,
 responsable text, supervisor text, periodo text not null check(periodo ~ '^20[0-9]{2}-(0[1-9]|10)$'),
 cerrado boolean not null default false, proximo date, evidencia text not null default 'No solicitada',
 creado timestamptz not null default now(), primary key(rut,clave_carrera));
create table seguimiento_escuela.integral_gestiones(
 id uuid primary key, rut text not null, clave_carrera text not null, periodo text not null,
 autor text not null, fecha timestamptz not null default clock_timestamp(),
 canal text not null, resultado text not null, nota text not null, causas text[] not null,
 csd text not null default '', evidencia text not null, proxima date, derivacion text not null default '',
 foreign key(rut,clave_carrera) references seguimiento_escuela.integral_casos(rut,clave_carrera));
create index integral_gestiones_caso_fecha on seguimiento_escuela.integral_gestiones(rut,clave_carrera,fecha desc);
alter table seguimiento_escuela.integral_casos enable row level security;
alter table seguimiento_escuela.integral_gestiones enable row level security;
revoke all on seguimiento_escuela.integral_casos,seguimiento_escuela.integral_gestiones from public,anon,authenticated;

-- Un vínculo de gestión vigente permite consultar las tres fuentes de la misma carrera.
-- Una ficha histórica cerrada permite consultar su período, sin ampliar el acceso vigente.
create function seguimiento_escuela.integral_vinculos(mail text, dir boolean)
returns table(rut text, ck text, periodo text, carrera text,nombre text,responsable text,supervisor text,abierto boolean,origen text,estado text,proximo date,clave_rut text)
language sql stable set search_path='' as $$
 select seguimiento_escuela.integral_rut(f.rut),seguimiento_escuela.integral_carrera(f.carrera),f.periodo,f.carrera,f.nombre,f.responsable,f.supervisor,
 f.vigente and not f.cerrado,'notas',case when f.cerrado then 'Cerrado' when not f.vigente then 'Archivado' else coalesce(g.resultado,'Pendiente') end,f.proximo,f.rut
 from seguimiento_escuela.fichas f left join lateral
 (select e.resultado from seguimiento_escuela.gestiones e where e.periodo=f.periodo and e.rut=f.rut order by e.fecha desc,e.id desc limit 1) g on true
 where dir or f.responsable=mail or f.supervisor=mail
 union all
 select seguimiento_escuela.integral_rut(d.rut),seguimiento_escuela.integral_carrera(d.carrera),d.periodo,d.carrera,coalesce(a.nombre,d.rut),d.responsable,d.supervisor,
 coalesce(g.resultado,'Pendiente') not in ('Cerrado por reconexión','Cerrado por no respuesta','Cierre manual'),'conexion',coalesce(g.resultado,'Pendiente'),
 coalesce(g.proxima,case when g.resultado is null then seguimiento_escuela.plazo_habil((d.creado at time zone 'America/Santiago')::date,5) end),d.rut
 from seguimiento_escuela.conexion_derivaciones d
 left join lateral (select e.resultado,e.proxima from seguimiento_escuela.conexion_gestiones e where e.periodo=d.periodo and e.rut=d.rut and e.carrera=d.carrera order by e.fecha desc,e.id desc limit 1) g on true
 left join lateral (select min(x->>'name') nombre from seguimiento_escuela.conexion_cortes c cross join lateral jsonb_array_elements(c.filas) x where c.id=d.corte_id and x->>'rut'=d.rut and x->>'career'=d.carrera) a on true
 where dir or d.responsable=mail or d.supervisor=mail
 union all
 select c.rut,c.clave_carrera,c.periodo,c.carrera,c.nombre,c.responsable,c.supervisor,not c.cerrado,'integral',case when c.cerrado then 'Cerrado' else coalesce(g.resultado,'Pendiente') end,c.proximo,c.rut
 from seguimiento_escuela.integral_casos c left join lateral (select e.resultado from seguimiento_escuela.integral_gestiones e where e.rut=c.rut and e.clave_carrera=c.clave_carrera order by e.fecha desc,e.id desc limit 1) g on true
 where dir or c.responsable=mail or c.supervisor=mail;
$$;
-- Proyección única del último corte por período. No se devuelve la planilla original.
create function seguimiento_escuela.integral_datos(mail text, dir boolean, objetivo text default null)
returns jsonb language sql stable set search_path='' as $$
with vinculos as materialized (select * from seguimiento_escuela.integral_vinculos(mail,dir) v where objetivo is null or v.rut=objetivo),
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
 select i.* from identificado i
 where (objetivo is null or i.rut=objetivo) and (dir or exists(select 1 from vinculos v where v.rut=i.rut and v.ck=i.ck and (v.abierto or v.periodo=i.periodo)))),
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

create function public.seguimiento_integral(accion text, datos jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u jsonb; dir boolean; mail text; r text:=datos->>'rut'; k text:=datos->>'ck'; p text; persona jsonb; carrera text; nombre text; v seguimiento_escuela.integral_casos%rowtype; origen record; idv uuid; res text; canal text; nota text; csd text; derivacion text; v_evidencia text; fecha date; hoy date:=(now() at time zone 'America/Santiago')::date; causas text[]; asignado text; sup text; intentos int; ultimo text;
begin
 if auth.uid() is null then raise exception 'Autenticación requerida' using errcode='42501';end if;
 u:=public.seguimiento_academico('inicio','{}'::jsonb); dir:=u->>'role'='Dirección';mail:=u->>'email';
 if accion='listar' then return seguimiento_escuela.integral_datos(mail,dir,null);end if;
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
  return persona;
 end if;
 if accion not in ('asignar','registrar','reabrir','cerrar_sin_respuesta') or k is null or k !~ '^[a-z0-9]{1,250}$' then raise exception 'Acción inválida';end if;
 if accion='asignar' and not dir then raise exception 'Acción reservada a Dirección' using errcode='42501';end if;
 perform pg_advisory_xact_lock(hashtext('integral:'||r),hashtext(k));
 select * into v from seguimiento_escuela.integral_casos c where c.rut=r and c.clave_carrera=k for update;
 if found and not dir and mail is distinct from v.responsable and mail is distinct from v.supervisor then raise exception 'Caso no disponible para esta cuenta' using errcode='42501';end if;
 if not found then
  select v0.* into origen from seguimiento_escuela.integral_vinculos(mail,dir) v0 where v0.rut=r and v0.ck=k and v0.abierto and v0.origen<>'integral' order by v0.periodo desc,v0.origen limit 1;
  if accion<>'asignar' and not found then raise exception 'Debe existir una asignación vigente; solicite a Dirección' using errcode='42501';end if;
  persona:=seguimiento_escuela.integral_datos(mail,dir,r);
  select x->>'carrera',coalesce(nullif(x->>'nombre',''),r),x->>'periodo' into carrera,nombre,p from jsonb_array_elements(persona->'fuentes') x where x->>'ck'=k order by x->>'periodo' desc,x->>'corte' desc limit 1;
  if carrera is null then select x->>'carrera',coalesce(nullif(x->>'nombre',''),r),x->>'periodo' into carrera,nombre,p from jsonb_array_elements(persona->'vinculos') x where x->>'ck'=k order by x->>'periodo' desc limit 1;end if;
  if carrera is null then raise exception 'Ficha no disponible' using errcode='42501';end if;
  asignado:=origen.responsable;sup:=origen.supervisor;
  if accion='asignar' then asignado:=nullif(lower(trim(datos->>'responsable')),'');sup:=nullif(lower(trim(datos->>'supervisor')),'');end if;
  if asignado is null and sup is null then raise exception 'Asigne al menos un responsable o supervisor';end if;
  if (asignado is not null and not exists(select 1 from seguimiento_escuela.equipo e where e.email=asignado and e.activo)) or (sup is not null and not exists(select 1 from seguimiento_escuela.equipo e where e.email=sup and e.activo)) then raise exception 'Responsable o supervisor no habilitado';end if;
  insert into seguimiento_escuela.integral_casos(rut,clave_carrera,carrera,nombre,responsable,supervisor,periodo,proximo)
    values(r,k,carrera,nombre,asignado,sup,p,seguimiento_escuela.plazo_habil(hoy,5)) returning * into v;
 end if;
 if accion='asignar' then
  asignado:=nullif(lower(trim(datos->>'responsable')),'');sup:=nullif(lower(trim(datos->>'supervisor')),'');
  if (asignado is null and sup is null) or (asignado is not null and not exists(select 1 from seguimiento_escuela.equipo e where e.email=asignado and e.activo)) or (sup is not null and not exists(select 1 from seguimiento_escuela.equipo e where e.email=sup and e.activo)) then raise exception 'Asigne al menos un integrante habilitado';end if;
  update seguimiento_escuela.integral_casos c set responsable=asignado,supervisor=sup where c.rut=r and c.clave_carrera=k;
  return jsonb_build_object('ok',true);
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
end;$$;
revoke all on function seguimiento_escuela.integral_rut(text),seguimiento_escuela.integral_carrera(text),seguimiento_escuela.integral_vinculos(text,boolean),seguimiento_escuela.integral_datos(text,boolean,text) from public,anon,authenticated;
revoke all on function public.seguimiento_integral(text,jsonb) from public,anon;
grant execute on function public.seguimiento_integral(text,jsonb) to authenticated;