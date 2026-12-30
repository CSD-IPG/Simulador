export const nodes = {
  D:[0,0,"Centro de distribución"], A:[2,0,"Cruce Norte"], B:[4,0,"Centro médico"],
  C:[0,2,"Cruce Oeste"], E:[2,2,"Mercado"], F:[4,2,"Supermercado"],
  G:[0,4,"Taller"], H:[2,4,"Cruce Sur"], I:[4,4,"Centro de retiro"]
};
export const roads = [
  ["D","A",5,8],["A","B",5,8],["D","C",5,7],["C","G",5,8],
  ["C","E",4,6],["A","E",4,6],["B","F",5,8],["E","F",4,6],
  ["E","H",4,7],["G","H",5,8],["H","I",5,8],["F","I",5,7]
];
export const fleet = [
  {name:"Furgón refrigerado",capacity:7,rate:440,color:"#52ebca",cold:true},
  {name:"Camión seco",capacity:12,rate:620,color:"#ffbb67",cold:false}
];
export const missions = [
  {title:"Primer turno de reparto",brief:"Desde el centro de distribución, entrega cinco pedidos dentro de sus ventanas. Protege la cadena de frío y vuelve a base antes del cierre del turno.",end:85,targetKm:76,closure:["E","F"], jobs:[
    ["B",3,10,24,true],["F",4,21,43,true],["E",4,8,30,false],["G",3,18,40,false],["I",5,26,57,false]
  ]},
  {title:"Ventanas ajustadas",brief:"Dos entregas refrigeradas tienen prioridad. Organiza la flota para que los pedidos secos también lleguen a tiempo.",end:70,targetKm:74,closure:["B","F"],jobs:[
    ["F",4,9,24,true],["B",3,20,47,true],["G",4,9,23,false],["I",4,21,40,false],["E",3,33,55,false]
  ]},
  {title:"Despacho de alta demanda",brief:"Ambos vehículos operan a plena capacidad. Cumple las ventanas, evita recorridos innecesarios y adapta el despacho a un cierre vial.",end:82,targetKm:82,closure:["G","H"],jobs:[
    ["F",5,8,24,true],["I",2,19,38,true],["E",4,9,24,false],["B",4,19,42,false],["G",4,29,65,false]
  ]}
];
const edgeKey = (a,b) => [a,b].sort().join("");
export function path(from,to,closed=[]){
  const pending = new Set(Object.keys(nodes)), distance = {[from]:0}, previous = {};
  while(pending.size){
    const a=[...pending].sort((x,y)=>(distance[x]??Infinity)-(distance[y]??Infinity))[0];
    if(!Number.isFinite(distance[a]))break;
    if(a===to){
      const points=[to];
      while(points[0]!==from)points.unshift(previous[points[0]].node);
      return {points,minutes:distance[to],km:points.slice(1).reduce((total,p)=>total+previous[p].km,0)};
    }
    pending.delete(a);
    for(const [u,v,km,minutes] of roads){
      const b=u===a?v:v===a?u:null;
      if(!pending.has(b)||closed.includes(edgeKey(a,b)))continue;
      if(distance[a]+minutes<(distance[b]??Infinity)){
        distance[b]=distance[a]+minutes;
        previous[b]={node:a,km};
      }
    }
  }
  throw Error("No existe un recorrido disponible");
}
export const clock = minutes => {
  const total=480+minutes;
  return String(Math.floor(total/60)).padStart(2,"0")+":"+String(total%60).padStart(2,"0");
};
export function loadFor(mission,route){return route.reduce((sum,id)=>sum+mission.jobs[id][1],0);}
export function forecast(mission,route,start="D",minute=0,closed=[]){
  let km=0;
  const stops=route.map(id=>{
    const [node,,open,close]=mission.jobs[id];
    const trip=path(start,node,closed);
    km+=trip.km;
    const arrival=minute+trip.minutes;
    minute=Math.max(arrival,open)+3;
    start=node;
    return {id,arrival,minute,late:Math.max(0,minute-close)};
  });
  const back=path(start,"D",closed);
  return {stops,km:km+back.km,finish:minute+back.minutes};
}
export function startRun(mission,plans){
  const ids=plans.flat();
  if(ids.length!==mission.jobs.length||new Set(ids).size!==ids.length
    ||ids.some(id=>!mission.jobs[id]))throw Error("Asigna todos los pedidos una sola vez.");
  plans.forEach((route,i)=>{
    if(loadFor(mission,route)>fleet[i].capacity)throw Error("La carga supera la capacidad del vehículo.");
    if(!fleet[i].cold&&route.some(id=>mission.jobs[id][4]))throw Error("Los pedidos fríos requieren el furgón refrigerado.");
  });
  const run={mission,minute:0,closed:[],incident:false,done:[],vehicles:plans.map(route=>({
    todo:[...route],node:"D",leg:null,km:0,finished:false
  }))};
  run.vehicles.forEach(v=>schedule(run,v));
  return run;
}
function schedule(run,v){
  const id=v.todo.shift();
  if(id===undefined&&v.node==="D"){v.finished=true;return;}
  const node=id===undefined?"D":run.mission.jobs[id][0];
  const trip=path(v.node,node,run.closed);
  const arrival=run.minute+trip.minutes;
  v.leg={...trip,id,node,start:run.minute,arrival,
    end:id===undefined?arrival:Math.max(arrival,run.mission.jobs[id][2])+3};
}
export function tick(run){
  run.minute++;
  const arrived=run.vehicles.filter(v=>v.leg&&v.leg.end<=run.minute);
  for(const v of arrived){
    const leg=v.leg;
    v.node=leg.node;v.km+=leg.km;v.leg=null;
    if(leg.id===undefined)v.finished=true;
    else run.done.push({id:leg.id,time:run.minute,late:Math.max(0,run.minute-run.mission.jobs[leg.id][3])});
  }
  if(!run.incident&&run.done.length){
    run.incident=true;
    run.closed=[edgeKey(...run.mission.closure)];
    return "incident";
  }
  continueRun(run);
  return run.vehicles.every(v=>v.finished)?"finished":"running";
}
export function continueRun(run){
  run.vehicles.filter(v=>!v.finished&&!v.leg).forEach(v=>schedule(run,v));
}
export function result(run){
  const late=run.done.filter(x=>x.late>0);
  const km=run.vehicles.reduce((s,v)=>s+v.km,0);
  const cost=run.vehicles.reduce((s,v,i)=>s+v.km*fleet[i].rate,0);
  const overtime=Math.max(0,run.minute-run.mission.end);
  const points=Math.max(0,100-late.length*12-Math.min(18,late.reduce((s,x)=>s+x.late,0))-Math.min(15,overtime)-Math.max(0,km-run.mission.targetKm));
  return {late,km,cost,overtime,points};
}
