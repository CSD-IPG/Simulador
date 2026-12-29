-- Se conserva equipo.activo para reglas automáticas e historial; la autorización de sesión queda limitada a Dirección y Jefatura.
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
  if exists(select 1 from seguimiento_escuela.equipo where email=correo and user_id=auth.uid() and activo and equipo.rol='Jefatura') then return 'true'; end if;
  update seguimiento_escuela.equipo set user_id=auth.uid(), activacion_hash=null, vence=null
   where email=correo and activo and equipo.rol='Jefatura' and user_id is null and vence>now() and length(datos->>'codigo')=64
    and activacion_hash=sha256(convert_to(datos->>'codigo','UTF8'));
  if not found then raise exception 'El enlace de activación no es válido o ya venció' using errcode='42501'; end if;
  return 'true';
 end if;
 select e.rol into rol from seguimiento_escuela.equipo e where e.email=correo and e.user_id=auth.uid() and activo;
 if not direccion and rol is distinct from 'Jefatura' then raise exception 'El seguimiento académico está reservado a Dirección y Jefaturas de Carrera' using errcode='42501'; end if;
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
   where email=destino and activo and equipo.rol='Jefatura' and user_id is null;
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

CREATE OR REPLACE FUNCTION public.preparar_acceso_seguimiento(correo text, codigo text)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select case when exists(select 1 from auth.users u where lower(u.email)=e.email)
  then 'existente' else 'nueva' end
 from seguimiento_escuela.equipo e
 where e.email=lower(trim(correo)) and e.activo and e.rol='Jefatura' and e.user_id is null and e.vence>now()
 and length(codigo)=64 and e.activacion_hash=sha256(convert_to(codigo,'UTF8'));
$function$;
