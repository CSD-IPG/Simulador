-- Ejecutar después de instalar seguimiento_conexion.sql, con rol de administración SQL.
-- Solo datos sintéticos, todas las escrituras se revierten. Requiere Dirección y equipo vinculados.
begin;

select set_config('request.jwt.claim.sub',(select user_id::text from seguimiento_escuela.direccion limit 1),true) is not null as configured;
set local role authenticated;
do $test$
declare x jsonb; y jsonb; c uuid; result jsonb; payload jsonb:='{"periodo":"2026-05","corte":"2026-12-21","rows":[{"rut":"11111111-1","name":"Estudiante sintético","career":"TÉCNICO DE NIVEL SUPERIOR EN GESTIÓN LOGÍSTICA","sede":"Virtual","course":"TEST_CV_S1_2026_5","never":false,"days":7,"risk":true,"reportedRisk":false}]}';
begin
 x:=public.seguimiento_conexion('importar',payload);y:=public.seguimiento_conexion('importar',payload);
 if x<>y then raise exception 'Importación doble no idempotente';end if;
 c:=(x->>'id')::uuid;
 result:=public.seguimiento_conexion('leer',jsonb_build_object('id',c));
 if jsonb_array_length(result->'rows')<>1 then raise exception 'Lectura incorrecta';end if;
 if jsonb_array_length(public.seguimiento_conexion('historial'))<>1 then raise exception 'Historial incorrecto';end if;
 result:=public.seguimiento_conexion('derivar',jsonb_build_object('id',c));
 if result->>'created'<>'1' then raise exception 'Derivación no creada';end if;
 result:=public.seguimiento_conexion('derivar',jsonb_build_object('id',c));
 if result->>'created'<>'0' then raise exception 'Derivación duplicada';end if;
end $test$;
reset role;
select set_config('request.jwt.claim.sub',(select user_id::text from seguimiento_escuela.equipo where activo and user_id is not null and rol='Consejería' limit 1),true) is not null as configured;
set local role authenticated;
do $test$ begin
 begin perform public.seguimiento_conexion('historial');raise exception 'Permiso indebido';exception when insufficient_privilege then null;end;
 perform public.seguimiento_conexion('derivaciones');
end $test$;
reset role;
select not has_function_privilege('anon','public.seguimiento_conexion(text,jsonb)','execute') as anon_denied, count(*)=1 as one_snapshot from seguimiento_escuela.conexion_cortes;
rollback;

begin;
select set_config('request.jwt.claim.sub',(select user_id::text from seguimiento_escuela.direccion limit 1),true) is not null;
set local role authenticated;
do $test$
declare a uuid; b uuid; r jsonb; payload jsonb:='{"periodo":"2026-05","corte":"2026-12-20","rows":[{"rut":"11111111-1","name":"Caso sintético","career":"TÉCNICO DE NIVEL SUPERIOR EN GESTIÓN LOGÍSTICA","sede":"Virtual","course":"TEST_CV_S1_2026_5","never":false,"days":8,"risk":true,"reportedRisk":true}]}';
begin
 a:=(public.seguimiento_conexion('importar',payload)->>'id')::uuid;
 b:=(public.seguimiento_conexion('importar',jsonb_set(payload,'{corte}','"2026-12-21"'))->>'id')::uuid;
 if a=b or jsonb_array_length(public.seguimiento_conexion('historial'))<>2 then raise exception 'Historial no conserva dos cortes'; end if;
 begin perform public.seguimiento_conexion('derivar',jsonb_build_object('id',a));raise exception 'Corte antiguo permitido'; exception when raise_exception then if sqlerrm<>'Seleccione el último corte del período' then raise;end if;end;
 r:=public.seguimiento_conexion('derivar',jsonb_build_object('id',b));if r->>'created'<>'1' then raise exception 'Derivación fallida';end if;
end $test$;
reset role;
select set_config('request.jwt.claim.sub',(select user_id::text from seguimiento_escuela.equipo where activo and user_id is not null and email=seguimiento_escuela.responsable_carrera('TÉCNICO DE NIVEL SUPERIOR EN GESTIÓN LOGÍSTICA')),true) is not null;
set local role authenticated;
do $test$ begin if jsonb_array_length(public.seguimiento_conexion('derivaciones'))<>1 then raise exception 'Consejero no ve su caso';end if;end $test$;
reset role;
select set_config('request.jwt.claim.sub',(select user_id::text from seguimiento_escuela.equipo where activo and user_id is not null and email not in (seguimiento_escuela.responsable_carrera('TÉCNICO DE NIVEL SUPERIOR EN GESTIÓN LOGÍSTICA'),seguimiento_escuela.supervisor_carrera('TÉCNICO DE NIVEL SUPERIOR EN GESTIÓN LOGÍSTICA')) limit 1),true) is not null;
set local role authenticated;
do $test$ begin if jsonb_array_length(public.seguimiento_conexion('derivaciones'))<>0 then raise exception 'Acceso cruzado';end if;end $test$;
reset role;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000000',true) is not null;
set local role authenticated;
do $test$ begin begin perform public.seguimiento_conexion('derivaciones');raise exception 'Cuenta no autorizada';exception when insufficient_privilege then null;end;end $test$;
reset role;
select count(*)=2 as historial_dos_cortes from seguimiento_escuela.conexion_cortes;
rollback;