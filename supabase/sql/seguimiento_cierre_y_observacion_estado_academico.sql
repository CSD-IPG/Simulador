-- Registro especial de situaciones que requieren eventual revisión de estado académico.
-- No actualiza estado académico institucional ni envía solicitudes.
create table seguimiento_escuela.estado_observaciones(
 rut text not null, clave_carrera text not null, nombre text not null, carrera text not null,
 periodo text not null check(periodo ~ '^20[0-9]{2}-(0[1-9]|10)$'),
 motivo text not null check(motivo in ('Bloqueo financiero','Sin carga académica vigente','Sin respuesta reiterada','Otro impedimento académico o administrativo')),
 detalle text not null, registrado timestamptz not null default clock_timestamp(), registrado_por text not null,
 revisar_el date not null, estado text not null default 'En observación' check(estado in ('En observación','Solicitud preparada','Solicitud enviada','Resuelto','Descartado')),
 estado_sugerido text, ultima_nota text, actualizado timestamptz not null default clock_timestamp(), actualizado_por text not null,
 primary key(rut,clave_carrera));
create table seguimiento_escuela.estado_observacion_eventos(
 id uuid primary key, rut text not null, clave_carrera text not null, fecha timestamptz not null default clock_timestamp(),
 autor text not null, accion text not null, detalle text not null, estado text not null, revisar_el date not null,
 foreign key(rut,clave_carrera) references seguimiento_escuela.estado_observaciones(rut,clave_carrera));
create index estado_observaciones_revision on seguimiento_escuela.estado_observaciones(estado,revisar_el);
create index estado_observacion_eventos_caso on seguimiento_escuela.estado_observacion_eventos(rut,clave_carrera,fecha desc);
alter table seguimiento_escuela.estado_observaciones enable row level security;
alter table seguimiento_escuela.estado_observacion_eventos enable row level security;
revoke all on seguimiento_escuela.estado_observaciones,seguimiento_escuela.estado_observacion_eventos from public,anon,authenticated;

create function public.seguimiento_estado_academico(accion text, datos jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u jsonb; dir boolean; mail text; r text:=datos->>'rut'; k text:=datos->>'ck'; p text; persona jsonb; carrera text; nombre text; v seguimiento_escuela.estado_observaciones%rowtype; existe boolean; idv uuid; motivo_v text; detalle_v text; revisar_v date; estado_v text; sugerido_v text; hoy date:=(now() at time zone 'America/Santiago')::date;
begin
 if auth.uid() is null then raise exception 'Autenticación requerida' using errcode='42501';end if;
 u:=public.seguimiento_academico('inicio','{}'::jsonb);dir:=u->>'role'='Dirección';mail:=u->>'email';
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
end;$$;
revoke all on function public.seguimiento_estado_academico(text,jsonb) from public,anon;
grant execute on function public.seguimiento_estado_academico(text,jsonb) to authenticated;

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
 if accion='asignar' and not dir then raise exception 'Acción reservada a Dirección' using errcode='42501';end if;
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
  if accion='asignar' then asignado:=nullif(lower(trim(datos->>'responsable')),'');sup:=nullif(lower(trim(datos->>'supervisor')),'');end if;
  if asignado is null and sup is null and not (dir and accion='cerrar') then raise exception 'Asigne al menos un responsable o supervisor';end if;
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

revoke all on function public.seguimiento_integral(text,jsonb) from public,anon;
grant execute on function public.seguimiento_integral(text,jsonb) to authenticated;