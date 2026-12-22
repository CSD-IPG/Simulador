import {fields,guessMapping,suggestHeader,parseEntRows,analyzeEnt,readEntWorkbook} from './ent.mjs';
const esc=v=>String(v??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const fmt=v=>Number(v).toLocaleString('es-CL');
const pct=v=>v==null?'—':(v*100).toLocaleString('es-CL',{maximumFractionDigits:1})+' %';
const pName=p=>'Ciclo '+Number(p.slice(5))+' · '+p.slice(0,4);
const today=()=>new Intl.DateTimeFormat('en-CA',{timeZone:'America/Santiago',year:'numeric',month:'2-digit',day:'2-digit'}).format(new Date());
const opt=(v,l,sel)=>'<option value="'+esc(v)+'" '+(String(v)===String(sel)?'selected':'')+'>'+esc(l)+'</option>';
const metric=(v,l,d='')=>'<article class="metric"><small>'+esc(l)+'</small><strong>'+esc(v)+'</strong><small>'+esc(d)+'</small></article>';
const table=(heads,rows)=>'<div class="scroll"><table><thead><tr>'+heads.map(h=>'<th scope="col">'+esc(h)+'</th>').join('')+'</tr></thead><tbody>'+rows.map(r=>'<tr>'+r.map(v=>'<td>'+esc(v)+'</td>').join('')+'</tr>').join('')+'</tbody></table></div>';
export function drawEnt(container,{admin,api}){
 if(!admin){container.replaceChildren();return;}
 const root=document.createElement('section');container.replaceChildren(root);
 root.innerHTML='<section class="card"><h2>Evaluación Nacional Transversal (ENT)</h2><p>Cargue el reporte Excel de resultados generales o el detalle por criterio/pregunta. Revise la validación antes de guardar un corte privado.</p><div class="filters"><label>Año académico <input id="ent-year" type="number" min="2000" max="2099" value="'+esc(today().slice(0,4))+'"></label><label>Ciclo <select id="ent-cycle">'+Array.from({length:10},(_,i)=>opt(String(i+1).padStart(2,'0'),'Ciclo '+(i+1),'05')).join('')+'</select></label><label>Fecha del reporte <input id="ent-date" type="date" max="'+esc(today())+'" value="'+esc(today())+'"></label><label>Reporte ENT (.xlsx) <input id="ent-file" type="file" accept=".xlsx"></label><button id="ent-read">Leer planilla</button></div><p id="ent-status" role="status" aria-live="polite"></p><div id="ent-mapping" hidden></div><div id="ent-preview"></div></section><section class="card"><h2>Historial y dashboard ENT</h2><div class="filters"><label>Corte guardado <select id="ent-history"><option value="">Seleccionar corte</option></select></label><button class="secondary" id="ent-refresh">Actualizar historial</button></div><div id="ent-dashboard" role="status"></div></section>';
 const $=id=>root.querySelector('#'+id),active=()=>root.isConnected;
 let book,matrix,preview,history=[],rev=0,hRev=0;
 const msg=(t,error=false)=>{if(!active())return;$('ent-status').textContent=t;$('ent-status').style.color=error?'#a12424':'';};
 const clear=()=>{preview=null;$('ent-preview').replaceChildren();};
 const period=()=>$('ent-year').value+'-'+$('ent-cycle').value;
 function showMetrics(target,p,isPreview=false){
  const a=analyzeEnt(p.rows,p.tipo),rate=a.grades?a.passed/a.grades:null;
  const grouped=new Map();for(const c of a.detail){const key=JSON.stringify([c.career,c.subject]);if(!grouped.has(key))grouped.set(key,{career:c.career,subject:c.subject,total:0,valid:0,breaches:0,students:new Set()});const v=grouped.get(key);v.total++;if(c.achievement!==null){v.valid++;if(c.achievement<0.6){v.breaches++;v.students.add(c.rut);}}}
  const sorted=[...grouped.values()].sort((a,b)=>b.breaches-a.breaches||a.career.localeCompare(b.career)||a.subject.localeCompare(b.subject));
  target.innerHTML='<h3>'+esc(pName(p.periodo))+' · '+esc(p.corte)+' · '+(p.tipo==='detalle'?'Detalle por criterio':'Resultados generales')+'</h3><div class="metrics">'+metric(fmt(a.students),'Estudiantes únicos')+metric(fmt(a.applications),'Aplicaciones ENT')+metric(fmt(a.rend),'Rendición confirmada')+metric(fmt(a.notRend),'No rindieron')+metric(fmt(a.exempt),'No obligados')+metric(fmt(a.unknown),'Estado sin determinar')+metric(pct(rate),'Aprobación con nota obtenida',fmt(a.passed)+' de '+fmt(a.grades)+' · meta IPG 80 %')+metric(fmt(a.different),'Notas ingresadas distintas')+(p.tipo==='detalle'?metric(fmt(a.breachStudents),'Estudiantes con brecha','Logro por criterio inferior a 60 %')+metric(fmt(a.breaches),'Criterios con brecha',fmt(a.measurable)+' de '+fmt(a.criteria)+' medibles'):'')+'</div>'+(a.conflicts?'<p>Hay '+fmt(a.conflicts)+' inconsistencias de estado o notas; se excluyen los resultados que no se pueden determinar.</p>':'')+(p.tipo==='detalle'?'<h3>Brechas por carrera y asignatura</h3>'+table(['Carrera','Asignatura','Criterios medibles','Brechas','Estudiantes con brecha'],sorted.map(v=>[v.career,v.subject,v.valid+' / '+v.total,fmt(v.breaches),fmt(v.students.size)]))+'<h3>Detalle de brechas</h3><p>Se muestran hasta 100 resultados; no se han generado derivaciones a CSD.</p>'+table(['RUT','Carrera','Asignatura','Unidad','Criterio','Logro'],a.breachRows.slice(0,100).map(c=>[c.rut,c.career,c.subject,c.unit,c.criterion,pct(c.achievement)])):'<p>Este formato no permite identificar brechas por criterio. Cargue el detalle institucional cuando esté disponible.</p>')+(isPreview?'<p>Filas válidas: '+fmt(a.rows)+' · Fuera del alcance: '+fmt(p.excluded)+' · Duplicados exactos excluidos: '+fmt(p.duplicates)+'.</p><button id="ent-save">Guardar corte ENT</button>':'');
 }
 function showMapping(reset=true){
  clear();const h=$('ent-header');let index=Number(h.value)-1;if(!Number.isInteger(index)||!matrix[index]){$('ent-columns').replaceChildren();msg('Seleccione una fila de encabezados válida',true);return;}
  const head=matrix[index],m=guessMapping(head);
  if(reset)$('ent-type').value=m.criterion>=0&&m.max>=0&&m.score>=0?'detalle':'general';
  $('ent-columns').innerHTML=fields.map(([k,l])=>'<label>'+esc(l)+' <select data-ent-field="'+esc(k)+'">'+opt(-1,'Sin asignar',m[k])+Array.from({length:head.length},(_,i)=>opt(i,(i+1)+' · '+(head[i]||'(vacío)'),m[k])).join('')+'</select></label>').join('');
  $('ent-columns').onchange=clear;
 }
 async function sheet(){
  const id=$('ent-sheet').value,v=++rev;clear();matrix=null;$('ent-columns').replaceChildren();
  try{const data=await book.readSheet(id);if(!active()||v!==rev)return;matrix=data;$('ent-header').value=suggestHeader(matrix)+1;showMapping();msg('Revise los encabezados reconocidos y valide el reporte.');}catch(e){msg(e.message,true);}
 }
 $('ent-read').onclick=async()=>{
  const file=$('ent-file').files[0];if(!file||!file.name.toLowerCase().endsWith('.xlsx'))return msg('Seleccione un archivo .xlsx',true);
  if(file.size>30*1024*1024)return msg('El archivo supera 30 MB',true);
  const v=++rev;clear();$('ent-mapping').hidden=true;msg('Leyendo planilla localmente…');$('ent-read').disabled=true;
  try{const data=await readEntWorkbook(await file.arrayBuffer());if(!active()||v!==rev)return;book=data;if(!book.sheets.length)throw Error('El libro no contiene hojas');
   $('ent-mapping').innerHTML='<div class="filters"><label>Hoja <select id="ent-sheet">'+book.sheets.map(s=>opt(s.id,s.name,book.sheets.find(x=>/reporte.*ent/i.test(x.name))?.id||book.sheets[0].id)).join('')+'</select></label><label>Fila de encabezados <input type="number" id="ent-header" min="1" max="50000"></label><label>Tipo de reporte <select id="ent-type"><option value="general">Resultados generales</option><option value="detalle">Detalle por criterio / pregunta</option></select></label></div><details open><summary>Correspondencia de columnas</summary><div id="ent-columns" class="filters"></div></details><label><input id="ent-school-only" type="checkbox"> Si no existe columna Escuela, confirmo que el archivo contiene solo estudiantes de Gestión, Negocios y Marítima.</label><div><button id="ent-validate">Validar reporte ENT</button></div>';
   $('ent-mapping').hidden=false;$('ent-sheet').onchange=sheet;$('ent-header').onchange=()=>{if(matrix)showMapping();};$('ent-type').onchange=clear;$('ent-school-only').onchange=clear;
   $('ent-validate').onclick=()=>{
    clear();try{if(!matrix)throw Error('Seleccione una hoja');const p=period(),d=$('ent-date').value;if(!/^20\d{2}-(0[1-9]|10)$/.test(p)||!d||d.slice(0,4)!==p.slice(0,4)||d>today())throw Error('Revise el período y la fecha de corte');
     const mapping=Object.fromEntries([...root.querySelectorAll('[data-ent-field]')].map(el=>[el.dataset.entField,Number(el.value)]));const used=Object.values(mapping).filter(i=>i>=0);if(new Set(used).size!==used.length)throw Error('Una misma columna no puede representar dos campos');
     const tipo=$('ent-type').value;const result=parseEntRows(matrix,{headerIndex:Number($('ent-header').value)-1,mapping,mode:tipo,period:p,schoolOnly:$('ent-school-only').checked});
     preview={periodo:p,corte:d,tipo,...result};showMetrics($('ent-preview'),preview,true);msg('Validación completada. Revise la vista previa y guarde explícitamente si es correcta.');
     $('ent-save').onclick=async()=>{if(!preview)return;const data=preview,button=$('ent-save');button.disabled=true;try{const saved=await api('importar',{periodo:data.periodo,corte:data.corte,tipo:data.tipo,rows:data.rows});if(!active())return;clear();msg('Corte ENT guardado.');await refresh(saved.id);}catch(e){if(active()){msg(e.message,true);button.disabled=false;}}};
    }catch(e){msg(e.message,true);}
   };
   await sheet();
  }catch(e){msg(e.message,true);}finally{if(active())$('ent-read').disabled=false;}
 };
 for(const id of ['ent-year','ent-cycle','ent-date'])$(id).onchange=clear;
 $('ent-file').onchange=()=>{rev++;book=null;matrix=null;clear();$('ent-mapping').hidden=true;msg('');};
 async function open(id){const v=++hRev;$('ent-dashboard').replaceChildren();if(!id)return;try{const data=await api('leer',{id});if(active()&&v===hRev)showMetrics($('ent-dashboard'),data);}catch(e){if(active()&&v===hRev)$('ent-dashboard').textContent=e.message;}}
 async function refresh(selected=''){const v=++hRev;try{const items=await api('historial');if(!active()||v!==hRev)return;history=items;const id=selected||history[0]?.id||'';$('ent-history').innerHTML=opt('','Seleccionar corte',id)+history.map(h=>opt(h.id,pName(h.periodo)+' · '+h.corte+' · '+h.tipo+' · '+fmt(h.filas)+' filas · '+new Date(h.creado).toLocaleString('es-CL',{timeZone:'America/Santiago'}),id)).join('');if(id)await open(id);else $('ent-dashboard').textContent='Aún no hay cortes ENT guardados.';}catch(e){if(active()&&v===hRev)$('ent-dashboard').textContent=e.message;}}
 $('ent-history').onchange=()=>open($('ent-history').value);$('ent-refresh').onclick=()=>refresh();refresh();
}
