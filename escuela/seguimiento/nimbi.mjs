import {readEntWorkbook} from './ent.mjs';
export const nimbiTopics=['Seguimiento conexión','Respuesta Seguimiento Conexión','Seguimiento académico','Calificaciones','Evaluaciones','Acceso plataformas','Inscripción de asignaturas','Opciones de pago o repactación','Solicitud de Retiro','Solicitud de Suspensión','Solicitud de Reincorporación','Solicitud de rendición Recuperativa y/o Remedial','Consejeros/as de Acompañamiento','Inicio de clases','Docentes','Seguimiento de asistencia','Matrículas','Solicitud de Cambio de Carrera'];
const topics=new Set(nimbiTopics),states=new Set(['Cerrado','Contactado','Seguimiento']),types=new Set(['Orientación','Seguimiento','Derivación','Solicitud']),channels=new Set(['Email','WhatsApp','Presencial','Call','Moodle']);
const str=v=>String(v??'').trim();
export const nimbiNorm=v=>str(v).normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLowerCase().replace(/[^a-z0-9]/g,'');
export const nimbiRut=v=>{const x=str(v).toUpperCase().replace(/[.\s]/g,'');return /^\d{1,9}-[0-9K]$/.test(x)?(x.split('-')[0].replace(/^0+/,'')||'0')+'-'+x.split('-')[1]:'';};
const headers={id_gestion:'ID Gestión',rut:'Rut',ck:'Curso',estado:'Estado',tipo:'Tipo',tema:'Tema',canal:'Canal',gestor:'Nombre del Gestor',nota:'Comentario',fecha:'Fecha de gestión',ingreso:'Fecha de ingreso de gestión',ultima:'Fecha última gestión'};
const optionalActive='Gestión Activa (bool)';
export function nimbiDate(v) {
 const x=str(v);if(!x)return '';
 if(/^\d{4,5}(?:\.\d+)?$/.test(x)){const n=Number(x);if(n<36526||n>73050)return '';return new Date(Date.UTC(1899,11,30)+Math.floor(n)*86400000).toISOString().slice(0,10);}
 let s=x.slice(0,10);if(/^\d{2}\/\d{2}\/\d{4}$/.test(s))s=s.slice(6)+'-'+s.slice(3,5)+'-'+s.slice(0,2);
 if(!/^20\d\d-\d\d-\d\d$/.test(s))return '';
 const d=new Date(s+'T00:00:00Z');return Number.isFinite(d.getTime())&&d.toISOString().slice(0,10)===s?s:'';
}
export function parseNimbi(matrix,scope,today){
 if(!Array.isArray(matrix)||matrix.length<2||matrix.length>50001)throw Error('El reporte debe contener entre 1 y 50.000 gestiones.');
 const head=matrix[0].map(nimbiNorm),index={};for(const [k,v] of Object.entries(headers)){const h=nimbiNorm(v),i=head.indexOf(h);if(i<0||head.lastIndexOf(h)!==i)throw Error('Falta o se repite la columna '+v);index[k]=i;}
 const activeIx=head.indexOf(nimbiNorm(optionalActive));if(activeIx<0)throw Error('Falta la columna '+optionalActive);
 const keys=new Set(scope.map(x=>x.rut+'|'+x.ck)),persons=new Set(scope.map(x=>x.rut)),seen=new Map(),matched=new Set(),allMatched=new Set();
 const summary={total:0,matched:0,otherTopic:0,outside:0,careerMismatch:0,inactive:0,invalid:0,duplicates:0,conflicts:0,eligible:0,students:0,matchedStudents:0,states:{Cerrado:0,Contactado:0,Seguimiento:0}};
 for(const row of matrix.slice(1)){
  if(!row.some(x=>str(x)))continue;summary.total++;
  const a=Object.fromEntries(Object.entries(index).map(([k,i])=>[k,str(row[i])]));a.rut=nimbiRut(a.rut);a.ck=nimbiNorm(a.ck);
  if(!a.rut||!a.ck){summary.invalid++;continue;}
  if(!keys.has(a.rut+'|'+a.ck)){summary[persons.has(a.rut)?'careerMismatch':'outside']++;continue;}
  summary.matched++;allMatched.add(a.rut);
  if(!topics.has(a.tema)){summary.otherTopic++;continue;}
  if(!['true','1','verdadero'].includes(str(row[activeIx]).toLowerCase())){summary.inactive++;continue;}
  for(const k of ['fecha','ingreso','ultima'])a[k]=nimbiDate(a[k]);
  if(!/^\d{1,18}$/.test(a.id_gestion)||!states.has(a.estado)||!types.has(a.tipo)||!channels.has(a.canal)||!a.gestor||a.gestor.length>250||!a.nota||a.nota.length>5000||!a.fecha||!a.ingreso||!a.ultima||a.ultima<a.fecha||a.ingreso<a.fecha||[a.fecha,a.ingreso,a.ultima].some(d=>d>today)){summary.invalid++;continue;}
  const old=seen.get(a.id_gestion);
  if(old){if(JSON.stringify(old)===JSON.stringify(a))summary.duplicates++;else{summary.conflicts++;seen.set(a.id_gestion,null);}continue;}
  if(seen.has(a.id_gestion)){summary.conflicts++;continue;}
  seen.set(a.id_gestion,a);
 }
 const rows=[...seen.values()].filter(Boolean);
 for(const x of rows){matched.add(x.rut);summary.states[x.estado]++;}
 summary.eligible=rows.length;summary.students=matched.size;summary.matchedStudents=allMatched.size;
 return {rows,summary};
}
export async function readNimbi(bytes,scope,today,JSZip=globalThis.JSZip){
 const wb=await readEntWorkbook(bytes,JSZip);if(wb.sheets.length!==1)throw Error('Seleccione el reporte original NIMBI de una sola hoja.');
 const matrix=await wb.readSheet(wb.sheets[0].id);return parseNimbi(matrix,scope,today);
}
export const chunks=(rows,size=400)=>Array.from({length:Math.ceil(rows.length/size)},(_,i)=>rows.slice(i*size,(i+1)*size));
