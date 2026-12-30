-- Supervisión transversal: solo consulta, sin suplantar Dirección ni modificar asignaciones.
ALTER TABLE seguimiento_escuela.equipo DROP CONSTRAINT equipo_rol_check, ADD CONSTRAINT equipo_rol_check CHECK (rol IN ('Jefatura','Consejería','Supervisión'));
CREATE OR REPLACE FUNCTION public.seguimiento_academico(accion text, datos jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 correo text; direccion boolean; rol text; supervision boolean:=false; p text:=datos->>'periodo'; r text:=datos->>'rut';
 destino text:=lower(trim(datos->>'email')); ver int; resp text; entrada jsonb; salida jsonb; eid uuid; esta_cerrada boolean; hoy date:=(now() at time zone 'America/Santiago')::date; sugerida date; definitiva date; anterior date; motivo text; ev_estado text; estado_evidencia text; supervisor_caso text; intentos bigint; mes_inicio date; vigente_caso boolean;
begin
 select lower(email) into correo from auth.users where id=auth.uid() and email_confirmed_at is not null;
 if correo is null then raise exception 'Se requiere una cuenta verificada' using errcode='42501'; end if;
 direccion:=coalesce(public.es_usuario_escuela(),false) and exists
  (select 1 from seguimiento_escuela.direccion where user_id=auth.uid());
 if accion='vincular' then
  -- Una segunda petición, después de una respuesta perdida, confirma la misma identidad.
  if exists(select 1 from seguimiento_escuela.equipo where email=correo and user_id=auth.uid() and activo and equipo.rol in ('Jefatura','Supervisión')) then return 'true'; end if;
  update seguimiento_escuela.equipo set user_id=auth.uid(), activacion_hash=null, vence=null
   where email=correo and activo and equipo.rol in ('Jefatura','Supervisión') and user_id is null and vence>now() and length(datos->>'codigo')=64
    and activacion_hash=sha256(convert_to(datos->>'codigo','UTF8'));
  if not found then raise exception 'El enlace de activación no es válido o ya venció' using errcode='42501'; end if;
  return 'true';
 end if;
 select e.rol into rol from seguimiento_escuela.equipo e where e.email=correo and e.user_id=auth.uid() and activo;
 supervision:=coalesce(rol='Supervisión',false) and not direccion;
 if not direccion and (rol is null or rol not in ('Jefatura','Supervisión')) then raise exception 'La cuenta no tiene acceso al seguimiento' using errcode='42501'; end if;
 if supervision and accion not in ('inicio','leer','alertas','leer_alerta') then raise exception 'Supervisión: acceso de consulta' using errcode='42501'; end if;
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
   where email=destino and activo and equipo.rol in ('Jefatura','Supervisión') and user_id is null;
  if not found then raise exception 'El integrante debe estar habilitado y pendiente de activación'; end if;
  return jsonb_build_object('codigo',entrada,'vence',now()+interval '48 hours');
 end if;
 if accion='inicio' then
  return jsonb_build_object('email',correo,'role',case when direccion then 'Dirección' else rol end,
   'periods',coalesce((select jsonb_agg(jsonb_build_object('period',c.periodo,'version',c.version,'updated',c.actualizado) order by c.periodo desc)
    from seguimiento_escuela.cierres c where direccion or supervision or exists(select 1 from seguimiento_escuela.fichas f where f.periodo=c.periodo and (f.responsable=correo or f.supervisor=correo))),'[]'::jsonb),
   'members',case when direccion then coalesce((select jsonb_agg(jsonb_build_object('email',email,'role',e.rol,'active',activo,'linked',e.user_id is not null,'expires',e.vence) order by email) from seguimiento_escuela.equipo e),'[]'::jsonb) else '[]'::jsonb end);
 end if;
 if accion='equipo' and direccion then
  if destino is null or length(destino)>254 or destino !~ '^[^ @]+@[^ @]+\.[^ @]+$' or datos->>'role' is null or datos->>'role' not in ('Jefatura','Consejería','Supervisión') or jsonb_typeof(datos->'active') is distinct from 'boolean' then raise exception 'Revise el correo y el perfil'; end if;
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
    'subject',a->>'subject','subjectCode',a->>'subjectCode','section',a->>'section','grade',a->'grade','review',a->'review')) from jsonb_array_elements(c.filas) a join seguimiento_escuela.fichas f on f.periodo=p and f.rut=a->>'rut' where (supervision or f.responsable=correo or f.supervisor=correo) and f.vigente and (a->>'grade')::numeric<4),'[]'::jsonb) end,
   'tracking',coalesce((select jsonb_object_agg(f.rut,jsonb_build_object('enlace',f.enlace_aviso,'name',f.nombre,'career',f.carrera,'active',f.vigente,'assignee',f.responsable,'closed',f.cerrado,'closed_at',f.cerrado_en,'closed_by',f.cerrado_por,'due',f.proximo,'suggested_due',f.sugerido,'evidence',f.evidencia,'schedule_history',f.historial_plazos,'supervisor',f.supervisor,'solicitudes_ipg',coalesce((select jsonb_agg(to_jsonb(s)-'rut' order by s.enviada_en desc) from seguimiento_escuela.solicitudes_ipg s where s.rut=upper(regexp_replace(f.rut,'[.\s-]','','g'))),'[]'::jsonb),'events',
    coalesce((select jsonb_agg(jsonb_build_object('id',g.id,'author',g.autor,'created_at',g.fecha,'channel',g.canal,'outcome',g.resultado,'note',g.nota,'csd',g.csd,'referral',g.derivacion,'next_date',g.proxima,'suggested_date',g.sugerida,'reschedule_reason',g.motivo_fecha,'evidence',g.evidencia) order by g.fecha desc,g.id) from seguimiento_escuela.gestiones g where g.periodo=p and g.rut=f.rut),'[]'::jsonb))) from seguimiento_escuela.fichas f where f.periodo=p and (direccion or supervision or f.responsable=correo or f.supervisor=correo)),'{}'::jsonb))
   into salida from seguimiento_escuela.cierres c where c.periodo=p and (direccion or supervision or exists(select 1 from seguimiento_escuela.fichas f where f.periodo=p and (f.responsable=correo or f.supervisor=correo)));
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

