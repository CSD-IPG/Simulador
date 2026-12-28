-- Indicador histórico de acceso/actividad CSD, limitado a los RUT de la cartera ya autorizada.
CREATE OR REPLACE FUNCTION seguimiento_escuela.csd_rut_acceso(v text)
RETURNS text LANGUAGE sql IMMUTABLE STRICT SET search_path TO ''
AS $$
 WITH limpio AS (SELECT upper(regexp_replace(v,'[.\s]','','g')) s),
 compacto AS (SELECT replace(s,'-','') n FROM limpio WHERE s ~ '^[0-9]{1,9}-?[0-9K]$')
 SELECT coalesce(nullif(ltrim(left(n,length(n)-1),'0'),''),'0')||'-'||right(n,1)
 FROM compacto
$$;
REVOKE ALL ON FUNCTION seguimiento_escuela.csd_rut_acceso(text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION seguimiento_escuela.csd_accesos_cartera(persona jsonb)
RETURNS jsonb LANGUAGE sql STABLE SET search_path TO ''
AS $$
 WITH autorizados AS MATERIALIZED (
   SELECT DISTINCT x->>'rut' rut
   FROM jsonb_array_elements(coalesce(persona->'fuentes','[]'::jsonb)||coalesce(persona->'vinculos','[]'::jsonb)||coalesce(persona->'casos','[]'::jsonb)) x
   WHERE x->>'rut' IS NOT NULL
 ),
 no_estudiantes AS MATERIALIZED (
   SELECT session_id FROM public.accesos_csd WHERE tipo_usuario IN ('docente','colaborador') AND session_id IS NOT NULL
   UNION SELECT session_id FROM public.identificaciones_csd WHERE perfil IN ('docente','colaborador') AND session_id IS NOT NULL
   UNION SELECT session_id FROM public.perfiles_participacion_csd WHERE perfil IN ('docente','colaborador') AND session_id IS NOT NULL
 ),
 registros AS (
   SELECT seguimiento_escuela.csd_rut_acceso(a.rut_declarado) rut,a.fecha FROM public.accesos_csd a WHERE a.tipo_usuario='estudiante'
   UNION ALL
   SELECT seguimiento_escuela.csd_rut_acceso(i.rut),i.fecha FROM public.identificaciones_csd i WHERE i.perfil='estudiante'
   UNION ALL
   SELECT seguimiento_escuela.csd_rut_acceso(s.rut_id),s.ultima_actividad FROM public.sesiones_consolidadas s
   WHERE s.eventos_registrados>0 AND NOT EXISTS (SELECT 1 FROM no_estudiantes n WHERE n.session_id=s.session_id)
 ),
 encontrados AS (
   SELECT a.rut,max(r.fecha) ultimo_acceso
   FROM autorizados a JOIN registros r ON r.rut=a.rut
   WHERE r.fecha IS NOT NULL GROUP BY a.rut
 )
 SELECT coalesce(jsonb_agg(jsonb_build_object('rut',rut,'ultimo_acceso',ultimo_acceso) ORDER BY rut),'[]'::jsonb) FROM encontrados;
$$;
REVOKE ALL ON FUNCTION seguimiento_escuela.csd_accesos_cartera(jsonb) FROM PUBLIC, anon, authenticated;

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
  return persona||jsonb_build_object('csd_accesos',seguimiento_escuela.csd_accesos_cartera(persona))||jsonb_build_object('observaciones',coalesce((select jsonb_agg(jsonb_build_object('rut',o.rut,'ck',o.clave_carrera,'estado',o.estado,'revisar_el',o.revisar_el)) from seguimiento_escuela.estado_observaciones o where dir or exists(select 1 from jsonb_array_elements(persona->'vinculos') x where x->>'rut'=o.rut and x->>'ck'=o.clave_carrera)),'[]'::jsonb));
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
  return persona||jsonb_build_object('csd_accesos',seguimiento_escuela.csd_accesos_cartera(persona));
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
