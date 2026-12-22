const norm=v=>String(v??'').normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLowerCase().replace(/[^a-z0-9]/g,'');
const str=v=>String(v??'').trim();
export const fields=[
 ['rut','RUT estudiante',['rutestudiante','rutalumno','rutdv','rut','run']],['dv','Dígito verificador',['dv','digitoverificador']],
 ['name','Nombre estudiante',['nombrecompletoestudiante','nombreestudiante','nombrealumno','estudiante','nombrecompleto']],
 ['school','Escuela',['escuela','nombreescuela']],['career','Carrera',['nombrecarrera','carrera']],['careerCode','Código carrera',['codigocarrera','codcarrera']],
 ['site','Sede',['sede','nombresede']],['modality','Modalidad',['modalidad','modalidadcarrera','modcarrera']],['subject','Asignatura',['nombreasignatura','asignatura','nomasignatura']],['subjectCode','Código asignatura',['codigoasignatura','codasignatura']],['section','Sección',['seccion','codigoseccion']],
 ['application','ID aplicación ENT',['idaplicacionent','aplicacionid','idaplicacion','convocatoriaid']],['year','Año académico',['anoacademico','ano','anioacademico']],['cycle','Ciclo/período',['ciclo','periodoacademico','periodo']],
 ['state','Estado rendición/evidencia',['estadoderendicion','estadorendicion','estadodeevidencia','estadoreevaluacion','rendicion','estadoent']],['unit','Unidad',['nounidadevaluada','nunidadevaluada','numerounidad','unidad','unidadaprendizaje','unidadevaluada']],
 ['criterion','Código criterio',['codigocriterio','criterioid','criterio','criterioprioritario']],['description','Descripción criterio',['descripciondelcriterio','descripcioncriterio','criterioevaluado']],['question','ID pregunta/dimensión',['idpreguntadimension','idpregunta','numeropregunta','pregunta','dimension']],
 ['max','Puntaje máximo',['puntajemaximo','maximoprevisto','maximovalido','maximo']],['score','Puntaje obtenido',['puntajeobtenido','puntosobtenidos','puntaje']],
 ['obtained','Nota obtenida (Portal ENT)',['notaobtenida','notaentobtenida','notaobtenidaent']],['entered','Nota ingresada (Portal Docente)',['notaingresada','notaentingresada','notaingresadaent']],['official','Nota final ENT (origen sin clasificar)',['notafinalent','notaent']]
];
export function guessMapping(header){const vals=header.map(norm);return Object.fromEntries(fields.map(([key,,aliases])=>[key,aliases.map(a=>vals.indexOf(a)).find(i=>i>=0)??-1]));}
export function suggestHeader(rows){let best=-1,score=-1;for(let i=0;i<Math.min(60,rows.length);i++){const m=guessMapping(rows[i]);const n=Object.values(m).filter(v=>v>=0).length+(m.rut>=0?6:0)+(m.career>=0?4:0)+(m.subject>=0||m.subjectCode>=0?4:0);if(n>score){best=i;score=n;}}return Math.max(0,best);}
const schoolOK=s=>['escueladegestionnegociosymaritima','escuelagestionnegociosymaritima','gestionnegociosymaritima','gestionnegociosmaritima','escuelagestionnegociosmaritima'].includes(norm(s));
function number(v,label,n,max){const t=str(v);if(!t||['-','—','N/A','NA'].includes(t.toUpperCase()))return null;const x=Number(t.replace(',','.'));if(!Number.isFinite(x)||x<0||x>max)throw Error('Fila '+n+': '+label+' inválido');return x;}
function state(v){const x=norm(v);if(['noobligado','nodebiarendir','nocorresponde','exento','rapnoobligado','norindeexento','exentodeent'].includes(x))return 'no_obligado';if(['norindio','norindioent','ausente','nopresentado','nopresentada','sinrendicion','norendida'].includes(x))return 'no_rindio';if(['rindio','rendida','calificada','calificado','evaluado','evaluada','presentada','presentado','completada'].includes(x))return 'rindio';return 'desconocido';}
export const appKey=r=>JSON.stringify([r.rut,r.careerCode||r.career,r.subjectCode||r.subject,r.section,r.application]);
export function itemKey(r,mode){return JSON.stringify([appKey(r),...(mode==='detalle'?[r.unit,r.criterion,r.question]:[])]);}
export function parseEntRows(matrix,{headerIndex,mapping,mode,period,schoolOnly=false}){
 if(!/^20\d{2}-(0[1-9]|10)$/.test(period)||!['general','detalle'].includes(mode))throw Error('Período o tipo de reporte inválido');
 if(!Number.isInteger(headerIndex)||!matrix[headerIndex])throw Error('Seleccione una fila de encabezados');
 const mapped=k=>Number.isInteger(mapping[k])&&mapping[k]>=0&&mapping[k]<matrix[headerIndex].length;
 for(const k of ['rut','career'])if(!mapped(k))throw Error('Debe indicar la columna '+fields.find(x=>x[0]===k)[1]);
 if(!mapped('subject')&&!mapped('subjectCode'))throw Error('Indique asignatura o código de asignatura');
 if(!mapped('school')&&!schoolOnly)throw Error('Indique Escuela o confirme que la planilla contiene exclusivamente registros de la Escuela');
 if(mode==='detalle'&&(!mapped('criterion')||!mapped('max')||!mapped('score')))throw Error('Para brechas por criterio debe indicar código de criterio, puntaje máximo y obtenido');
 if(mode==='general'&&!['obtained','entered','official','state'].some(mapped))throw Error('Indique al menos una nota o un estado de rendición');
 const rows=[],seen=new Map();let excluded=0,duplicates=0;
 matrix.slice(headerIndex+1).forEach((line,i)=>{
  const n=headerIndex+i+2;if(!line.some(v=>str(v)))return;
  const get=k=>mapped(k)?str(line[mapping[k]]):'';
  if(mapped('school')&&!schoolOK(get('school'))){if(get('school')){excluded++;return;}throw Error('Fila '+n+': falta la Escuela; no se puede asegurar el alcance');}
  if(mapped('year')&&get('year')&&get('year')!==period.slice(0,4)){excluded++;return;}
  if(mapped('cycle')&&get('cycle')){const cy=get('cycle').match(/^(?:ciclo\s*)?(\d{1,2})$/i);if(!cy)throw Error('Fila '+n+': período ambiguo; revise la asignación de columnas');if(cy[1].padStart(2,'0')!==period.slice(-2)){excluded++;return;}}
  let rut=get('rut').replace(/[.\s]/g,'').toUpperCase();if(/^\d+$/.test(rut)&&/^[0-9K]$/i.test(get('dv')))rut+='-'+get('dv').toUpperCase();
  if(!/^\d{1,9}-[0-9K]$/.test(rut)||!get('career')||!get('subject')&&!get('subjectCode'))throw Error('Fila '+n+': falta identificación, carrera o asignatura');
  const r={rut,name:get('name'),career:get('career'),careerCode:get('careerCode'),site:get('site'),modality:get('modality'),subject:get('subject')||get('subjectCode'),subjectCode:get('subjectCode'),section:get('section'),application:get('application'),state:state(get('state')),stateOriginal:get('state'),unit:mode==='detalle'?get('unit'):'',criterion:mode==='detalle'?get('criterion'):'',description:mode==='detalle'?get('description'):'',question:mode==='detalle'?get('question'):'',max:mode==='detalle'?number(get('max'),'puntaje máximo',n,1e6):null,score:mode==='detalle'?number(get('score'),'puntaje obtenido',n,1e6):null,obtained:number(get('obtained'),'nota obtenida',n,7),entered:number(get('entered'),'nota ingresada',n,7),official:number(get('official'),'nota final ENT',n,7)};
  if(mode==='detalle'&&(!r.criterion||r.max===null||r.max<=0||r.score!==null&&r.score>r.max))throw Error('Fila '+n+': criterio o puntaje máximo/obtenido inválido');
  const key=itemKey(r,mode),signature=JSON.stringify(r);if(seen.has(key)){if(seen.get(key)!==signature)throw Error('Fila '+n+': clave duplicada con valores distintos. Revise aplicación, unidad, criterio y pregunta.');duplicates++;return;}seen.set(key,signature);rows.push(r);
 });
 if(!rows.length)throw Error('No hay registros de ENT válidos para el alcance');return {rows,excluded,duplicates};
}
export function analyzeEnt(rows,mode){
 const apps=new Map(),criteria=new Map();for(const r of rows){const a=appKey(r);if(!apps.has(a))apps.set(a,{rows:[],rut:r.rut,career:r.career});apps.get(a).rows.push(r);if(mode==='detalle'){const k=JSON.stringify([a,r.unit,r.criterion]);if(!criteria.has(k))criteria.set(k,{rut:r.rut,career:r.career,subject:r.subject,unit:r.unit,criterion:r.criterion,description:r.description,max:0,score:0,complete:true,eligible:true});const c=criteria.get(k);if(r.state==='no_obligado'||r.state==='no_rindio')c.eligible=false;c.max+=r.max??0;c.score+=r.score??0;if(r.score===null||r.max===null)c.complete=false;}}
 let grades=0,passed=0,notRend=0,exempt=0,unknown=0,rend=0,conflicts=0,different=0;
 for(const a of apps.values()){const states=new Set(a.rows.map(r=>r.state).filter(s=>s!=='desconocido'));const state=states.size===1?[...states][0]:'desconocido';if(states.size>1)conflicts++;if(state==='no_obligado')exempt++;else if(state==='no_rindio')notRend++;else if(state==='rindio')rend++;else unknown++;const g=[...new Set(a.rows.map(r=>r.obtained).filter(v=>v!==null&&v>=1))],e=[...new Set(a.rows.map(r=>r.entered).filter(v=>v!==null&&v>=1))];if(g.length>1||e.length>1)conflicts++;if(g.length===1&&state!=='no_obligado'&&state!=='no_rindio'&&states.size<=1){grades++;if(g[0]>=4)passed++;}if(g.length===1&&e.length===1&&g[0]!==e[0])different++;}
 const detail=[...criteria.values()].map(c=>({...c,achievement:c.eligible&&c.complete&&c.max>0?c.score/c.max:null})),breaches=detail.filter(c=>c.achievement!==null&&c.achievement<0.6);
 return {rows:rows.length,students:new Set(rows.map(r=>r.rut)).size,applications:apps.size,rend,notRend,exempt,unknown,grades,passed,conflicts,different,criteria:detail.length,measurable:detail.filter(c=>c.achievement!==null).length,breaches:breaches.length,breachStudents:new Set(breaches.map(c=>c.rut)).size,detail,breachRows:breaches};
}
export async function readEntWorkbook(bytes,JSZip=globalThis.JSZip){
 if(!JSZip)throw Error('Lector Excel no disponible');const zip=await JSZip.loadAsync(bytes),nodes=(n,t)=>Array.from(n.getElementsByTagNameNS('*',t));
 const xml=async path=>{const f=zip.file(path);if(!f)throw Error('Libro Excel incompleto');const v=await f.async('string');if(v.length>65000000)throw Error('Hoja demasiado extensa');const d=new DOMParser().parseFromString(v,'application/xml');if(d.getElementsByTagName('parsererror').length)throw Error('XML inválido');return d;};
 const book=await xml('xl/workbook.xml'),rels=await xml('xl/_rels/workbook.xml.rels'),sheets=nodes(book,'sheet').map(s=>({name:s.getAttribute('name'),id:s.getAttributeNS('http://schemas.openxmlformats.org/officeDocument/2006/relationships','id')||s.getAttribute('r:id')}));
 const strings=zip.file('xl/sharedStrings.xml')?nodes(await xml('xl/sharedStrings.xml'),'si').map(x=>nodes(x,'t').map(t=>t.textContent).join('')):[];
 async function readSheet(id){const rel=nodes(rels,'Relationship').find(n=>n.getAttribute('Id')===id&&n.getAttribute('TargetMode')!=='External');if(!rel)throw Error('Hoja no disponible');const path=new URL(rel.getAttribute('Target'),'https://libro.local/xl/workbook.xml').pathname.slice(1);if(!path.startsWith('xl/worksheets/'))throw Error('Ruta de hoja inválida');
 const matrix=[];for(const r of nodes(await xml(path),'row')){const rowNo=Number(r.getAttribute('r'))||matrix.length+1;if(rowNo>50001)throw Error('Máximo 50.000 filas por hoja');const a=[];for(const c of nodes(r,'c')){const col=c.getAttribute('r')?.match(/^[A-Z]+/)?.[0];if(!col)continue;const j=[...col].reduce((x,ch)=>x*26+ch.charCodeAt(0)-64,0)-1;if(j>255)continue;const t=c.getAttribute('t'),v=nodes(c,'v')[0]?.textContent??'';a[j]=t==='s'?strings[Number(v)]??'':t==='inlineStr'?nodes(c,'t').map(x=>x.textContent).join(''):v;}matrix[rowNo-1]=a;}return Array.from({length:matrix.length},(_,i)=>matrix[i]||[]);}
 return {sheets,readSheet};
}