CREATE OR REPLACE FUNCTION public.seguimiento_integral(accion text, datos jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare u jsonb; dir boolean; supervision boolean; mail text; r text:=datos->>'rut'; k text:=datos->>'ck'; p text; persona jsonb; carrera text; nombre text; v seguimiento_escuela.integral_casos%rowtype; origen record; idv uuid; res text; canal text; nota text; csd text; derivacion text; v_evidencia text; fecha date; hoy date:=(now() at time zone 'America/Santiago')::date; causas text[]; asignado text; sup text; intentos int; ultimo text;
begin
 if auth.uid() is null then raise exception 'Autenticación requerida' using errcode='42501';end if;
 u:=public.seguimiento_academico('inicio','{}'::jsonb); dir:=u->>'role'='Dirección';mail:=u->>'email'; supervision:=u->>'role'='Supervisión';
 if supervision and accion not in ('listar','ficha') then raise exception 'Supervisión: acceso de consulta' using errcode='42501';end if;
 if accion='listar' then
  persona:=seguimiento_escuela.integral_datos(mail,dir or supervision,null);
  return persona||jsonb_build_object('csd_accesos',seguimiento_escuela.csd_accesos_cartera(persona))||jsonb_build_object('nimbi',seguimiento_escuela.nimbi_resumen(mail,dir or supervision))||jsonb_build_object('observaciones',coalesce((select jsonb_agg(jsonb_build_object('rut',o.rut,'ck',o.clave_carrera,'estado',o.estado,'revisar_el',o.revisar_el)) from seguimiento_escuela.estado_observaciones o where dir or supervision or exists(select 1 from jsonb_array_elements(persona->'vinculos') x where x->>'rut'=o.rut and x->>'ck'=o.clave_carrera)),'[]'::jsonb));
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
  persona:=seguimiento_escuela.integral_datos(mail,dir or supervision,r);
  if jsonb_array_length(persona->'fuentes')+jsonb_array_length(persona->'vinculos')=0 then raise exception 'Ficha no disponible' using errcode='42501';end if;
  return persona||jsonb_build_object('csd_accesos',seguimiento_escuela.csd_accesos_cartera(persona))||jsonb_build_object('nimbi',seguimiento_escuela.nimbi_resumen(mail,dir or supervision));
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

CREATE OR REPLACE FUNCTION public.seguimiento_conexion_gestion(accion text, datos jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare u jsonb; dir boolean; supervision boolean; correo text; p text; r text; c text; cid uuid; arr jsonb;
 x seguimiento_escuela.conexion_derivaciones%rowtype; ultimo text; v_resultado text; v_nota text; v_canal text; v_proxima date; v_id uuid; v_intentos int; v_actual text;
begin
 if auth.uid() is null then raise exception 'Autenticación requerida' using errcode='42501'; end if;
 u:=public.seguimiento_academico('inicio','{}'::jsonb);
 dir:=u->>'role'='Dirección'; correo:=u->>'email'; supervision:=u->>'role'='Supervisión';
 if supervision and accion not in ('cola','historial') then raise exception 'Supervisión: acceso de consulta' using errcode='42501';end if;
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
   select d.* from seguimiento_escuela.conexion_derivaciones d where dir or supervision or d.responsable=correo or d.supervisor=correo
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
   'puedeGestionar',not supervision and (dir or d.responsable=correo or d.supervisor=correo)) order by d.creado desc,d.rut,d.carrera)
   from visibles d left join actual a on a.periodo=d.periodo and a.rut=d.rut and a.carrera=d.carrera
   left join inicial i on i.id=d.corte_id and i.rut=d.rut and i.carrera=d.carrera
   left join seguimiento_escuela.fichas f on f.periodo=d.periodo and f.rut=d.rut and (dir or supervision or f.responsable=correo or f.supervisor=correo)
   left join lateral (select e.resultado,e.proxima from seguimiento_escuela.conexion_gestiones e where e.periodo=d.periodo and e.rut=d.rut and e.carrera=d.carrera order by e.fecha desc,e.id desc limit 1) g on true),'[]'::jsonb);
 end if;
 p:=datos->>'periodo'; r:=datos->>'rut'; c:=datos->>'carrera';
 if accion not in ('historial','registrar') then raise exception 'Acción inválida';end if;
 select * into x from seguimiento_escuela.conexion_derivaciones d where d.periodo=p and d.rut=r and d.carrera=c;
 if not found or not (dir or supervision or x.responsable=correo or x.supervisor=correo) then raise exception 'Caso no disponible para esta cuenta' using errcode='42501';end if;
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
end;$function$;

