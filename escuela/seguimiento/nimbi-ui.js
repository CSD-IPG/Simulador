import {readNimbi,chunks} from './nimbi.mjs';
const esc=v=>String(v??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const fmt=v=>Number(v??0).toLocaleString('es-CL');
const today=()=>new Intl.DateTimeFormat('en-CA',{timeZone:'America/Santiago',year:'numeric',month:'2-digit',day:'2-digit'}).format(new Date());
const metric=(label,value)=>'<article class="metric"><small>'+esc(label)+'</small><strong>'+fmt(value)+'</strong></article>';
const counters=()=>({filas:0,nuevas:0,repetidas:0,revisiones:0,excluidas:0,antiguas:0});
const add=(a,b)=>{for(const k of Object.keys(a))a[k]+=Number(b[k]||0);return a;};
const result=a=>'<div class="metrics">'+metric('Nuevas',a.nuevas)+metric('Versiones actualizadas',a.revisiones)+metric('Ya registradas',a.repetidas)+metric('No vinculadas',a.excluidas)+metric('Versiones antiguas',a.antiguas)+'</div>';
export function drawNimbi(container,{admin,api}){
 if(!admin){container.replaceChildren();return;}
 const root=document.createElement('section');container.replaceChildren(root);
 root.innerHTML='<section class="card"><h2>Carga de gestiones NIMBI</h2><p>Suba el reporte histórico o semanal/mensual. La validación cruza RUT y carrera con las fichas existentes, descarta otras escuelas y temas ajenos al seguimiento. No se envían los correos personales, teléfonos ni nombres del estudiante. Las gestiones aparecerán en la misma bitácora de seguimiento.</p><label>Reporte NIMBI (.xlsx)<input id="nimbi-file" type="file" accept=".xlsx"></label><div class="actions"><button id="nimbi-preview">Validar reporte</button><button id="nimbi-save" disabled>Confirmar importación</button></div><p id="nimbi-msg" role="status" aria-live="polite"></p><div id="nimbi-result"></div></section><section class="card"><h2>Historial de importaciones</h2><button id="nimbi-refresh" class="secondary">Actualizar historial</button><div id="nimbi-history" role="status"></div></section>';
 const $=id=>root.querySelector('#'+id),active=()=>root.isConnected;
 let packet=null,busy=false;
 const message=(s,error=false)=>{if(active()){$('nimbi-msg').textContent=s;$('nimbi-msg').className=error?'error':'muted';}};
 const toggle=()=>{if(active()){$('nimbi-preview').disabled=busy;$('nimbi-file').disabled=busy;$('nimbi-save').disabled=busy||!packet||!packet.lots.length;}};
 const history=async()=>{try{const items=await api('historial');if(!active())return;$('nimbi-history').innerHTML=items.length?'<div class="scroll"><table><thead><tr>'+['Fecha','Filas','Nuevas','Actualizadas','Repetidas','Excluidas','Antiguas','Lotes'].map(x=>'<th>'+x+'</th>').join('')+'</tr></thead><tbody>'+items.map(x=>'<tr>'+[new Date(x.fecha).toLocaleString('es-CL',{timeZone:'America/Santiago'}),fmt(x.filas),fmt(x.nuevas),fmt(x.revisiones),fmt(x.repetidas),fmt(x.excluidas),fmt(x.antiguas),fmt(x.lotes)].map(v=>'<td>'+esc(v)+'</td>').join('')+'</tr>').join('')+'</tbody></table></div>':'<p>Sin importaciones registradas.</p>';}catch(e){if(active())$('nimbi-history').textContent=e.message;}};
 $('nimbi-refresh').onclick=history;history();
 $('nimbi-file').onchange=()=>{packet=null;$('nimbi-result').replaceChildren();message('');toggle();};
 $('nimbi-preview').onclick=async()=>{const file=$('nimbi-file').files[0];if(!file||!file.name.toLowerCase().endsWith('.xlsx'))return message('Seleccione el reporte Excel de NIMBI.',true);if(file.size>30*1024*1024)return message('El archivo excede 30 MB; divídalo por fechas.',true);
  busy=true;packet=null;toggle();$('nimbi-result').replaceChildren();
  try{message('Consultando cartera autorizada y leyendo el archivo localmente…');const scope=await api('cartera');if(!active())return;const p=await readNimbi(await file.arrayBuffer(),scope,today());if(!active())return;
   const {summary:s}=p,lots=chunks(p.rows),total=counters();
   $('nimbi-result').innerHTML='<h3>Resultado del cruce local</h3><div class="metrics">'+metric('Gestiones del reporte',s.total)+metric('Coincidencia RUT y carrera',s.matched)+metric('Gestiones elegibles',s.eligible)+metric('Estudiantes elegibles',s.students)+metric('RUT en cartera, carrera distinta',s.careerMismatch)+metric('Fuera de cartera',s.outside)+metric('Temas ajenos excluidos',s.otherTopic)+metric('Inactivas',s.inactive)+metric('Inválidas o identificadores en conflicto',s.invalid+s.conflicts)+metric('Duplicadas en el archivo',s.duplicates)+'</div><p>Estado informado por NIMBI entre elegibles: '+Object.entries(s.states).map(([k,v])=>esc(k)+': '+fmt(v)).join(' · ')+'. Los cierres NIMBI se muestran como antecedentes de revisión, no como resolución automática del riesgo.</p>';
   if(s.conflicts||s.invalid){message('Hay registros inválidos o en conflicto. Corrija el archivo antes de confirmar; no se guardó nada.',true);return;}
   for(let i=0;i<lots.length;i++){message('Validando con Supabase lote '+(i+1)+' de '+lots.length+'…');add(total,await api('previsualizar',{rows:lots[i]}));if(!active())return;}
   $('nimbi-result').insertAdjacentHTML('beforeend','<h3>Validación de versiones en servidor</h3>'+result(total));packet={lots,id:crypto.randomUUID(),next:0,done:counters()};message(lots.length?'Validación finalizada. Confirme para guardar las gestiones elegibles.':'No hay gestiones elegibles. No se guardó nada.');
  }catch(e){message(e.message,true);}finally{busy=false;toggle();}};
 $('nimbi-save').onclick=async()=>{if(!packet||busy)return;if(!confirm('¿Confirma registrar las gestiones NIMBI en las fichas? No se modificarán los cierres ni las asignaciones existentes.'))return;
  busy=true;toggle();try{while(packet.next<packet.lots.length){const i=packet.next;message('Guardando lote '+(i+1)+' de '+packet.lots.length+'…');const r=await api('importar',{id:packet.id,lote:i,confirmado:true,rows:packet.lots[i]});add(packet.done,r);packet.next++;if(!active())return;}
   const s=packet.done;$('nimbi-result').insertAdjacentHTML('beforeend','<h3>Importación comprobada por el servidor</h3>'+result(s));packet=null;message('Importación registrada. Consulte la cartera y las fichas consolidadas.');await history();
  }catch(e){message('Importación incompleta. Lotes confirmados: '+packet.next+'/'+packet.lots.length+'. Reintente con el mismo archivo para continuar sin duplicar. '+e.message,true);}finally{busy=false;toggle();}};
}