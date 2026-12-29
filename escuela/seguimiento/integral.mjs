// Una persona por RUT; las carreras y los períodos conservan su propio alcance.
export const sources=['notas','conexion','ent'];
export const sourceLabels={notas:'Notas',conexion:'Conexión',ent:'ENT',integral:'Integral',nimbi:'NIMBI',automatico:'Asignación automática'};
export const periodName=p=>p?'Ciclo '+Number(p.slice(5))+' · '+p.slice(0,4):'Sin reporte';
export const norm=s=>String(s??'').normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLowerCase().replace(/[^a-z0-9]/g,'');
export const priority=n=>['Sin alerta','Moderada','Alta','Crítica'][n];
export function consolidate(data){
 const map=new Map();
 const csdDisponible=Array.isArray(data.csd_accesos),accesos=new Map((csdDisponible?data.csd_accesos:[]).map(x=>[x.rut,x]));
 const get=x=>{if(!map.has(x.rut))map.set(x.rut,{rut:x.rut,name:x.nombre||x.rut,namePeriod:'',careers:new Map(),sources:[],links:[],cases:[],observations:[]});const p=map.get(x.rut);if(x.nombre&&x.nombre!==x.rut&&(!p.name||p.name===p.rut||x.periodo>=p.namePeriod)){p.name=x.nombre;p.namePeriod=x.periodo||'';}const key=x.ck||x.clave_carrera;if(key)p.careers.set(key,x.carrera);return p;};
 for(const x of data.fuentes||[])get(x).sources.push(x);
 for(const x of data.vinculos||[])get(x).links.push(x);
 for(const x of data.casos||[])get(x).cases.push(x);
 for(const x of data.nimbi||[]){const p=map.get(x.rut);if(p){if(!p.nimbi)p.nimbi=[];p.nimbi.push(x);}}
 for(const x of data.observaciones||[]){const p=map.get(x.rut);if(p)p.observations.push(x);}
 return [...map.values()].map(p=>{
  const status={};
  for(const source of sources){
   const rows=p.sources.filter(x=>x.fuente===source&&x.periodo===data.periodos?.[source]);
   status[source]={risk:rows.some(x=>x.riesgo===true)?true:rows.some(x=>x.riesgo===false)?false:null,rows,period:data.periodos?.[source]||null};
  }
  const flags=sources.filter(s=>status[s].risk===true);
  const integral=p.links.filter(v=>v.origen==='integral');
  const covers=v=>integral.some(i=>i.ck===v.ck&&i.periodo>=v.periodo);
  const active=p.links.filter(v=>v.abierto&&(v.origen==='integral'||!covers(v)));
  const prior=active.filter(v=>['notas','conexion'].includes(v.origen)&&v.periodo!==data.periodos?.[v.origen]);
  const actionable=sources.flatMap(s=>status[s].rows).some(f=>f.riesgo===true&&!p.cases.some(c=>c.clave_carrera===f.ck&&c.cerrado&&c.periodo>=f.periodo));
  const observationActive=p.observations.some(o=>!['Resuelto','Descartado'].includes(o.estado));
  const assignees=[...new Set((integral.length?integral:active).map(v=>v.responsable).filter(Boolean))];
  const supervisors=[...new Set((integral.length?integral:active).map(v=>v.supervisor).filter(Boolean))];
  const state=integral.some(v=>v.abierto)?'Integral abierto':active.some(v=>v.origen==='automatico')?'Asignación automática':active.length?'Gestión de origen abierta':integral.length&&integral.every(v=>!v.abierto)?(actionable?'Nueva alerta tras cierre':'Integral cerrado'):p.links.length?'Historial cerrado':'Sin asignación';
  const due=(integral.some(v=>v.abierto)?integral.filter(v=>v.abierto):active).map(v=>v.proximo).filter(Boolean).sort()[0]||null;
  const evidenciaCsd=accesos.get(p.rut),ultimoAccesoCsd=evidenciaCsd?.ultimo_acceso||null,estadoCsd=ultimoAccesoCsd?(evidenciaCsd.metodo==='correo_probable'?'correo_probable':'si'):csdDisponible?'sin_registro':'desconocido';
  const nimbi=(p.nimbi||[]).sort((a,b)=>String(b.ultima).localeCompare(String(a.ultima))||String(a.ck).localeCompare(String(b.ck))),nimbiLatest=nimbi[0]||null,nimbiReview=nimbi.some(x=>x.revisar&&(active.some(v=>v.ck===x.ck)||actionable));
  return {...p,nimbi,nimbiLatest,nimbiReview,ultimoAccesoCsd,estadoCsd,careers:[...p.careers.entries()].map(([ck,carrera])=>({ck,carrera})),status,flags,prior,active,assignees,supervisors,state,due,actionable,observationActive,priority:priority(flags.length)};
 }).sort((a,b)=>b.flags.length-a.flags.length||Number(b.active.length>0)-Number(a.active.length>0)||String(a.due||'9999').localeCompare(String(b.due||'9999'))||a.name.localeCompare(b.name,'es'));
}
export function filterPeople(people,filters){
 const query=norm(filters.query);return people.filter(p=>(filters.pool==='all'||(filters.pool==='closed'?p.state==='Integral cerrado'||p.state==='Historial cerrado':filters.pool==='observations'?p.observationActive:p.actionable||p.active.length))&&(!query||norm(p.name+' '+p.rut).includes(query))&&(!filters.career||p.careers.some(c=>c.ck===filters.career))&&(!filters.risk||p.status[filters.risk]?.risk===true)&&(!filters.priority||p.priority===filters.priority)&&(!filters.state||p.state===filters.state)&&(!filters.csd||p.estadoCsd===filters.csd)&&(!filters.nimbi||(filters.nimbi==='revisar'?p.nimbiReview:filters.nimbi==='sin_registro'?!p.nimbiLatest:p.nimbiLatest?.estado===filters.nimbi)));
}