CREATE OR REPLACE FUNCTION public.seguimiento_estado_academico(accion text, datos jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare u jsonb; dir boolean; mail text; r text:=datos->>'rut'; k text:=datos->>'ck'; p text; persona jsonb; carrera text; nombre text; v seguimiento_escuela.estado_observaciones%rowtype; existe boolean; idv uuid; motivo_v text; detalle_v text; revisar_v date; estado_v text; sugerido_v text; hoy date:=(now() at time zone 'America/Santiago')::date;
begin
 if auth.uid() is null then raise exception 'Autenticación requerida' using errcode='42501';end if;
 u:=public.seguimiento_academico('inicio','{}'::jsonb);dir:=u->>'role'='Dirección';mail:=u->>'email';
 if u->>'role'='Supervisión' then raise exception 'Registro especial reservado a Dirección y responsables de caso' using errcode='42501';end if;
 if accion='listar' then
  if not dir then raise exception 'Registro global reservado a Dirección' using errcode='42501';end if;
  return coalesce((select jsonb_agg(to_jsonb(o) order by o.revisar_el,o.registrado) from seguimiento_escuela.estado_observaciones o),'[]'::jsonb);
 end if;
 if r is null or r !~ '^[0-9]{1,9}-[0-9K]$' or k is null or k !~ '^[a-z0-9]{1,250}$' then raise exception 'Identificación de ficha inválida';end if;
 r:=seguimiento_escuela.integral_rut(r);
 if not dir and not exists(select 1 from seguimiento_escuela.integral_vinculos(mail,false) v0 where v0.rut=r and v0.ck=k) then raise exception 'Ficha no disponible para esta cuenta' using errcode='42501';end if;
 if accion='ficha' then
  return jsonb_build_object('observacion',(select to_jsonb(o) from seguimiento_escuela.estado_observaciones o where o.rut=r and o.clave_carrera=k),'historial',coalesce((select jsonb_agg(to_jsonb(e) order by e.fecha desc,e.id) from seguimiento_escuela.estado_observacion_eventos e where e.rut=r and e.clave_carrera=k),'[]'::jsonb));
 end if;
 if accion not in ('registrar','preparar','enviar','resolver','descartar','reabrir') then raise exception 'Acción inválida';end if;
 if accion<>'registrar' and not dir then raise exception 'Decisión reservada a Dirección' using errcode='42501';end if;
 idv:=(datos->>'id')::uuid;
 if idv is null then raise exception 'Identificador de gestión requerido';end if;
 perform pg_advisory_xact_lock(hashtext('estado-academico:'||r),hashtext(k));
 select * into v from seguimiento_escuela.estado_observaciones o where o.rut=r and o.clave_carrera=k for update;existe:=found;
 if exists(select 1 from seguimiento_escuela.estado_observacion_eventos e where e.id=idv and e.rut=r and e.clave_carrera=k and e.autor=mail) then return jsonb_build_object('id',idv,'existente',true);end if;
 detalle_v:=btrim(coalesce(datos->>'detalle',''));if length(detalle_v) not between 3 and 4000 then raise exception 'Registre los antecedentes y la justificación';end if;
 if accion='registrar' then
  if existe and v.estado<>'En observación' then raise exception 'La observación ya fue gestionada por Dirección; no la sobrescriba';end if;
  motivo_v:=datos->>'motivo';revisar_v:=nullif(datos->>'revisar_el','')::date;
  if motivo_v is null or motivo_v not in ('Bloqueo financiero','Sin carga académica vigente','Sin respuesta reiterada','Otro impedimento académico o administrativo') or revisar_v is null or revisar_v<hoy then raise exception 'Indique el motivo y una fecha de revisión vigente';end if;
  if not existe then
   persona:=seguimiento_escuela.integral_datos(mail,dir,r);
   select x->>'carrera',coalesce(nullif(x->>'nombre',''),r),x->>'periodo' into carrera,nombre,p from jsonb_array_elements(persona->'fuentes') x where x->>'ck'=k order by x->>'periodo' desc,x->>'corte' desc limit 1;
   if carrera is null then select x->>'carrera',coalesce(nullif(x->>'nombre',''),r),x->>'periodo' into carrera,nombre,p from jsonb_array_elements(persona->'vinculos') x where x->>'ck'=k order by x->>'periodo' desc limit 1;end if;
   if carrera is null then raise exception 'Ficha no disponible' using errcode='42501';end if;
   insert into seguimiento_escuela.estado_observaciones(rut,clave_carrera,nombre,carrera,periodo,motivo,detalle,registrado_por,revisar_el,actualizado_por,ultima_nota)
    values(r,k,nombre,carrera,p,motivo_v,detalle_v,mail,revisar_v,mail,detalle_v) returning * into v;
  else
   update seguimiento_escuela.estado_observaciones o set motivo=motivo_v,detalle=detalle_v,revisar_el=revisar_v,actualizado=clock_timestamp(),actualizado_por=mail,ultima_nota=detalle_v where o.rut=r and o.clave_carrera=k returning * into v;
  end if;
  detalle_v:='Motivo: '||motivo_v||'. '||detalle_v;
 else
  if not existe then raise exception 'Observación no disponible';end if;
  estado_v:=v.estado;revisar_v:=v.revisar_el;sugerido_v:=v.estado_sugerido;
  if accion='preparar' then
   if v.estado<>'En observación' or hoy<v.revisar_el then raise exception 'Aún no corresponde preparar la solicitud. Revise la fecha y el estado';end if;
   sugerido_v:=nullif(btrim(datos->>'estado_sugerido'),'');
   if sugerido_v is null or length(sugerido_v)>150 then raise exception 'Indique el estado académico que propone solicitar';end if;
   estado_v:='Solicitud preparada';
  elsif accion='enviar' then
   if v.estado<>'Solicitud preparada' then raise exception 'Prepare primero la solicitud';end if;
   estado_v:='Solicitud enviada';
  elsif accion in ('resolver','descartar') then
   if v.estado in ('Resuelto','Descartado') then raise exception 'La observación ya está cerrada';end if;
   estado_v:=case when accion='resolver' then 'Resuelto' else 'Descartado' end;
  elsif accion='reabrir' then
   if v.estado not in ('Resuelto','Descartado') then raise exception 'Solo puede reabrir una observación resuelta o descartada';end if;
   revisar_v:=nullif(datos->>'revisar_el','')::date;if revisar_v is null or revisar_v<hoy then raise exception 'Indique una nueva fecha de revisión';end if;
   estado_v:='En observación';sugerido_v:=null;
  end if;
  update seguimiento_escuela.estado_observaciones o set estado=estado_v,revisar_el=revisar_v,estado_sugerido=sugerido_v,ultima_nota=detalle_v,actualizado=clock_timestamp(),actualizado_por=mail where o.rut=r and o.clave_carrera=k returning * into v;
 end if;
 insert into seguimiento_escuela.estado_observacion_eventos(id,rut,clave_carrera,autor,accion,detalle,estado,revisar_el) values(idv,r,k,mail,accion,detalle_v,v.estado,v.revisar_el);
 return jsonb_build_object('id',idv,'estado',v.estado);
end;$function$;

CREATE OR REPLACE FUNCTION public.seguimiento_conexion(accion text, datos jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare u jsonb; dir boolean; correo text; p text; d date; cid uuid; arr jsonb; payload jsonb; h bytea; n int;
begin
 if auth.uid() is null then raise exception 'Autenticación requerida' using errcode='42501'; end if;
 u:=public.seguimiento_academico('inicio','{}'::jsonb);
 dir:=u->>'role'='Dirección'; correo:=u->>'email';
 if accion='derivaciones' then
  return coalesce((select jsonb_agg(jsonb_build_object('periodo',x.periodo,'rut',x.rut,'carrera',x.carrera,'responsable',x.responsable,'supervisor',x.supervisor,'creado',x.creado) order by x.creado desc)
  from seguimiento_escuela.conexion_derivaciones x where dir or u->>'role'='Supervisión' or x.responsable=correo or x.supervisor=correo),'[]'::jsonb);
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
end;$function$;

CREATE OR REPLACE FUNCTION public.preparar_acceso_seguimiento(correo text, codigo text)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select case when exists(select 1 from auth.users u where lower(u.email)=e.email)
  then 'existente' else 'nueva' end
 from seguimiento_escuela.equipo e
 where e.email=lower(trim(correo)) and e.activo and e.rol in ('Jefatura','Supervisión') and e.user_id is null and e.vence>now()
 and length(codigo)=64 and e.activacion_hash=sha256(convert_to(codigo,'UTF8'));
$function$;