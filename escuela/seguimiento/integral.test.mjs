import assert from 'node:assert/strict';
import {consolidate,filterPeople} from './integral.mjs';
const f=(rut,ck,fuente,periodo,riesgo)=>({rut,ck,fuente,periodo,riesgo,carrera:ck,nombre:'QA '+rut});
const data={periodos:{notas:'2026-04',conexion:'2026-05',ent:'2026-05'},fuentes:[f('0-0','a','notas','2026-04',true),f('0-0','a','conexion','2026-05',true),f('0-0','a','ent','2026-05',true),f('0-0','b','conexion','2026-05',false),f('1-9','a','notas','2026-03',true),f('1-9','a','notas','2026-04',false)],vinculos:[{rut:'1-9',ck:'a',carrera:'a',periodo:'2026-03',origen:'notas',abierto:true,responsable:'qa'}],casos:[]};
const p=consolidate(data);assert.equal(p.length,2);assert.equal(p[0].flags.length,3);assert.equal(p[0].priority,'Crítica');assert.equal(p[0].careers.length,2);assert.equal(p[1].status.notas.risk,false);assert.equal(p[1].status.ent.risk,null);assert.equal(p[1].prior.length,1);assert.equal(filterPeople(p,{pool:'alerts'}).length,2);assert.equal(filterPeople(p,{pool:'all',risk:'ent'}).length,1);console.log('OK: consolidación por RUT, tres alertas, carrera múltiple, fuente sin datos, historial y filtros.');

const closedData={...data,vinculos:[...data.vinculos,{rut:'0-0',ck:'a',carrera:'a',periodo:'2026-05',origen:'conexion',abierto:true,responsable:'qa'},{rut:'0-0',ck:'a',carrera:'a',periodo:'2026-05',origen:'integral',abierto:false,responsable:'qa'}],casos:[{rut:'0-0',clave_carrera:'a',carrera:'a',periodo:'2026-05',cerrado:true}],observaciones:[{rut:'0-0',ck:'a',estado:'En observación'}]};
let closed=consolidate(closedData).find(x=>x.rut==='0-0');assert.equal(closed.state,'Integral cerrado');assert.equal(closed.flags.length,3);assert(!filterPeople([closed],{pool:'alerts'}).length);assert.equal(filterPeople([closed],{pool:'closed'}).length,1);assert.equal(filterPeople([closed],{pool:'observations'}).length,1);
const laterData={...closedData,periodos:{...closedData.periodos,conexion:'2026-06'},fuentes:[...closedData.fuentes,f('0-0','a','conexion','2026-06',true)]};
closed=consolidate(laterData).find(x=>x.rut==='0-0');assert.equal(closed.state,'Nueva alerta tras cierre');assert.equal(filterPeople([closed],{pool:'alerts'}).length,1);
console.log('OK cierre integral: conserva alertas fuente, separa casos cerrados y observaciones; alerta posterior vuelve a cartera.');

const auto=consolidate({...data,vinculos:[...data.vinculos,{rut:'0-0',ck:'a',carrera:'a',periodo:'2026-05',origen:'automatico',abierto:true,responsable:'qa',supervisor:'jefatura'}]}).find(x=>x.rut==='0-0');assert.equal(auto.state,'Asignación automática');assert.deepEqual(auto.assignees,['qa']);assert.equal(auto.prior.length,0);assert.equal(filterPeople([auto],{pool:'alerts'}).length,1);
console.log('OK: asignación automática sin ficha de origen ni falsos pendientes históricos.');
