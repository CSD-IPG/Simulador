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
 const page=await browser.newPage({viewport:{width:1280,height:900}});let admin=true,cuts=[],imported,errors=[],writes=0;
 page.on('pageerror',e=>errors.push(e.message));
 await page.addInitScript(()=>sessionStorage.setItem('seguimiento_token','synthetic-session'));
 await page.route('**/*',async route=>{const u=route.request().url();if(u===url+'/config.js') return route.fulfill({contentType:'text/javascript',body:'export const SUPABASE_URL='+JSON.stringify(url)+'; export const ANON_KEY="synthetic";'});
  if(u.startsWith(url)&&!u.includes('/rest/v1/rpc/'))return route.continue();
  if(!u.startsWith(url+'/rest/v1/rpc/'))return route.abort();
  const {accion,datos}=route.request().postDataJSON();let result;
  if(u.endsWith('/seguimiento_academico')){if(accion==='inicio')result={role:admin?'Dirección':'Consejero',email:'qa@example.invalid',periods:[]};else if(accion==='alertas')result={items:[]};}
  else if(u.endsWith('/seguimiento_integral')){if(accion==='listar')result={periodos:{},fuentes:[],vinculos:[],casos:[],historial:[]};}
  else if(u.endsWith('/seguimiento_ent')){
   assert(admin);if(accion==='historial')result=cuts;
   if(accion==='importar'){writes++;imported=datos;cuts=[{id:'cut1',periodo:datos.periodo,corte:datos.corte,tipo:datos.tipo,creado:'2026-12-21',filas:datos.rows.length}];result={id:'cut1'};}
   if(accion==='leer')result=imported;
  }
  if(result===undefined){errors.push('RPC inesperada: '+accion);return route.fulfill({status:500,contentType:'application/json',body:'{}'});}
  return route.fulfill({status:200,contentType:'application/json',body:JSON.stringify(result)});
 });
 const columns=['RUT estudiante','Nombre completo estudiante','Escuela','Nombre carrera','Nombre asignatura','ID aplicación ENT','N.º unidad evaluada','Código criterio','ID pregunta / dimensión','Estado de evidencia','Puntaje máximo','Puntaje obtenido','Nota ENT obtenida','Nota ENT ingresada'];
 const row=(q,max,score)=>['0-0','Persona QA','Escuela de Gestión, Negocios y Marítima','Carrera QA','Asignatura QA','APP1','1','C1',q,'Calificada',max,score,'3,5','4,0'];
 const rows=[['Resultados ENT por pregunta'],columns,row('P1',10,5),row('P2',20,12)];
 const zip=new JSZip();zip.file('xl/workbook.xml','<workbook xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="Reporte_ENT" r:id="rId1"/></sheets></workbook>');zip.file('xl/_rels/workbook.xml.rels','<Relationships><Relationship Id="rId1" Target="worksheets/sheet1.xml"/></Relationships>');
 const e=s=>String(s).replace(/&/g,'&amp;').replace(/</g,'&lt;');zip.file('xl/worksheets/sheet1.xml','<worksheet><sheetData>'+rows.map((r,i)=>'<row r="'+(i+1)+'">'+r.map((v,j)=>'<c r="'+String.fromCharCode(65+j)+(i+1)+'" t="inlineStr"><is><t>'+e(v)+'</t></is></c>').join('')+'</row>').join('')+'</sheetData></worksheet>');
 const workbook=await zip.generateAsync({type:'nodebuffer'});
 await page.goto(url+'/');await page.locator('[data-tab=ent]').click();await page.locator('#ent-file').setInputFiles({name:'sintetico.xlsx',mimeType:'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',buffer:workbook});
 await page.locator('#ent-read').click();await page.getByText('Revise los encabezados reconocidos y valide el reporte.',{exact:true}).waitFor();assert.equal(await page.locator('#ent-header').inputValue(),'2');assert.equal(await page.locator('#ent-type').inputValue(),'detalle');
 await page.locator('#ent-validate').click();await page.locator('#ent-save').waitFor();assert.equal(writes,0);assert.match(await page.locator('#ent-preview').innerText(),/56,7 %/);
 await page.locator('#ent-save').click();await page.locator('#ent-dashboard').getByText('Detalle de brechas',{exact:true}).waitFor();assert.equal(writes,1);assert.equal(imported.rows.length,2);assert.equal(imported.tipo,'detalle');
 await page.reload();await page.locator('[data-tab=ent]').click();await page.locator('#ent-dashboard').getByText('Detalle de brechas',{exact:true}).waitFor();assert.match(await page.locator('#ent-dashboard').innerText(),/56,7 %/);
 admin=false;await page.reload();await page.getByText('Consejero · qa@example.invalid',{exact:true}).waitFor();assert(!await page.locator('[data-tab=ent]').isVisible());assert.equal(await page.locator('#ent-file').count(),0);
 assert.deepEqual(errors,[]);console.log('OK: pestaña ENT, lectura XLSX, validación, brecha ponderada, historial y restricción de interfaz (RPC simuladas).');
}finally{if(browser)await browser.close();server.close();}
