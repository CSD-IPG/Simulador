import {nodes,fleet,missions,clock,loadFor,forecast,startRun,tick,continueRun,result} from "./engine.mjs";
import {createMap} from "./map.mjs";

const $=id=>document.getElementById(id);
const draw=createMap($("map"));
const clp=new Intl.NumberFormat("es-CL",{style:"currency",currency:"CLP",maximumFractionDigits:0});
const duration=450;
const reduced=matchMedia("(prefers-reduced-motion: reduce)").matches;
let mission=missions[0],plans=[[],[]],run=null,phase="plan",paused=false,since=0;
let missionIndex=0,mode="guide";

missions.forEach((m,i)=>$("mission").add(new Option(m.title,String(i))));
function status(text,error=false){
  $("status").textContent=text;
  $("status").classList.toggle("error",error);
}
function render(){
  const planning=phase==="plan",guide=mode==="guide";
  const active=document.activeElement?.dataset.focus;
  $("clock").textContent=clock(run?.minute||0);
  $("delivered").textContent=(run?.done.length||0)+" / "+mission.jobs.length;
  $("closing").textContent=clock(mission.end);
  $("brief-title").textContent=mission.title;
  $("brief").textContent=mission.brief;
  $("dispatch").hidden=!planning;
  $("pause").hidden=phase!=="running";
  $("pause").textContent=paused?"Reanudar":"Pausar";
  $("step").hidden=phase!=="running"||!paused;
  $("incident").hidden=phase!=="incident";
  $("results").hidden=phase!=="finished";
  $("mission").disabled=!planning&&phase!=="finished";
  $("mode").disabled=!planning&&phase!=="finished";
  $("jobs").replaceChildren(...mission.jobs.map(([node,units,open,close,cold],id)=>{
    const assigned=plans.findIndex(route=>route.includes(id));
    const delivery=run?.done.find(x=>x.id===id);
    const row=document.createElement("div");row.className="job";
    row.innerHTML=`<div><strong>${nodes[node][2]}</strong><small>${clock(open)}–${clock(close)} · ${units} unidades</small><small class="${cold?"cold":""}">${cold?"Refrigerado":"Carga seca"}</small></div>`;
    if(planning){
      const select=document.createElement("select");
      select.dataset.focus="assignment-"+id;
      select.setAttribute("aria-label","Vehículo para "+nodes[node][2]);
      select.add(new Option("Sin asignar","-1"));
      fleet.forEach((v,i)=>select.add(new Option(v.name,String(i))));
      select.value=String(assigned);
      select.onchange=()=>{
        const i=Number(select.value);
        if(i===assigned)return;
        if(i>=0&&((cold&&!fleet[i].cold)||loadFor(mission,plans[i])+units>fleet[i].capacity)){
          status(cold&&!fleet[i].cold?"Este pedido requiere el furgón refrigerado.":"No queda capacidad suficiente en ese vehículo.",true);
          select.value=String(assigned);
          return;
        }
        plans=plans.map(route=>route.filter(x=>x!==id));
        if(i>=0)plans[i].push(id);
        status("Pedido actualizado. Revisa la secuencia antes de despachar.");
        render();
      };
      row.append(select);
    }else{
      const detail=document.createElement("small");
      detail.textContent=delivery?(delivery.late?"Atrasado · ":"Entregado · ")+clock(delivery.time):fleet[assigned].name;
      if(delivery?.late)detail.className="risk";
      row.append(detail);
    }
    return row;
  }));
  $("hint").textContent=guide&&planning?"Ordena las paradas con ↑ y ↓. La previsión muestra la hora de entrega y el regreso a base.":"";
  $("fleet").replaceChildren(...fleet.map((vehicle,i)=>{
    const current=run?.vehicles[i];
    const todo=current?.todo||plans[i];
    const editable=planning||phase==="incident";
    const estimate=editable?forecast(mission,todo,current?.leg?.node||current?.node||"D",current?.leg?.end||run?.minute||0,run?.closed):null;
    const panel=document.createElement("section");panel.className="vehicle";panel.style.setProperty("--vehicle",vehicle.color);
    panel.innerHTML=`<div class="fleet-head"><h3>${vehicle.name}</h3><span>${loadFor(mission,plans[i])} / ${vehicle.capacity} uds.</span></div>`;
    if(current?.leg){
      const leg=document.createElement("p");leg.className="sub";
      leg.textContent=(run.minute>=current.leg.arrival?"En punto de entrega · ":"En ruta · ")+nodes[current.leg.node][2];
      panel.append(leg);
    }
    todo.forEach((id,pos)=>{
      const row=document.createElement("div");row.className="route-row";
      const [node]=mission.jobs[id];
      const stop=estimate?.stops[pos];
      row.innerHTML=`<div>${pos+1}. ${nodes[node][2]}${guide&&stop?`<small class="${stop.late?"risk":""}">Entrega estimada ${clock(stop.minute)}${stop.late?" · fuera de ventana":""}</small>`:""}</div>`;
      if(editable)for(const [direction,label] of [[-1,"↑"],[1,"↓"]]){
        const button=document.createElement("button");button.type="button";button.textContent=label;
        button.dataset.focus="order-"+i+"-"+id+(direction<0?"-up":"-down");
        button.setAttribute("aria-label",(direction<0?"Subir ":"Bajar ")+nodes[node][2]);
        button.disabled=pos+direction<0||pos+direction>=todo.length;
        button.onclick=()=>{
          [todo[pos],todo[pos+direction]]=[todo[pos+direction],todo[pos]];
          render();
        };
        row.append(button);
      }
      panel.append(row);
    });
    if(!todo.length&&!current?.leg)panel.append(Object.assign(document.createElement("small"),{textContent:current?.finished?"En base":"Sin pedidos pendientes"}));
    if(guide&&estimate&&todo.length)panel.append(Object.assign(document.createElement("small"),{
      textContent:"Regreso "+clock(estimate.finish)+" · "+estimate.km+" km · "+clp.format(estimate.km*vehicle.rate)
    }));
    return panel;
  }));
  if(active){
    const available=[...document.querySelectorAll("[data-focus]")].filter(el=>!el.disabled);
    const group=active.startsWith("order-")?active.slice(0,active.lastIndexOf("-")):null;
    const next=available.find(el=>el.dataset.focus===active)
      ||(group&&available.find(el=>el.dataset.focus.startsWith(group+"-")));
    next?.focus({preventScroll:true});
  }
  draw(mission,plans,run);
}
function reset(){
  phase="plan";paused=false;run=null;plans=[[],[]];
  missionIndex=Number($("mission").value);mission=missions[missionIndex];mode=$("mode").value;
  status("Asigna los pedidos y ajusta el orden de las entregas.");
  render();
}
function finish(){
  phase="finished";
  const r=result(run),medal=r.points>=90?"Oro":r.points>=75?"Plata":r.points>=60?"Bronce":"Turno completado";
  let best=r.points;
  try{
    const key="csd-rutas-record-"+missionIndex+"-"+mode;
    best=Math.max(best,Number(localStorage.getItem(key))||0);
    localStorage.setItem(key,String(best));
  }catch{}
  $("results").innerHTML=`<h2 id="result-title" tabindex="-1">${medal} · ${r.points} / 100</h2>
  <div class="result-grid"><div><strong>${run.done.length-r.late.length}/${mission.jobs.length}</strong>Entregas a tiempo</div>
  <div><strong>${r.km} km</strong>Distancia recorrida</div><div><strong>${clp.format(r.cost)}</strong>Costo estimado</div>
  <div><strong>${r.overtime} min</strong>Sobre el cierre del turno</div></div>
  <p>Mejor puntaje en esta misión y modo · ${best}/100</p>
  <ul class="history">${run.done.map(d=>`<li>${clock(d.time)} · ${nodes[mission.jobs[d.id][0]][2]} · ${d.late?"Atraso de "+d.late+" min":"A tiempo"}</li>`).join("")}</ul>
  <p>El puntaje considera atrasos por pedido, tiempo fuera de turno y distancia sobre la meta de ${mission.targetKm} km.</p>`;
  status("Turno terminado. Ambos vehículos regresaron al centro de distribución.");
}
function advance(){
  const transition=tick(run);
  if(transition==="incident"){
    phase="incident";
    const [a,b]=mission.closure;
    $("incident-text").textContent=nodes[a][2]+" – "+nodes[b][2]+". El cierre se aplica a los próximos trayectos. Puedes reordenar las paradas pendientes de cada vehículo antes de continuar.";
    status("Despacho en pausa por contingencia.");
  }else if(transition==="finished")finish();
  render();
  if(transition==="incident")$("resume").focus();
  if(transition==="finished")$("result-title").focus();
}
$("dispatch").onclick=()=>{
  try{
    run=startRun(mission,plans);
    phase="running";paused=false;since=performance.now();
    status("Flota en ruta. Sigue las entregas en el mapa.");
    render();
    $("pause").focus();
  }catch(error){status(error.message,true);}
};
$("resume").onclick=()=>{
  continueRun(run);phase="running";paused=false;since=performance.now();
  status("Rutas actualizadas. El despacho continúa.");
  render();$("pause").focus();
};
$("pause").onclick=()=>{paused=!paused;since=performance.now();render();};
$("step").onclick=()=>{if(phase==="running"&&paused)advance();};
$("reset").onclick=()=>{if(!run||phase==="finished"||confirm("¿Reiniciar el turno y descartar esta partida?"))reset();};
$("mission").onchange=reset;
$("mode").onchange=()=>{
  if(phase==="finished")reset();
  else{mode=$("mode").value;render();}
};
function animate(now){
  if(phase==="running"&&!paused){
    if(now-since>=duration){since=now;advance();}
    if(!reduced&&phase==="running")draw(mission,plans,run,Math.min(1,(now-since)/duration));
  }
  requestAnimationFrame(animate);
}
reset();
requestAnimationFrame(animate);
