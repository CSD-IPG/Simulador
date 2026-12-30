import {nodes,fleet,missions,clock,loadFor,forecast,startRun,tick,continueRun,result} from "./engine.mjs";
import {createMap} from "./map.mjs?v=2";

const $=id=>document.getElementById(id);
const draw=createMap($("map"));
const clp=new Intl.NumberFormat("es-CL",{style:"currency",currency:"CLP",maximumFractionDigits:0});
const duration=650;
const reduced=matchMedia("(prefers-reduced-motion: reduce)").matches;
let mission=missions[0],plans=[[],[]],run=null,phase="plan",paused=false,since=0;
let missionIndex=0,mode="guide";
let verified=false,incidentAcknowledged=false,focusedUnit=null,reportedDeliveries=0;
const callsigns=["FR-01","CS-02"];
const phases={plan:"Planificación",running:"Turno activo",incident:"Contingencia",finished:"Turno cerrado"};

missions.forEach((m,i)=>$("mission").add(new Option(m.title,String(i))));
function status(text,error=false){
  $("status").textContent=text;
  $("status").classList.toggle("error",error);
}
function radio(source,message,alert=false){
  const log=$("radio-log");
  const item=document.createElement("li");
  item.dataset.alert=String(alert);
  const time=document.createElement("time");
  time.textContent=clock(run?.minute||0);
  const line=document.createElement("span");
  line.textContent=source+" · "+message;
  item.append(time,line);
  log.prepend(item);
  if(log.children.length>24)log.lastElementChild.remove();
}
function invalidatePlan(){
  verified=false;
  $("check-report").hidden=true;
}
function verifyPlan(){
  if(phase!=="plan")return;
  const report=$("check-report");
  report.hidden=false;
  try{
    startRun(mission,plans);
    const forecasts=plans.map(route=>forecast(mission,route));
    const late=forecasts.flatMap(x=>x.stops).filter(x=>x.late);
    const returnLate=forecasts.some(x=>x.finish>mission.end);
    report.replaceChildren(Object.assign(document.createElement("strong"),{textContent:"Comprobación previa"}));
    const list=document.createElement("ul");
    const checks=[
      ["Asignación completa y capacidad dentro del límite",false],
      ["Cadena de frío verificada",false],
      mode==="guide"
        ? [late.length?late.length+" pedidos con riesgo de atraso":"Ventanas previstas dentro de plazo",late.length>0]
        : ["Ventanas a cargo del operador en modo Desafío",false]
    ];
    if(mode==="guide")checks.push([returnLate?"Regreso previsto después del cierre":"Regreso previsto antes del cierre",returnLate]);
    for(const [text,warning] of checks){
      const row=document.createElement("li");
      row.textContent=text;
      if(warning)row.className="risk";
      list.append(row);
    }
    report.append(list);
    verified=true;
    const warning=mode==="guide"&&(late.length>0||returnLate);
    status(warning?"Hay alertas. Ajusta la secuencia o autoriza la salida con el plan actual.":"Plan verificado. Autoriza la salida cuando estés listo.",warning);
    radio("Central","Verificación del manifiesto y la flota completada.",warning);
  }catch(error){
    report.textContent=error.message;
    status(error.message,true);
  }
  render();
}
function render(){
  const planning=phase==="plan",guide=mode==="guide";
  const active=document.activeElement?.dataset.focus;
  $("clock").textContent=clock(run?.minute||0);
  $("delivered").textContent=(run?.done.length||0)+" / "+mission.jobs.length;
  $("closing").textContent=clock(mission.end);
  $("brief-title").textContent=mission.title;
  $("brief").textContent=mission.brief;
  document.body.dataset.phase=phase;
  $("phase-lamp").dataset.phase=phase;
  $("phase-lamp").textContent=phase==="running"&&paused?"Turno en pausa":phases[phase];
  $("validate").disabled=!planning;
  $("dispatch").disabled=!planning||!verified;
  $("pause").disabled=phase!=="running";
  $("pause-label").textContent=paused?"Reanudar reloj":"Pausar reloj";
  $("step").disabled=phase!=="running"||!paused;
  $("radio").disabled=planning||phase==="finished";
  $("plan-state").textContent=plans.flat().length+" / "+mission.jobs.length+" asignados";
  $("incident").hidden=phase!=="incident";
  $("acknowledge").disabled=incidentAcknowledged;
  $("resume").disabled=!incidentAcknowledged;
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
        invalidatePlan();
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
    const origin=current?.leg?.node||current?.node||"D";
    const departure=current?.leg?.end??run?.minute??0;
    const estimate=editable?forecast(mission,todo,origin,departure,run?.closed):null;
    const withoutClosure=phase==="incident"?forecast(mission,todo,origin,departure):null;
    const panel=document.createElement("section");panel.className="vehicle";panel.style.setProperty("--vehicle",vehicle.color);
    const remaining=current?current.todo.concat(current.leg?.id===undefined?[]:[current.leg.id]):plans[i];
    panel.innerHTML=`<div class="fleet-head"><h3>${callsigns[i]} · ${vehicle.name}</h3><span>${loadFor(mission,remaining)} / ${vehicle.capacity} uds.</span></div>`;
    if(current?.leg){
      const leg=document.createElement("p");leg.className="sub";
      leg.textContent=(current.leg.id===undefined?"Regresando a base":(run.minute>=current.leg.arrival?"En punto de entrega · ":"En ruta · ")+nodes[current.leg.node][2])
        +" · ETA "+clock(current.leg.arrival);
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
          if(planning){
            invalidatePlan();
            status("Secuencia actualizada. Verifica el plan antes de autorizar la salida.");
          }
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
    if(withoutClosure&&todo.length){
      const extra=Math.max(0,estimate.finish-withoutClosure.finish);
      const impact=document.createElement("p");
      impact.className=extra?"sub risk":"sub";
      impact.textContent=extra?"Cierre vial · +"+extra+" min en la hora de regreso":"Cierre vial · sin demora en el regreso con esta secuencia";
      panel.append(impact);
    }
    return panel;
  }));
  if(active){
    const available=[...document.querySelectorAll("[data-focus]")].filter(el=>!el.disabled);
    const group=active.startsWith("order-")?active.slice(0,active.lastIndexOf("-")):null;
    const next=available.find(el=>el.dataset.focus===active)
      ||(group&&available.find(el=>el.dataset.focus.startsWith(group+"-")));
    next?.focus({preventScroll:true});
  }
  draw(mission,plans,run,0,focusedUnit);
}
function reset(){
  phase="plan";paused=false;run=null;plans=[[],[]];
  invalidatePlan();
  incidentAcknowledged=false;reportedDeliveries=0;
  $("radio-log").replaceChildren();
  radio("Central","Turno abierto. Completa el manifiesto y verifica el plan de salida.");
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
  radio("Central","Flota en base. Revisa la puntualidad, la distancia y el costo del turno.");
}
function advance(){
  const transition=tick(run);
  for(const delivery of run.done.slice(reportedDeliveries)){
    const index=plans.findIndex(route=>route.includes(delivery.id));
    const destination=nodes[mission.jobs[delivery.id][0]][2];
    radio(callsigns[index],"Entrega confirmada en "+destination+(delivery.late?" · atraso de "+delivery.late+" min":""),Boolean(delivery.late));
  }
  reportedDeliveries=run.done.length;
  if(transition==="incident"){
    phase="incident";
    incidentAcknowledged=false;
    const [a,b]=mission.closure;
    $("incident-text").textContent=nodes[a][2]+" – "+nodes[b][2]+". El cierre se aplica a los próximos trayectos. Puedes reordenar las paradas pendientes de cada vehículo antes de continuar.";
    status("Despacho en pausa. Acusa recibo, revisa las rutas y transmite el nuevo plan.");
    radio("Tráfico","Cierre entre "+nodes[a][2]+" y "+nodes[b][2]+". Se requiere confirmación de Central.",true);
  }else if(transition==="finished")finish();
  render();
  if(transition==="incident")$("acknowledge").focus();
  if(transition==="finished")$("result-title").focus();
}
$("validate").onclick=verifyPlan;
$("dispatch").onclick=()=>{
  if(phase!=="plan"||!verified)return;
  try{
    run=startRun(mission,plans);
    phase="running";paused=false;since=performance.now();
    status("Flota en ruta. Sigue las entregas en el mapa.");
    radio("Central","Salida autorizada. Flota en ruta desde el centro de distribución.");
    render();
    $("pause").focus();
  }catch(error){status(error.message,true);}
};
$("acknowledge").onclick=()=>{
  if(phase!=="incident"||incidentAcknowledged)return;
  incidentAcknowledged=true;
  radio("Central","Cierre recibido. Validando los recorridos de las entregas pendientes.");
  status("Revisa la nueva proyección. Si corresponde, reordena las paradas pendientes y transmite el plan.");
  render();
  $("resume").focus();
};
$("resume").onclick=()=>{
  if(phase!=="incident"||!incidentAcknowledged)return;
  continueRun(run);phase="running";paused=false;since=performance.now();
  status("Rutas actualizadas. El despacho continúa.");
  radio("Central","Nuevo plan transmitido. El despacho continúa por vías habilitadas.");
  render();$("pause").focus();
};
$("pause").onclick=()=>{paused=!paused;since=performance.now();render();};
$("step").onclick=()=>{if(phase==="running"&&paused)advance();};
$("radio").onclick=()=>{
  if(!run||phase==="finished")return;
  run.vehicles.forEach((v,i)=>{
    if(v.finished)radio(callsigns[i],"En base. Ruta completada.");
    else if(v.leg)radio(callsigns[i],(run.minute>=v.leg.arrival?"En sitio · ":"En ruta · ")+nodes[v.leg.node][2]+
      ". "+(run.minute>=v.leg.arrival?"Salida estimada "+clock(v.leg.end):"Llegada prevista "+clock(v.leg.arrival))+
      " · "+v.todo.length+" paradas posteriores.");
    else radio(callsigns[i],"En "+nodes[v.node][2]+". A la espera de instrucciones.");
  });
  $("radio-log").scrollTop=0;
  status("Flota consultada. Revisa las respuestas en Radio y bitácora.");
};
$("fullscreen").onclick=async()=>{
  try{
    if(document.fullscreenElement)await document.exitFullscreen();
    else await document.documentElement.requestFullscreen();
  }catch{status("La pantalla completa no está disponible en este navegador.",true);}
};
document.addEventListener("fullscreenchange",()=>{
  $("fullscreen-label").textContent=document.fullscreenElement?"Salir de pantalla completa":"Pantalla completa";
});
document.querySelectorAll("[data-unit]").forEach(button=>{
  button.onclick=()=>{
    focusedUnit=button.dataset.unit==="all"?null:Number(button.dataset.unit);
    document.querySelectorAll("[data-unit]").forEach(other=>other.setAttribute("aria-pressed",String(other===button)));
    draw(mission,plans,run,0,focusedUnit);
  };
});
document.addEventListener("keydown",event=>{
  if(event.repeat||event.metaKey||event.ctrlKey||event.altKey||event.target.closest("input,select,textarea,[contenteditable]"))return;
  const command={1:"validate",2:"dispatch",3:"pause",4:"step",5:"radio",6:"fullscreen"}[event.key];
  if(command&&!$(command).disabled){event.preventDefault();$(command).click();}
});
$("reset").onclick=()=>{if(!run||phase==="finished"||confirm("¿Reiniciar el turno y descartar esta partida?"))reset();};
$("mission").onchange=reset;
$("mode").onchange=()=>{
  if(phase==="finished")reset();
  else{mode=$("mode").value;invalidatePlan();render();}
};
function animate(now){
  if(phase==="running"&&!paused){
    if(now-since>=duration){since=now;advance();}
    if(!reduced&&phase==="running"&&!paused)draw(mission,plans,run,Math.min(1,(now-since)/duration),focusedUnit);
  }
  requestAnimationFrame(animate);
}
reset();
requestAnimationFrame(animate);
