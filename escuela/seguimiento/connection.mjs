// Seguimiento de conexión: no mezcla inscripciones con personas.
const norm=v=>String(v??'').normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLowerCase().replace(/[^a-z0-9]/g,'');
const str=v=>String(v??'').trim();
const fields=['rut dv','nombre completo','Sede','Escuela','Carrera','Modalidad','rol','Estado Académico','nombre corto del curso','ESTADO DE CONEXIÓN','DIAS SIN CONEXIÓN','ESTADO DE RIESGO'];
export function parseConnectionRows(matrix,period){
 if(!/^20\d{2}-(0[1-9]|10)$/.test(period))throw Error('Período inválido');
 const header=matrix[0].map(norm), idx=fields.map(f=>header.indexOf(norm(f)));
 if(idx.some(i=>i<0))throw Error('Faltan columnas: '+fields.filter((f,i)=>idx[i]<0).join(', '));
 const rows=[],seen=new Map();let excluded=0,duplicates=0;
 for(let i=1;i<matrix.length;i++){
  const r=matrix[i];if(!r.some(v=>str(v)))continue;
  const [rutRaw,name,sede,school,career,modality,role,state,course,connection,days,risk]=idx.map(j=>str(r[j]));
  if(norm(school)!=='escueladegestionnegociosymaritima'||norm(modality)!=='virtual'||norm(role)!=='student'||norm(state)!=='vigente'){excluded++;continue;}
  const rut=rutRaw.replace(/[.\s]/g,'').toUpperCase(), m=course.match(/_(20\d{2})_(\d{1,2})$/);
  if(!m||m[1]+'-'+m[2].padStart(2,'0')!==period)throw Error('Fila '+(i+1)+': curso de otro período o sin período');
  const never=norm(connection)==='sinconexion',d=days==='NUNCA'?null:Number(days);
  if(!/^\d{1,9}-[0-9K]$/.test(rut)||!name||!sede||!career||!['conconexion','sinconexion'].includes(norm(connection))||!['enriesgo','ok'].includes(norm(risk))|| (never?norm(days)!=='nunca':!days||!Number.isInteger(d)||d<0))throw Error('Fila '+(i+1)+': datos o clasificación incoherentes');
  const row={rut,name,sede,career,course,never,days:never?null:d,risk:never||d>=7,reportedRisk:norm(risk)==='enriesgo'};
  const k=JSON.stringify([rut,career,course]);if(seen.has(k)){if(seen.get(k)!==JSON.stringify(row))throw Error('Fila '+(i+1)+': inscripción duplicada discrepante');duplicates++;continue;}
  seen.set(k,JSON.stringify(row));rows.push(row);
 }
 if(!rows.length)throw Error('No hay inscripciones vigentes de la Escuela');
 return {rows,excluded,duplicates};
}
export function connectionSummary(rows){
 const students=new Map();
 for(const r of rows){const s=students.get(r.rut)||{risk:false,never:false};s.risk ||= r.risk;s.never ||= r.never;students.set(r.rut,s);}
 return {enrollments:rows.length,riskEnrollments:rows.filter(r=>r.risk).length,reportedRiskEnrollments:rows.filter(r=>r.reportedRisk).length,disagreements:rows.filter(r=>r.risk!==r.reportedRisk).length,neverEnrollments:rows.filter(r=>r.never).length,students:students.size,riskStudents:[...students.values()].filter(s=>s.risk).length,neverStudents:[...students.values()].filter(s=>s.never).length};
}
export async function parseConnectionWorkbook(bytes,period,JSZip=globalThis.JSZip){
 if(!JSZip)throw Error('Lector Excel no disponible');
 const zip=await JSZip.loadAsync(bytes);
 const nodes=(n,t)=>Array.from(n.getElementsByTagNameNS('*',t));
 const xml=async path=>{const f=zip.file(path);if(!f)throw Error('Libro Excel incompleto');const v=await f.async('string');if(v.length>65000000)throw Error('Hoja demasiado extensa');const d=new DOMParser().parseFromString(v,'application/xml');if(d.getElementsByTagName('parsererror').length)throw Error('XML inválido');return d;};
 const book=await xml('xl/workbook.xml'),rels=await xml('xl/_rels/workbook.xml.rels');
 const s=nodes(book,'sheet').find(n=>norm(n.getAttribute('name'))==='estudiantes');if(!s)throw Error('No existe hoja ESTUDIANTES');
 const id=s.getAttributeNS('http://schemas.openxmlformats.org/officeDocument/2006/relationships','id')||s.getAttribute('r:id');
 const rel=nodes(rels,'Relationship').find(n=>n.getAttribute('Id')===id&&n.getAttribute('TargetMode')!=='External');
 if(!rel)throw Error('Hoja no disponible');
 const path=new URL(rel.getAttribute('Target'),'https://libro.local/xl/workbook.xml').pathname.slice(1);if(!path.startsWith('xl/worksheets/'))throw Error('Ruta de hoja inválida');
 const strings=zip.file('xl/sharedStrings.xml')?nodes(await xml('xl/sharedStrings.xml'),'si').map(x=>nodes(x,'t').map(t=>t.textContent).join('')):[];
 const matrix=nodes(await xml(path),'row').map(r=>{const a=[];for(const c of nodes(r,'c')){const col=c.getAttribute('r')?.match(/^[A-Z]+/)?.[0];if(!col)continue;const j=[...col].reduce((x,ch)=>x*26+ch.charCodeAt(0)-64,0)-1;if(j>26)continue;const t=c.getAttribute('t'),v=nodes(c,'v')[0]?.textContent??'';a[j]=t==='s'?strings[Number(v)]??'':t==='inlineStr'?nodes(c,'t').map(x=>x.textContent).join(''):v;}return a;});
 return parseConnectionRows(matrix,period);
}
