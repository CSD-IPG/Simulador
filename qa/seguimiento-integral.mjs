// Prueba de navegador: datos sintéticos, interceptación de TODO acceso externo.
import assert from 'node:assert/strict';
import {createServer} from 'node:http';
import {readFile} from 'node:fs/promises';
import {resolve,extname} from 'node:path';
import {createRequire} from 'node:module';
import {chromium} from 'playwright';
const require=createRequire(import.meta.url), JSZip=require('../escuela/seguimiento/vendor/jszip.min.js');
const home=resolve('escuela/seguimiento');
const types={'.html':'text/html','.js':'text/javascript','.mjs':'text/javascript','.css':'text/css'};
const server=createServer(async(req,res)=>{try{const path=resolve(home,'.'+new URL(req.url,'http://localhost').pathname.replace(/\/$/,'/index.html'));if(!path.startsWith(home+'/'))throw Error('Invalid');const bytes=await readFile(path);res.writeHead(200,{'Content-Type':types[extname(path)]||'application/octet-stream'});res.end(bytes);}catch{res.writeHead(404);res.end();}});
await new Promise(r=>server.listen(0,'127.0.0.1',r));const url='http://127.0.0.1:'+server.address().port;
let browser;
try{
 browser=await chromium.launch({headless:true,args:['--no-sandbox']});
 const page=await browser.newPage({viewport:{width:1280,height:900}});let admin=true,writes=0,events=[],cases=[],errors=[];
 const base={rut:'0-0',ck:'carreraqa',carrera:'Carrera QA',nombre:'Persona QA',periodo:'2026-05',corte:'2026-12-21',riesgo:true,total:1,alertas:1};
 const f=[{...base,fuente:'notas',periodo:'2026-04',extra:{sin_participar:0,no_rindio:0,reprobadas:1},detalle:[{asignatura:'QA notas',seccion:'1',nota:3.5}]},{...base,fuente:'conexion',extra:{nunca:0,dias:7},detalle:[{aula:'QA aula',dias:7,nunca:false,riesgo:true}]},{...base,fuente:'ent',extra:{notas_bajas:1,brechas:1,no_rindieron:0},detalle:{resultados:[{asignatura:'QA ENT',seccion:'1',nota:3.5}],criterios:[{asignatura:'QA ENT',unidad:'1',criterio:'QA criterio',logro:0.5}]}}];
 const other={...base,rut:'1-9',nombre:'Persona no asignada QA',fuente:'conexion',riesgo:false,alertas:0,extra:{dias:6,nunca:0}};
 const legacy={rut:'0-0',ck:'carreraqa',carrera:'Carrera QA',nombre:'Persona QA',periodo:'2026-05',origen:'conexion',abierto:true,responsable:'qa@example.invalid',supervisor:null,estado:'Contacto efectivo',proximo:'2026-12-28',clave_rut:'0-0'};
 const oldEvent={...legacy,id:'old1',origen:'conexion',autor:'qa@example.invalid',fecha:'2026-12-21T12:00:00Z',canal:'Llamada',resultado:'Contacto efectivo',nota:'Contacto histórico QA',proxima:'2026-12-28'};
 page.on('pageerror',e=>errors.push(e.message));await page.addInitScript(()=>sessionStorage.setItem('seguimiento_token','synthetic-session'));
 await page.route('**/*',async route=>{const u=route.request().url();if(u===url+'/config.js')return route.fulfill({contentType:'text/javascript',body:'export const SUPABASE_URL='+JSON.stringify(url)+'; export const ANON_KEY="synthetic";'});if(u.startsWith(url)&&!u.includes('/rest/v1/rpc/'))return route.continue();if(!u.startsWith(url+'/rest/v1/rpc/'))return route.abort();const {accion,datos}=route.request().postDataJSON();let result;
 if(u.endsWith('/seguimiento_academico')){if(accion==='inicio')result={role:admin?'Dirección':'Consejería',email:'qa@example.invalid',periods:[],members:[{active:true,email:'qa@example.invalid',role:'Consejería'}]};else if(accion==='alertas')result={items:[]};}
 if(u.endsWith('/seguimiento_integral')){
  const links=[legacy,...cases.map(c=>({...c,ck:c.clave_carrera,origen:'integral',abierto:!c.cerrado,estado:'Contacto efectivo'}))];
  const resultBase={periodos:{notas:'2026-04',conexion:'2026-05',ent:'2026-05'},vinculos:links,casos:cases,historial:[...events,oldEvent]};
  if(accion==='listar')result={...resultBase,fuentes:admin?[...f,other]:f,historial:[]};
  if(accion==='ficha'){assert.equal(datos.rut,'0-0');result={...resultBase,fuentes:f};}
  if(accion==='registrar'){writes++;assert.deepEqual(datos.causas,['notas','conexion','ent']);assert.equal(datos.nota,'Gestión única QA');cases=[{rut:'0-0',clave_carrera:'carreraqa',carrera:'Carrera QA',nombre:'Persona QA',periodo:'2026-05',responsable:'qa@example.invalid',cerrado:false,evidencia:'Pendiente',proximo:'2027-01-19'}];events.push({...datos,origen:'integral',autor:'qa@example.invalid',fecha:'2026-12-23T12:00:00Z',periodo:'2026-05'});result={id:datos.id};}
 }
 if(result===undefined){errors.push('RPC inesperada '+accion);return route.fulfill({status:500,body:'{}'});}return route.fulfill({status:200,contentType:'application/json',body:JSON.stringify(result)});});
 await page.goto(url+'/');await page.getByRole('heading',{name:'Cartera integral de estudiantes'}).waitFor();await page.locator('[data-person]').first().waitFor();assert.equal(await page.locator('[data-person]').count(),1);
 await page.locator('select[name=pool]').selectOption('all');assert.equal(await page.locator('[data-person]').count(),2);await page.locator('select[name=risk]').selectOption('ent');assert.equal(await page.locator('[data-person]').count(),1);assert.match(await page.locator('#int-list').innerText(),/Crítica/);
 await page.locator('[data-person]').click();await page.getByRole('heading',{name:'Bitácora consolidada'}).waitFor();assert.match(await page.locator('#int-source-details').innerText(),/QA notas/);assert.match(await page.locator('#int-source-details').innerText(),/QA aula/);assert.match(await page.locator('#int-source-details').innerText(),/QA criterio/);assert.match(await page.locator('#int-events').innerText(),/Contacto histórico QA/);
 await page.locator('#int-event textarea[name=nota]').fill('Gestión única QA');await page.locator('#int-event input[name=csd]').fill('CSD QA');await page.getByRole('button',{name:'Guardar intervención única'}).click();await page.getByText('Intervención registrada una sola vez.').waitFor();assert.equal(writes,1);assert.match(await page.locator('#int-events').innerText(),/Gestión única QA/);
 await page.getByRole('button',{name:'Volver a la cartera'}).click();await page.locator('[data-person]').click();await page.getByText('Gestión única QA',{exact:true}).waitFor();
 admin=false;await page.reload();await page.getByRole('heading',{name:'Cartera integral de estudiantes'}).waitFor();await page.locator('[data-person]').first().waitFor();assert(!await page.locator('[data-tab=connection]').isVisible());assert(!await page.locator('[data-tab=ent]').isVisible());assert(!await page.locator('#openImport').isVisible());assert.equal(await page.locator('[data-person]').count(),1);assert.deepEqual(errors,[]);console.log('OK: cartera única, filtros, tres fuentes, detalle histórico, registro único y permisos de interfaz (RPC simuladas).');
}finally{if(browser)await browser.close();server.close();}
