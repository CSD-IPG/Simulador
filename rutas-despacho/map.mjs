import {nodes,roads,fleet,path} from "./engine.mjs";

export function createMap(canvas){
  const w=1080,h=660;
  const c=canvas.getContext("2d");
  const layer=document.createElement("canvas");
  const ratio=Math.min(window.devicePixelRatio||1,2);
  canvas.width=layer.width=w*ratio;
  canvas.height=layer.height=h*ratio;
  const base=layer.getContext("2d");
  base.scale(ratio,ratio);
  c.scale(ratio,ratio);
  const iso=([x,y],z=0)=>[540+(x-y)*92,172+(x+y)*42-z];
  const join=(ctx,points)=>{ctx.beginPath();points.forEach(([x,y],i)=>i?ctx.lineTo(x,y):ctx.moveTo(x,y));};
  const fill=(ctx,points,color)=>{join(ctx,points);ctx.closePath();ctx.fillStyle=color;ctx.fill();};
  function block(ctx,x,y,width,length,height,colors,offset=0){
    const floor=[[x,y],[x+width,y],[x+width,y+length],[x,y+length]];
    const a=floor.map(p=>iso(p,offset)),b=floor.map(p=>iso(p,height+offset));
    fill(ctx,[a[1],a[2],b[2],b[1]],colors[1]);
    fill(ctx,[a[2],a[3],b[3],b[2]],colors[2]);
    fill(ctx,b,colors[0]);
  }
  const sky=base.createLinearGradient(0,0,0,h);
  sky.addColorStop(0,"#112d40");sky.addColorStop(1,"#47757b");
  base.fillStyle=sky;base.fillRect(0,0,w,h);
  for(let j=0;j<3;j++){
    const ridge=Array.from({length:19},(_,i)=>[i*65,163+j*25+Math.sin(i*.65+j)*18+Math.cos(i*1.74)*8]);
    fill(base,[[0,h],...ridge,[1170,h]],["#294b5d","#37606b","#43747a"][j]);
  }
  base.save();base.shadowColor="#051620a8";base.shadowBlur=28;base.shadowOffsetY=26;
  block(base,-.55,-.55,5.1,5.1,0,["#385652","#25464c","#1e3943"]);
  base.restore();
  block(base,-.55,-.55,5.1,5.1,0,["#426a60","#3e625b","#2e5854"]);
  // Exposed faces on the raised district model.
  const rim=[[-.55,4.55],[4.55,4.55],[4.55,-.55]];
  fill(base,[iso(rim[0]),iso(rim[1]),iso(rim[1],-25),iso(rim[0],-25)],"#203d47");
  fill(base,[iso(rim[1]),iso(rim[2]),iso(rim[2],-25),iso(rim[1],-25)],"#294a53");
  for(let x=-.49;x<4.5;x+=.2)for(let y=-.49;y<4.5;y+=.21){
    const tone=.05+.055*(Math.sin(x*41+y*93)+1)/2;
    fill(base,[[x,y],[x+.15,y],[x+.15,y+.17],[x,y+.17]].map(p=>iso(p)),"rgba(195,224,184,"+tone+")");
  }
  const coords=id=>nodes[id].slice(0,2);
  function road(ctx,points,color,width,dash=[]){
    if(points.length<2)return;
    join(ctx,points.map(p=>iso(p,1)));ctx.strokeStyle=color;ctx.lineWidth=width;ctx.lineJoin="round";ctx.lineCap="round";
    ctx.setLineDash(dash);ctx.stroke();ctx.setLineDash([]);
  }
  for(const width of [20,15,1.3]){
    for(const [a,b] of roads)road(base,[coords(a),coords(b)],width===20?"#749091":width===15?"#263b47":"#c9c9a6",width,width<2?[6,8]:[]);
  }
  const destinations=[["D",.28,.26,52],["B",-.73,-.66,49],["E",-.8,.29,38],["F",.27,-.72,43],["G",.27,.24,34],["I",.25,.26,36]];
  const objects=[];
  for(let i=0;i<48;i++){
    const x=((i*83)%451)/100-.26,y=((i*127+41)%447)/100-.24;
    if(Math.min(...[0,2,4].map(n=>Math.abs(x-n)),... [0,2,4].map(n=>Math.abs(y-n)))<.23)continue;
    objects.push({x,y,tree:i%3===0,height:16+(i*19)%35});
  }
  for(const [id,dx,dy,height] of destinations){
    const [x,y]=coords(id);
    objects.push({x:x+dx,y:y+dy,id,height});
  }
  objects.sort((a,b)=>a.x+a.y-b.x-b.y);
  for(const o of objects){
    const {x,y,height}=o;
    const width=o.id ? .57:.28;
    if(o.tree){
      for(let i=0;i<2;i++){
        const [u,v]=iso([x+.11*i,y+.17*i]);
        base.fillStyle="#766650";base.fillRect(u-2,v-14,4,14);
        const green=base.createRadialGradient(u-3,v-18,2,u,v-15,13);
        green.addColorStop(0,"#a0c67d");green.addColorStop(1,"#315e57");
        base.fillStyle=green;base.beginPath();base.ellipse(u,v-15,10,13,0,0,Math.PI*2);base.fill();
      }
      continue;
    }
    const colors=o.id==="D"?["#c3dfd4","#518d89","#729b98"]:o.id==="B"?["#e6c6aa","#986e67","#bd8c79"]:["#adc3c1","#567d88","#789398"];
    block(base,x+.10,y+.10,width,.50,1,["#243a43","#243a43","#243a43"]);
    block(base,x,y,width,o.id ? .49:.28,height,colors);
    block(base,x+.07,y+.08,width*.46,.16,5,["#526f7d","#3e5968","#456474"],height);
    for(let z=12;z<height-5;z+=13){
      const south=y+(o.id ? .49:.28);
      for(let i=0;i<(o.id?3:2);i++){
        const u=x+.045+i*width*.28;
        fill(base,[iso([u,south],z),iso([u+.05,south],z),iso([u+.05,south],z+5),iso([u,south],z+5)],"#d8e8c7");
      }
    }
  }
  function marker(id,caption,color){
    const [x,y]=iso(coords(id),2);
    c.beginPath();c.ellipse(x,y,9,6,0,0,Math.PI*2);c.fillStyle=color;c.fill();c.strokeStyle="#102739";c.lineWidth=2;c.stroke();
    c.font="bold 13px system-ui";const width=c.measureText(caption).width+14;
    c.fillStyle="#071b29ed";c.fillRect(x-width/2,y+9,width,22);
    c.fillStyle="#e9f9ff";c.textAlign="center";c.fillText(caption,x,y+25);
  }
  function truck(position,i){
    const [x,y]=position;
    const color=fleet[i].color;
    block(c,x-.11,y-.08,.24,.17,1,["#0b1b22","#0b1b22","#0b1b22"]);
    block(c,x-.12,y-.085,.19,.17,12,[color,i===0?"#248d81":"#bd7841",i===0?"#47b6a6":"#f0a65d"],3);
    block(c,x+.07,y-.085,.08,.17,9,["#d1f1ef","#678a91","#94b8ba"],3);
    const [px,py]=iso(position,22);
    const callsign=i===0?"FR-01":"CS-02";
    c.fillStyle="#071a29f2";c.fillRect(px-25,py-14,50,19);
    c.font="bold 13px ui-monospace,monospace";c.textAlign="center";
    c.fillStyle=color;c.fillText(callsign,px,py);
  }
  return function draw(mission,plans,run,progress=0,focusedUnit=null){
    c.drawImage(layer,0,0,w,h);
    const colors=fleet.map(v=>v.color);
    const closed=run?.closed||[];
    for(let i=0;i<plans.length;i++){
      if(focusedUnit!==null&&focusedUnit!==i)continue;
      const v=run?.vehicles[i];
      const line=points=>road(c,points.map(coords),colors[i],i===0?4.8:3.4,i===0?[]:[6,6]);
      if(v?.leg)line(v.leg.points);
      const tasks=run?v.todo:plans[i];
      let a=v?.leg?.node||v?.node||"D";
      for(const id of tasks){const b=mission.jobs[id][0];line(path(a,b,closed).points);a=b;}
      if(tasks.length)line(path(a,"D",closed).points);
    }
    if(closed.length){
      const [a,b]=mission.closure;
      road(c,[coords(a),coords(b)],"#ff827f",6,[5,7]);
    }
    marker("D","Centro de distribución","#dff7ff");
    for(const [id,[node]] of mission.jobs.entries()){
      marker(node,nodes[node][2],run?.done.some(d=>d.id===id)?"#8dffb3":"#f1ca8b");
    }
    run?.vehicles.forEach((v,i)=>{
      if(focusedUnit!==null&&focusedUnit!==i)return;
      if(v.finished)return;
      const leg=v.leg;
      if(!leg||leg.points.length<2){truck(coords(v.node),i);return;}
      let elapsed=Math.max(0,run.minute+progress-leg.start);
      let j=0;
      while(j<leg.points.length-1){
        const a=leg.points[j],b=leg.points[j+1];
        const edge=roads.find(([u,w])=>(a===u&&b===w)||(a===w&&b===u));
        if(elapsed<=edge[3]||j===leg.points.length-2){
          const t=Math.min(1,elapsed/edge[3]),p=coords(a),q=coords(b);
          truck(p.map((value,k)=>value+(q[k]-value)*t),i);break;
        }
        elapsed-=edge[3];j++;
      }
    });
  };
}
