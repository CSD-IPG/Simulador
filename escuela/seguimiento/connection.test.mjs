import assert from 'node:assert/strict';
import {parseConnectionRows,connectionSummary} from './connection.mjs';
const header=['rut dv','nombre completo','Sede','Escuela','Carrera','Modalidad','rol','Estado Académico','nombre corto del curso','ESTADO DE CONEXIÓN','DIAS SIN CONEXIÓN','ESTADO DE RIESGO'];
const row=(rut,course,connection,days,risk,state='VIGENTE')=>[rut,'Caso sintético','Virtual','ESCUELA DE GESTIÓN NEGOCIOS Y MARÍTIMA','TNS Gestión Logística','Virtual','student',state,course,connection,days,risk];
const a=row('11111111-1','A_2026_5','CON CONEXIÓN',7,'OK'),b=row('11111111-1','B_2026_5','SIN CONEXIÓN','NUNCA','EN RIESGO'),c=row('22222222-2','C_2026_5','CON CONEXIÓN',1,'OK'),d=row('33333333-3','D_2026_5','SIN CONEXIÓN','NUNCA','EN RIESGO','ELIMINADO');
const r=parseConnectionRows([header,a,b,c,d,a],'2026-05');
assert.equal(r.excluded,1);assert.equal(r.duplicates,1);assert.deepEqual(connectionSummary(r.rows),{enrollments:3,riskEnrollments:2,reportedRiskEnrollments:1,disagreements:1,neverEnrollments:1,students:2,riskStudents:1,neverStudents:1});
assert.throws(()=>parseConnectionRows([header,a,row('11111111-1','A_2026_5','CON CONEXIÓN',3,'OK')],'2026-05'),/duplicada/);
assert.throws(()=>parseConnectionRows([header,a],'2026-04'),/período/);
assert.throws(()=>parseConnectionRows([header,row('11111111-1','A_2026_5','CON CONEXIÓN',-1,'OK')],'2026-05'),/incoherentes/);
// Umbral inclusivo confirmado: los días 6, 7 y 8 deben distinguirse aunque Excel indique otra clasificación.
const boundary=parseConnectionRows([header,
 row('44444444-4','A_2026_5','CON CONEXIÓN',6,'EN RIESGO'),
 row('55555555-5','A_2026_5','CON CONEXIÓN',7,'OK'),
 row('66666666-6','A_2026_5','CON CONEXIÓN',8,'OK'),
 row('77777777-7','A_2026_5','SIN CONEXIÓN','NUNCA','EN RIESGO')
],'2026-05');
assert.deepEqual(boundary.rows.map(x=>x.risk),[false,true,true,true]);
assert.deepEqual(boundary.rows.map(x=>x.reportedRisk),[true,false,false,true]);
assert.equal(connectionSummary(boundary.rows).riskStudents,3);
console.log('Pruebas de conexión correctas, incluido umbral de 6/7/8 días y nunca conectado');
