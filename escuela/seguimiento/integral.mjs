// Una persona por RUT; las carreras y los períodos conservan su propio alcance.
export const sources=['notas','conexion','ent'];
export const sourceLabels={notas:'Notas',conexion:'Conexión',ent:'ENT',integral:'Integral',nimbi:'NIMBI',correo_inicial:'Correo inicial',automatico:'Asignación automática'};
export const periodName=p=>p?'Ciclo '+Number(p.slice(5))+' · '+p.slice(0,4):'Sin reporte';
export const norm=s=>String(s??'').normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLowerCase().replace(/[^a-z0-9]/g,'');
export const priority=(n,low=false)=>low?'Baja':['Sin alerta','Moderada','Alta','Crítica'][n];
export const gestionLabels={pendiente:'Pendiente de gestión',gestion_iniciada:'Gestión iniciada · seguimiento',cerrado_escuela:'Cerrado por Escuela'};
export const nimbiLabel=s=>s==='Cerrado'?'Cerrado en NIMBI':s==='Contactado'?'Contactado en NIMBI':s==='Seguimiento'?'Seguimiento en NIMBI':'Sin registro';
export function consolidate(data){
 const map=new Map();
 const csdDisponible=Array.isArray(data.csd_accesos),accesos=new Map((csdDisponible?data.csd_accesos:[]).map(x=>[x.rut,x]));
 const get=x=>{if(!map.has(x.rut))map.set(x.rut,{rut:x.rut,name:x.nombre||x.rut,namePeriod:'',careers:new Map(),sources:[],links:[],cases:[],observations:[]});const p=map.get(x.rut);if(x.nombre&&x.nombre!==x.rut&&(!p.name||p.name===p.rut||x.periodo>=p.namePeriod)){p.name=x.nombre;p.namePeriod=x.periodo||'';}const key=x.ck||x.clave_carrera;if(key)p.careers.set(key,x.carrera);return p;};
 for(const x of data.fuentes||[])get(x).sources.push(x);
 for(const x of data.vinculos||[])get(x).links.push(x);
 for(const x of data.casos||[])get(x).cases.push(x);
 for(const x of data.gestiones_riesgo||[]){const p=map.get(x.rut);if(p){if(!p.schoolRisks)p.schoolRisks=[];p.schoolRisks.push(x);}}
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
  const currentRisks=sources.flatMap(s=>status[s].rows).filter(f=>f.riesgo===true);
  const schoolRisks=Array.isArray(data.gestiones_riesgo)?(p.schoolRisks||[]):currentRisks.map(f=>({rut:f.rut,ck:f.ck,fuente:f.fuente,periodo:f.periodo,estado:p.cases.some(c=>c.clave_carrera===f.ck&&c.cerrado&&c.periodo>=f.periodo)?'cerrado_escuela':'pendiente'}));
  const pending=schoolRisks.filter(f=>f.estado==='pendiente'),actionable=schoolRisks.some(f=>f.estado!=='cerrado_escuela');
  const schoolState=pending.length?'Pendiente de gestión':schoolRisks.some(f=>f.estado==='gestion_iniciada')?'Gestión iniciada · seguimiento':schoolRisks.length?'Cerrado por Escuela':active.length?'Seguimiento anterior pendiente':'Sin alerta actual';
  const gradeRows=status.notas.rows.filter(f=>f.riesgo===true),gradeAlerts=gradeRows.reduce((n,f)=>n+Number(f.extra?.asignaturas_riesgo??f.alertas??0),0),actualFails=gradeRows.reduce((n,f)=>n+Number(f.extra?.reprobadas||0),0);
  const low=flags.length===1&&flags[0]==='notas'&&gradeAlerts===1&&actualFails>=1&&gradeRows.every(f=>Number(f.extra?.sin_participar||0)===0&&Number(f.extra?.no_rindio||0)===0);
  const observationActive=p.observations.some(o=>!['Resuelto','Descartado'].includes(o.estado));
  const assignees=[...new Set((integral.length?integral:active).map(v=>v.responsable).filter(Boolean))];
  const supervisors=[...new Set((integral.length?integral:active).map(v=>v.supervisor).filter(Boolean))];
  const state=integral.some(v=>v.abierto)?'Integral abierto':active.some(v=>v.origen==='automatico')?'Asignación automática':active.length?'Gestión de origen abierta':integral.length&&integral.every(v=>!v.abierto)?(actionable?'Nueva alerta tras cierre':'Integral cerrado'):p.links.length?'Historial cerrado':'Sin asignación';
  const due=(integral.some(v=>v.abierto)?integral.filter(v=>v.abierto):active).map(v=>v.proximo).filter(Boolean).sort()[0]||null;
  const evidenciaCsd=accesos.get(p.rut),ultimoAccesoCsd=evidenciaCsd?.ultimo_acceso||null,estadoCsd=ultimoAccesoCsd?(evidenciaCsd.metodo==='correo_probable'?'correo_probable':'si'):csdDisponible?'sin_registro':'desconocido';
  const nimbi=(p.nimbi||[]).sort((a,b)=>String(b.ultima).localeCompare(String(a.ultima))||String(a.ck).localeCompare(String(b.ck))),nimbiLatest=nimbi[0]||null,nimbiReview=nimbi.some(x=>x.estado==='Cerrado'&&pending.some(v=>v.ck===x.ck));
  const nivel=priority(flags.length,low),urgent=['Alta','Crítica'].includes(nivel)&&actionable;
  return {...p,schoolRisks,pending,schoolState,urgent,nimbi,nimbiLatest,nimbiReview,ultimoAccesoCsd,estadoCsd,careers:[...p.careers.entries()].map(([ck,carrera])=>({ck,carrera})),status,flags,prior,active,assignees,supervisors,state,due,actionable,observationActive,priority:nivel};
 }).sort((a,b)=>['Sin alerta','Baja','Moderada','Alta','Crítica'].indexOf(b.priority)-['Sin alerta','Baja','Moderada','Alta','Crítica'].indexOf(a.priority)||Number(b.pending.length>0)-Number(a.pending.length>0)||Number(b.active.length>0)-Number(a.active.length>0)||String(a.due||'9999').localeCompare(String(b.due||'9999'))||a.name.localeCompare(b.name,'es'));
}
export function filterPeople(people,filters){
 const query=norm(filters.query);return people.filter(p=>(filters.pool==='all'||(filters.pool==='closed'?p.state==='Integral cerrado'||p.state==='Historial cerrado':filters.pool==='observations'?p.observationActive:filters.pool==='urgent'?p.urgent:filters.pool==='pending'?p.pending.length>0:p.actionable||p.active.length))&&(!query||norm(p.name+' '+p.rut).includes(query))&&(!filters.career||p.careers.some(c=>c.ck===filters.career))&&(!filters.risk||p.status[filters.risk]?.risk===true)&&(!filters.priority||p.priority===filters.priority)&&(!filters.school||p.schoolState===filters.school)&&(!filters.state||p.state===filters.state)&&(!filters.csd||p.estadoCsd===filters.csd)&&(!filters.nimbi||(filters.nimbi==='revisar'?p.nimbiReview:filters.nimbi==='sin_registro'?!p.nimbiLatest:p.nimbi.some(x=>x.estado===filters.nimbi))));
}
