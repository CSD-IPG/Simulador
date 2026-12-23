CREATE OR REPLACE FUNCTION seguimiento_escuela.integral_riesgos_actuales(objetivo text DEFAULT NULL)
RETURNS TABLE(rut text,ck text,periodo text,carrera text,nombre text,fuente text)
LANGUAGE sql STABLE SET search_path TO ''
AS $function$
WITH periodos as (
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
visibles as materialized (select * from identificado),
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
 rutas AS (select f.rut,f.ck,f.periodo,f.carrera,f.nombre,f.fuente from fuentes f where f.riesgo is true)
select * from rutas;
$function$;
REVOKE ALL ON FUNCTION seguimiento_escuela.integral_riesgos_actuales(text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION seguimiento_escuela.integral_vinculos(mail text, dir boolean)
 RETURNS TABLE(rut text, ck text, periodo text, carrera text, nombre text, responsable text, supervisor text, abierto boolean, origen text, estado text, proximo date, clave_rut text)
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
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
 where dir or c.responsable=mail or c.supervisor=mail 
 union all
 select r.rut,r.ck,r.periodo,r.carrera,coalesce(nullif(r.nombre,''),r.rut),e.email,s.email,true,'automatico','Asignado automáticamente',null::date,r.rut
 from (
  select distinct on(z.rut,z.ck) z.* from seguimiento_escuela.integral_riesgos_actuales() z
  where not exists(select 1 from seguimiento_escuela.fichas f
     where seguimiento_escuela.integral_rut(f.rut)=z.rut and seguimiento_escuela.integral_carrera(f.carrera)=z.ck
       and ((f.periodo=z.periodo and z.fuente='notas') or (f.vigente and not f.cerrado and (f.responsable is not null or f.supervisor is not null))))
  and not exists(select 1 from seguimiento_escuela.conexion_derivaciones d
     left join lateral (select g.resultado from seguimiento_escuela.conexion_gestiones g where g.periodo=d.periodo and g.rut=d.rut and g.carrera=d.carrera order by g.fecha desc,g.id desc limit 1) g on true
     where seguimiento_escuela.integral_rut(d.rut)=z.rut and seguimiento_escuela.integral_carrera(d.carrera)=z.ck
       and ((d.periodo=z.periodo and z.fuente='conexion') or (coalesce(g.resultado,'Pendiente') not in ('Cerrado por reconexión','Cerrado por no respuesta','Cierre manual') and (d.responsable is not null or d.supervisor is not null))))
  and not exists(select 1 from seguimiento_escuela.integral_casos c where c.rut=z.rut and c.clave_carrera=z.ck)
  order by z.rut,z.ck,z.periodo desc,z.fuente
 ) r
 left join seguimiento_escuela.equipo e on e.email=seguimiento_escuela.responsable_carrera(r.carrera) and e.activo
 left join seguimiento_escuela.equipo s on s.email=seguimiento_escuela.supervisor_carrera(r.carrera) and s.activo
 where (e.email is not null or s.email is not null) and (dir or e.email=mail or s.email=mail);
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
  return persona||jsonb_build_object('observaciones',coalesce((select jsonb_agg(jsonb_build_object('rut',o.rut,'ck',o.clave_carrera,'estado',o.estado,'revisar_el',o.revisar_el)) from seguimiento_escuela.estado_observaciones o where dir or exists(select 1 from jsonb_array_elements(persona->'vinculos') x where x->>'rut'=o.rut and x->>'ck'=o.clave_carrera)),'[]'::jsonb));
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
  return persona;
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

CREATE OR REPLACE FUNCTION public.seguimiento_academico(accion text, datos jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 correo text; direccion boolean; rol text; p text:=datos->>'periodo'; r text:=datos->>'rut';
 destino text:=lower(trim(datos->>'email')); ver int; resp text; entrada jsonb; salida jsonb; eid uuid; esta_cerrada boolean; hoy date:=(now() at time zone 'America/Santiago')::date; sugerida date; definitiva date; anterior date; motivo text; ev_estado text; estado_evidencia text; supervisor_caso text; intentos bigint; mes_inicio date; vigente_caso boolean;
begin
 select lower(email) into correo from auth.users where id=auth.uid() and email_confirmed_at is not null;
 if correo is null then raise exception 'Se requiere una cuenta verificada' using errcode='42501'; end if;
 direccion:=coalesce(public.es_usuario_escuela(),false) and exists
  (select 1 from seguimiento_escuela.direccion where user_id=auth.uid());
 if accion='vincular' then
  -- Una segunda petición, después de una respuesta perdida, confirma la misma identidad.
  if exists(select 1 from seguimiento_escuela.equipo where email=correo and user_id=auth.uid() and activo) then return 'true'; end if;
  update seguimiento_escuela.equipo set user_id=auth.uid(), activacion_hash=null, vence=null
   where email=correo and activo and user_id is null and vence>now() and length(datos->>'codigo')=64
    and activacion_hash=sha256(convert_to(datos->>'codigo','UTF8'));
  if not found then raise exception 'El enlace de activación no es válido o ya venció' using errcode='42501'; end if;
  return 'true';
 end if;
 select e.rol into rol from seguimiento_escuela.equipo e where e.email=correo and e.user_id=auth.uid() and activo;
 if not direccion and rol is null then raise exception 'La cuenta no tiene acceso al seguimiento' using errcode='42501'; end if;
 if not direccion and accion not in ('inicio','leer','intervenir','reprogramar','cerrar_sin_respuesta','reabrir','alertas','leer_alerta') then
  raise exception 'Acción reservada a la Dirección de Escuela' using errcode='42501';
 end if;
 if accion='alertas' then
  perform seguimiento_escuela.generar_alertas(hoy);
  return jsonb_build_object('items',coalesce((select jsonb_agg(jsonb_build_object('id',a.id,'period',a.periodo,'type',a.tipo,'count',a.cantidad,'date',a.dia,'read',a.leida,'detail',a.detalle) order by a.dia desc,a.id desc) from (select * from seguimiento_escuela.alertas where destinatario=correo order by dia desc,id desc limit 150) a),'[]'::jsonb),'mail',case when direccion then coalesce((select jsonb_agg(jsonb_build_object('date',e.dia,'recipient',e.destinatario,'status',e.estado,'sent_at',e.enviado_en) order by e.dia desc) from (select * from seguimiento_escuela.envios_alertas order by dia desc limit 100) e),'[]'::jsonb) else '[]'::jsonb end);
 end if;
 if accion='leer_alerta' then update seguimiento_escuela.alertas set leida=true where id=(datos->>'id')::bigint and destinatario=correo; return 'true'; end if;
 if accion='activacion' and direccion then
  entrada:=to_jsonb(replace(gen_random_uuid()::text,'-','') || replace(gen_random_uuid()::text,'-',''));
  update seguimiento_escuela.equipo set activacion_hash=sha256(convert_to(entrada#>>'{}','UTF8')),vence=now()+interval '48 hours'
   where email=destino and activo and user_id is null;
  if not found then raise exception 'El integrante debe estar habilitado y pendiente de activación'; end if;
  return jsonb_build_object('codigo',entrada,'vence',now()+interval '48 hours');
 end if;
 if accion='inicio' then
  return jsonb_build_object('email',correo,'role',case when direccion then 'Dirección' else rol end,
   'periods',coalesce((select jsonb_agg(jsonb_build_object('period',c.periodo,'version',c.version,'updated',c.actualizado) order by c.periodo desc)
    from seguimiento_escuela.cierres c where direccion or exists(select 1 from seguimiento_escuela.fichas f where f.periodo=c.periodo and (f.responsable=correo or f.supervisor=correo))),'[]'::jsonb),
   'members',case when direccion then coalesce((select jsonb_agg(jsonb_build_object('email',email,'role',e.rol,'active',activo,'linked',e.user_id is not null,'expires',e.vence) order by email) from seguimiento_escuela.equipo e),'[]'::jsonb) else '[]'::jsonb end);
 end if;
 if accion='equipo' and direccion then
  if destino is null or length(destino)>254 or destino !~ '^[^ @]+@[^ @]+\.[^ @]+$' or datos->>'role' is null or datos->>'role' not in ('Jefatura','Consejería') or jsonb_typeof(datos->'active') is distinct from 'boolean' then raise exception 'Revise el correo y el perfil'; end if;
  insert into seguimiento_escuela.equipo(email,rol,activo) values(destino,datos->>'role',(datos->>'active')::boolean)
   on conflict(email) do update set rol=excluded.rol,activo=excluded.activo,
   activacion_hash=case when excluded.activo then equipo.activacion_hash end,
   vence=case when excluded.activo then equipo.vence end;
  return 'true';
 end if;
 if accion='sugerencias_estado_academico' then
  if coalesce(datos->>'mes','') !~ '^(19|20)[0-9]{2}-(0[1-9]|1[0-2])$' then raise exception 'Mes inválido'; end if;
  mes_inicio:=((datos->>'mes')||'-01')::date;
  return coalesce((
   select jsonb_agg(jsonb_build_object('periodo',f.periodo,'rut',f.rut,'nombre',f.nombre,'carrera',f.carrera,
    'responsable',f.responsable,'fecha',f.cerrado_en,'intentos',substring(g.nota from 'Intentos registrados: ([0-9]+)')::integer)
    order by f.cerrado_en desc,f.periodo,f.rut)
   from seguimiento_escuela.fichas f
   cross join lateral (
    select ev.nota from seguimiento_escuela.gestiones ev
    where ev.periodo=f.periodo and ev.rut=f.rut and ev.resultado='Cerrado'
    order by ev.fecha desc,ev.id limit 1
   ) g
   where f.vigente and f.cerrado
     and f.cerrado_en >= (mes_inicio::timestamp at time zone 'America/Santiago')
     and f.cerrado_en < ((mes_inicio+interval '1 month') at time zone 'America/Santiago')
     and g.nota ~ '^Cierre por falta de respuesta[.] Intentos registrados: ([3-9]|[1-9][0-9]+)[.]$'
  ),'[]'::jsonb);
 end if;
 if p is null or p !~ '^(19|20)[0-9]{2}-(0[1-9]|10)$' then raise exception 'Período inválido'; end if;
 if accion='importar' and direccion then
  perform pg_advisory_xact_lock(hashtext('seguimiento_escuela'),hashtext(p));
  select version into ver from seguimiento_escuela.cierres where periodo=p;
  if datos->>'expected' is null or coalesce(ver,0)<>(datos->>'expected')::int then raise exception 'El cierre cambió. Actualice y vuelva a validar el archivo.'; end if;
  entrada:=datos->'rows';
  if jsonb_typeof(entrada) is distinct from 'array' or coalesce(length(trim(datos->>'filename')),0) not between 1 and 255 then raise exception 'Archivo inválido'; end if;
  if jsonb_array_length(entrada) not between 1 and 25000 then raise exception 'El cierre debe incluir entre 1 y 25.000 inscripciones'; end if;
  if exists(select 1 from jsonb_array_elements(entrada) a where coalesce(length(a->>'rut'),0) not between 2 and 20 or coalesce(length(a->>'name'),0)=0 or coalesce(length(a->>'careerCode'),0)=0 or coalesce(length(a->>'subjectCode'),0)=0 or coalesce(length(a->>'studentCode'),0)=0 or jsonb_typeof(a->'grade') is distinct from 'number' or not ((a->>'grade')::numeric in (0,1) or (a->>'grade')::numeric between 1.1 and 7)) then raise exception 'Hay datos de inscripción incompletos o notas inválidas'; end if;
  if exists(select 1 from jsonb_array_elements(entrada) a group by a->>'studentCode',a->>'careerCode',a->>'subjectCode',a->>'section' having count(*)>1) then raise exception 'Hay inscripciones duplicadas'; end if;
  insert into seguimiento_escuela.cierres values(p,coalesce(ver,0)+1,datos->>'filename',entrada,now())
   on conflict(periodo) do update set version=excluded.version,archivo=excluded.archivo,filas=excluded.filas,actualizado=excluded.actualizado;
  update seguimiento_escuela.fichas set vigente=false where periodo=p and vigente;
  insert into seguimiento_escuela.fichas(periodo,rut,nombre,carrera,vigente)
    select distinct on (a->>'rut') p,a->>'rut',a->>'name',a->>'career',true from jsonb_array_elements(entrada) a where (a->>'grade')::numeric<4 order by a->>'rut',a->>'career'
   on conflict(periodo,rut) do update set vigente=true,nombre=excluded.nombre,carrera=excluded.carrera;
  return jsonb_build_object('version',coalesce(ver,0)+1);
 end if;
 if accion in ('leer','reporte') then
  select jsonb_build_object('filename',case when direccion then c.archivo else '' end,'version',c.version,
   'rows',case when direccion then c.filas else coalesce((select jsonb_agg(jsonb_build_object('rut',f.rut,'name',a->>'name','career',a->>'career','careerCode',a->>'careerCode',
    'subject',a->>'subject','subjectCode',a->>'subjectCode','section',a->>'section','grade',a->'grade','review',a->'review')) from jsonb_array_elements(c.filas) a join seguimiento_escuela.fichas f on f.periodo=p and f.rut=a->>'rut' where (f.responsable=correo or f.supervisor=correo) and f.vigente and (a->>'grade')::numeric<4),'[]'::jsonb) end,
   'tracking',coalesce((select jsonb_object_agg(f.rut,jsonb_build_object('enlace',f.enlace_aviso,'name',f.nombre,'career',f.carrera,'active',f.vigente,'assignee',f.responsable,'closed',f.cerrado,'closed_at',f.cerrado_en,'closed_by',f.cerrado_por,'due',f.proximo,'suggested_due',f.sugerido,'evidence',f.evidencia,'schedule_history',f.historial_plazos,'supervisor',f.supervisor,'solicitudes_ipg',coalesce((select jsonb_agg(to_jsonb(s)-'rut' order by s.enviada_en desc) from seguimiento_escuela.solicitudes_ipg s where s.rut=upper(regexp_replace(f.rut,'[.\s-]','','g'))),'[]'::jsonb),'events',
    coalesce((select jsonb_agg(jsonb_build_object('id',g.id,'author',g.autor,'created_at',g.fecha,'channel',g.canal,'outcome',g.resultado,'note',g.nota,'csd',g.csd,'referral',g.derivacion,'next_date',g.proxima,'suggested_date',g.sugerida,'reschedule_reason',g.motivo_fecha,'evidence',g.evidencia) order by g.fecha desc,g.id) from seguimiento_escuela.gestiones g where g.periodo=p and g.rut=f.rut),'[]'::jsonb))) from seguimiento_escuela.fichas f where f.periodo=p and (direccion or f.responsable=correo or f.supervisor=correo)),'{}'::jsonb))
   into salida from seguimiento_escuela.cierres c where c.periodo=p and (direccion or exists(select 1 from seguimiento_escuela.fichas f where f.periodo=p and (f.responsable=correo or f.supervisor=correo)));
  if salida is null then raise exception 'Cierre no disponible' using errcode='42501'; end if;
  return salida;
 end if;
 if accion in ('asignar','intervenir','reprogramar','cerrar_sin_respuesta','reabrir') then
  select responsable,cerrado,proximo,evidencia,supervisor,vigente into resp,esta_cerrada,anterior,estado_evidencia,supervisor_caso,vigente_caso from seguimiento_escuela.fichas where periodo=p and rut=r for update;
  if not found or (not direccion and resp is distinct from correo and supervisor_caso is distinct from correo) then raise exception 'Ficha no disponible' using errcode='42501'; end if;
  if accion='reabrir' then
   if not vigente_caso or not esta_cerrada then raise exception 'Solo se puede reabrir una ficha cerrada de un ciclo vigente'; end if;
   motivo:=trim(coalesce(datos->>'note',''));
   if length(motivo) not between 1 and 1000 or coalesce(datos->>'channel','') not in ('Correo institucional','Llamada','Reunión','Aula virtual','Otro') then
    raise exception 'Indique el canal y el motivo de la reapertura';
   end if;
   sugerida:=seguimiento_escuela.plazo_habil(hoy,5);
   insert into seguimiento_escuela.gestiones(id,periodo,rut,autor,canal,resultado,nota,csd,derivacion,proxima,sugerida,motivo_fecha,evidencia)
    values(gen_random_uuid(),p,r,correo,datos->>'channel','Contacto efectivo','Caso reabierto. '||motivo,'','',sugerida,sugerida,'',estado_evidencia);
   update seguimiento_escuela.fichas
    set cerrado=false,cerrado_en=null,cerrado_por=null,proximo=sugerida,sugerido=sugerida
    where periodo=p and rut=r;
   return 'true';
  end if;
  if esta_cerrada then raise exception 'La ficha está cerrada y disponible únicamente para consulta'; end if;
  if accion='asignar' and direccion then
   raise exception 'La asignación es automática por carrera; no se modifica desde la ficha' using errcode='42501';
  elsif accion='reprogramar' then
   definitiva:=nullif(datos->>'next_date','')::date; motivo:=trim(coalesce(datos->>'reason','')); if definitiva is null or definitiva<hoy or length(motivo) not between 1 and 1000 then raise exception 'Indique una fecha vigente y justificación'; end if;
   if anterior is distinct from nullif(datos->>'prev','')::date then raise exception 'La fecha cambió; actualice la ficha'; end if;
   update seguimiento_escuela.fichas set proximo=definitiva,historial_plazos=historial_plazos||jsonb_build_array(jsonb_build_object('previous',anterior,'next',definitiva,'reason',motivo,'author',correo,'at',now())) where periodo=p and rut=r; return 'true';
  elsif accion='cerrar_sin_respuesta' then
   if estado_evidencia='Recibida' then raise exception 'Revise la evidencia recibida antes del cierre'; end if;
   select count(*) into intentos from seguimiento_escuela.gestiones g
    where g.periodo=p and g.rut=r and g.resultado='Intento sin respuesta'
      and g.fecha>coalesce((select max(prev.fecha) from seguimiento_escuela.gestiones prev
        where prev.periodo=p and prev.rut=r and prev.resultado='Contacto efectivo'),'-infinity'::timestamptz);
   if intentos<3 then raise exception 'Se requieren al menos tres intentos sin respuesta registrados desde el último contacto efectivo'; end if;
   ev_estado:=case when estado_evidencia='Pendiente' then 'No recibida' else estado_evidencia end;
   insert into seguimiento_escuela.gestiones(id,periodo,rut,autor,canal,resultado,nota,csd,derivacion,proxima,sugerida,motivo_fecha,evidencia)
    values(gen_random_uuid(),p,r,correo,'Otro','Cerrado','Cierre por falta de respuesta. Intentos registrados: '||intentos||'.','','',null,null,'',ev_estado);
   update seguimiento_escuela.fichas set cerrado=true,cerrado_en=now(),cerrado_por=correo,proximo=null,sugerido=null,evidencia=ev_estado where periodo=p and rut=r;
   return 'true';
  elsif accion='intervenir' then
   if coalesce(datos->>'channel','') not in ('Correo institucional','Llamada','Reunión','Aula virtual','Otro') or coalesce(datos->>'outcome','') not in ('Intento sin respuesta','Contacto efectivo','Derivado','Cerrado') or coalesce(length(trim(datos->>'note')),0) not between 1 and 4000 or coalesce(length(datos->>'referral'),0)>300 or coalesce(length(datos->>'csd'),0)>300 or (datos->>'outcome'='Derivado' and coalesce(length(trim(datos->>'referral')),0)=0) then raise exception 'Complete canal, resultado, observación y, si corresponde, área de derivación'; end if;
   if (datos->>'outcome'='Cerrado') is distinct from (coalesce(datos->>'cerrar','false')='true') then raise exception 'Para cerrar la ficha seleccione la casilla de cierre y el resultado Cerrado'; end if;
   if datos->>'outcome'='Cerrado' and nullif(trim(coalesce(datos->>'next_date','')),'') is not null then raise exception 'Una ficha cerrada no puede tener próximo seguimiento'; end if;
   eid:=(datos->>'id')::uuid;
   if exists(select 1 from seguimiento_escuela.gestiones where id=eid and periodo=p and rut=r and autor=correo) then return 'true'; end if;
   ev_estado:=coalesce(nullif(datos->>'evidence',''),estado_evidencia,'No solicitada');
   if ev_estado not in ('No solicitada','Pendiente','Recibida','Revisada','No recibida') then raise exception 'Estado de evidencia inválido'; end if;
   if length(trim(coalesce(datos->>'csd','')))>0 then ev_estado:='Pendiente'; end if;
   if datos->>'outcome'='Cerrado' then if ev_estado='Pendiente' or ev_estado='Recibida' then raise exception 'Registre la revisión o no recepción de la evidencia antes del cierre'; end if; sugerida:=null; definitiva:=null; else sugerida:=case when length(trim(coalesce(datos->>'csd','')))>0 then hoy+28 else seguimiento_escuela.plazo_habil(hoy,5) end; definitiva:=coalesce(nullif(datos->>'next_date','')::date,sugerida); if definitiva<hoy then raise exception 'La fecha no puede ser anterior a hoy'; end if; end if;
   motivo:=trim(coalesce(datos->>'reason','')); if definitiva is distinct from sugerida and length(motivo) not between 1 and 1000 then raise exception 'Justifique la modificación de la fecha automática'; end if;
   insert into seguimiento_escuela.gestiones(id,periodo,rut,autor,canal,resultado,nota,csd,derivacion,proxima,sugerida,motivo_fecha,evidencia)
    values(eid,p,r,correo,datos->>'channel',datos->>'outcome',trim(datos->>'note'),coalesce(datos->>'csd',''),coalesce(datos->>'referral',''),definitiva,sugerida,motivo,ev_estado) on conflict(id) do nothing;
   if not exists(select 1 from seguimiento_escuela.gestiones where id=eid and periodo=p and rut=r and autor=correo) then raise exception 'Identificador de intervención inválido'; end if;
   update seguimiento_escuela.fichas set proximo=definitiva,sugerido=sugerida,evidencia=ev_estado where periodo=p and rut=r;
   if datos->>'outcome'='Cerrado' then update seguimiento_escuela.fichas set cerrado=true,cerrado_en=now(),cerrado_por=correo where periodo=p and rut=r; end if;
   return 'true';
  end if;
 end if;
 raise exception 'Acción no autorizada' using errcode='42501';
end;
$function$;
