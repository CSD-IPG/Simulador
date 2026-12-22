begin;
select set_config('request.jwt.claim.sub',(select user_id::text from seguimiento_escuela.direccion limit 1),true) is not null;
set local role authenticated;
do $test$
declare a uuid;b uuid;k jsonb;res jsonb;row1 jsonb:='{"rut":"11111111-1","name":"Persona sintética","career":"TÉCNICO DE NIVEL SUPERIOR EN GESTIÓN LOGÍSTICA","sede":"Virtual","course":"TEST_CV_S1_2026_5","never":false,"days":7,"risk":true,"reportedRisk":false}'; g jsonb;
begin
 a:=(public.seguimiento_conexion('importar',jsonb_build_object('periodo','2026-05','corte','2026-12-20','rows',jsonb_build_array(row1)))->>'id')::uuid;
 res:=public.seguimiento_conexion_gestion('previsualizar',jsonb_build_object('id',a));if res->>'asignables'<>'1' then raise exception 'previsualización %',res;end if;
 perform public.seguimiento_conexion('derivar',jsonb_build_object('id',a));
 if jsonb_array_length(public.seguimiento_conexion_gestion('cola'))<>1 then raise exception 'cola incorrecta';end if;
 k:=jsonb_build_object('periodo','2026-05','rut','11111111-1','carrera',row1->>'career');
 g:=k||jsonb_build_object('id',gen_random_uuid(),'canal','Llamada','resultado','Cerrado por no respuesta','nota','Prueba sintética');
 begin perform public.seguimiento_conexion_gestion('registrar',g);raise exception 'Cierre indebido';exception when raise_exception then if sqlerrm not like 'Se requieren tres%' then raise;end if;end;
 for i in 1..3 loop
 g:=k||jsonb_build_object('id',gen_random_uuid(),'canal','Llamada','resultado','Intento sin respuesta','nota','Prueba sintética');
 perform public.seguimiento_conexion_gestion('registrar',g);
 if not (public.seguimiento_conexion_gestion('registrar',g)->>'existente')::boolean then raise exception 'duplicado';end if;
 end loop;
 perform public.seguimiento_conexion_gestion('registrar',k||jsonb_build_object('id',gen_random_uuid(),'canal','Llamada','resultado','Cerrado por no respuesta','nota','Prueba cierre'));
 if jsonb_array_length(public.seguimiento_conexion_gestion('historial',k))<>4 then raise exception 'historial incorrecto';end if;
 perform public.seguimiento_conexion_gestion('registrar',k||jsonb_build_object('id',gen_random_uuid(),'canal','Llamada','resultado','Reabierto','nota','Prueba reapertura'));
 begin perform public.seguimiento_conexion_gestion('registrar',k||jsonb_build_object('id',gen_random_uuid(),'canal','Llamada','resultado','Cerrado por reconexión','nota','Prueba reconexión'));raise exception 'reconexión indebida';exception when raise_exception then if sqlerrm not like 'El último corte%' then raise;end if;end;
 b:=(public.seguimiento_conexion('importar',jsonb_build_object('periodo','2026-05','corte','2026-12-21','rows',jsonb_build_array(row1||'{"days":1,"risk":false,"reportedRisk":false}'::jsonb)))->>'id')::uuid;
 perform public.seguimiento_conexion_gestion('registrar',k||jsonb_build_object('id',gen_random_uuid(),'canal','Otro','resultado','Cerrado por reconexión','nota','Prueba reconexión'));
 if public.seguimiento_conexion_gestion('cola')->0->>'riesgo'<>'Sin riesgo actual' then raise exception 'riesgo actual incorrecto';end if;
 if public.seguimiento_conexion_gestion('cola')->0->>'estado'<>'Cerrado por reconexión' then raise exception 'estado incorrecto';end if;
end $test$;
reset role;
select set_config('request.jwt.claim.sub',(select user_id::text from seguimiento_escuela.equipo where activo and user_id is not null and email not in (seguimiento_escuela.responsable_carrera('TÉCNICO DE NIVEL SUPERIOR EN GESTIÓN LOGÍSTICA'),seguimiento_escuela.supervisor_carrera('TÉCNICO DE NIVEL SUPERIOR EN GESTIÓN LOGÍSTICA')) limit 1),true) is not null;
set local role authenticated;
do $test$ begin
 if jsonb_array_length(public.seguimiento_conexion_gestion('cola'))<>0 then raise exception 'Acceso cruzado';end if;
 begin perform public.seguimiento_conexion_gestion('historial','{"periodo":"2026-05","rut":"11111111-1","carrera":"TÉCNICO DE NIVEL SUPERIOR EN GESTIÓN LOGÍSTICA"}');raise exception 'acceso cruzado a historial';exception when insufficient_privilege then null;end;
end $test$;
reset role;
select count(*)=6 as seis_gestiones_sinteticas,not has_function_privilege('anon','public.seguimiento_conexion_gestion(text,jsonb)','execute') as anon_denied from seguimiento_escuela.conexion_gestiones;
rollback;