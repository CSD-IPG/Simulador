-- Coincidencia nominal conservadora; no constituye verificación de identidad.
CREATE OR REPLACE FUNCTION seguimiento_escuela.csd_correos_probables(nombres jsonb, ingresos jsonb, identificados jsonb)
RETURNS TABLE(rut text,ultimo_acceso timestamptz)
LANGUAGE sql STABLE SET search_path TO ''
AS $$
 WITH tokens AS (
   SELECT DISTINCT x->>'rut' AS rut,
     regexp_split_to_array(trim(regexp_replace(translate(lower(x->>'nombre'),'áéíóúüñ','aeiouun'),'[^a-z ]','','g')),'\s+') AS t
   FROM jsonb_array_elements(nombres) x
   WHERE x->>'rut' IS NOT NULL AND x->>'nombre' IS NOT NULL
 ), candidatos AS (
   SELECT DISTINCT t.rut,c.local||'@alumnos.ipg.cl' correo
   FROM tokens t CROSS JOIN LATERAL (VALUES
     (t.t[1]||'.'||t.t[CASE WHEN cardinality(t.t)=2 THEN 2 ELSE cardinality(t.t)-1 END]),
     (CASE WHEN cardinality(t.t)>=3 THEN t.t[1]||'.'||t.t[cardinality(t.t)-1]||left(t.t[cardinality(t.t)],1) END)
   ) c(local)
   WHERE cardinality(t.t)>=2 AND c.local ~ '^[a-z]+\.[a-z]+$'
 ), registros AS (
   SELECT lower(trim(x->>'correo')) correo,max((x->>'fecha')::timestamptz) fecha
   FROM jsonb_array_elements(ingresos) x
   WHERE lower(trim(x->>'correo')) ~ '^[a-z]+\.[a-z]+@alumnos\.ipg\.cl$'
   GROUP BY 1
 ), unicos AS (
   SELECT min(c.rut) rut,c.correo,max(r.fecha) fecha
   FROM candidatos c JOIN registros r USING(correo)
   WHERE NOT EXISTS(SELECT 1 FROM jsonb_array_elements(identificados) i WHERE lower(trim(i->>'correo'))=c.correo)
   GROUP BY c.correo HAVING count(DISTINCT c.rut)=1
 )
 SELECT u.rut,max(u.fecha) FROM unicos u GROUP BY u.rut HAVING count(DISTINCT u.correo)=1;
$$;
REVOKE ALL ON FUNCTION seguimiento_escuela.csd_correos_probables(jsonb,jsonb,jsonb) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION seguimiento_escuela.csd_accesos_cartera(persona jsonb)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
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
 nombres_globales AS MATERIALIZED (
   SELECT seguimiento_escuela.csd_rut_acceso(f.rut) rut,f.nombre FROM seguimiento_escuela.fichas f
   UNION SELECT c.rut,c.nombre FROM seguimiento_escuela.integral_casos c
   UNION SELECT seguimiento_escuela.csd_rut_acceso(x->>'rut'),x->>'name' FROM seguimiento_escuela.cierres c CROSS JOIN LATERAL jsonb_array_elements(c.filas) x
   UNION SELECT seguimiento_escuela.csd_rut_acceso(x->>'rut'),x->>'name' FROM seguimiento_escuela.conexion_cortes c CROSS JOIN LATERAL jsonb_array_elements(c.filas) x
   UNION SELECT seguimiento_escuela.csd_rut_acceso(x->>'rut'),x->>'name' FROM seguimiento_escuela.ent_cortes c CROSS JOIN LATERAL jsonb_array_elements(c.filas) x
 ),
 ingresos_correo AS MATERIALIZED (
   SELECT lower(trim(a.email)) correo,max(a.fecha) fecha FROM public.accesos_csd a WHERE a.tipo_usuario='estudiante' AND lower(trim(a.email)) LIKE '%@alumnos.ipg.cl' GROUP BY 1
   UNION ALL SELECT lower(trim(i.email)),max(i.fecha) FROM public.identificaciones_csd i WHERE i.perfil='estudiante' AND lower(trim(i.email)) LIKE '%@alumnos.ipg.cl' GROUP BY 1
   UNION ALL SELECT lower(trim(p.email)),max(p.fecha) FROM public.perfiles_participacion_csd p WHERE p.perfil='estudiante' AND lower(trim(p.email)) LIKE '%@alumnos.ipg.cl' GROUP BY 1
 ),
 identificados_correo AS MATERIALIZED (
   SELECT lower(trim(a.email)) correo,seguimiento_escuela.csd_rut_acceso(a.rut_declarado) rut FROM public.accesos_csd a WHERE nullif(trim(a.rut_declarado),'') IS NOT NULL AND lower(trim(a.email)) LIKE '%@alumnos.ipg.cl'
   UNION SELECT lower(trim(i.email)),seguimiento_escuela.csd_rut_acceso(i.rut) FROM public.identificaciones_csd i WHERE nullif(trim(i.rut),'') IS NOT NULL AND lower(trim(i.email)) LIKE '%@alumnos.ipg.cl'
 ),
 vinculados AS (
   SELECT correo,min(rut) rut FROM identificados_correo GROUP BY correo HAVING count(DISTINCT rut)=1 AND bool_and(rut IS NOT NULL)
 ),
 por_correo_registrado AS (
   SELECT v.rut,max(i.fecha) fecha FROM vinculados v JOIN ingresos_correo i USING(correo) GROUP BY v.rut
 ),
 probables AS (
   SELECT p.rut,p.ultimo_acceso FROM seguimiento_escuela.csd_correos_probables(
     coalesce((SELECT jsonb_agg(jsonb_build_object('rut',n.rut,'nombre',n.nombre)) FROM nombres_globales n WHERE n.rut IS NOT NULL AND n.nombre IS NOT NULL),'[]'::jsonb),
     coalesce((SELECT jsonb_agg(jsonb_build_object('correo',i.correo,'fecha',i.fecha)) FROM ingresos_correo i),'[]'::jsonb),
     coalesce((SELECT jsonb_agg(jsonb_build_object('correo',d.correo)) FROM identificados_correo d),'[]'::jsonb)
   ) p JOIN autorizados a USING(rut)
 ),
 registros_totales AS (SELECT rut,fecha FROM registros UNION ALL SELECT rut,fecha FROM por_correo_registrado),
 encontrados AS (
   SELECT a.rut,max(r.fecha) ultimo_acceso
   FROM autorizados a JOIN registros_totales r ON r.rut=a.rut
   WHERE r.fecha IS NOT NULL GROUP BY a.rut
 ), resultado AS (
   SELECT e.rut,e.ultimo_acceso,'rut'::text metodo FROM encontrados e
   UNION ALL SELECT p.rut,p.ultimo_acceso,'correo_probable' FROM probables p WHERE NOT EXISTS(SELECT 1 FROM encontrados e WHERE e.rut=p.rut)
 )
 SELECT coalesce(jsonb_agg(jsonb_build_object('rut',rut,'ultimo_acceso',ultimo_acceso,'metodo',metodo) ORDER BY rut),'[]'::jsonb) FROM resultado;
$function$;
REVOKE ALL ON FUNCTION seguimiento_escuela.csd_accesos_cartera(jsonb) FROM PUBLIC, anon, authenticated;
