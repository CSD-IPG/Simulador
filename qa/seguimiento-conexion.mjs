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
 const page=await browser.newPage({viewport:{width:1280,height:900}});let admin=true,cuts=[],queue=[],events=[],imported,errors=[];
 page.on('pageerror',e=>errors.push(e.message));
 await page.addInitScript(()=>sessionStorage.setItem('seguimiento_token','synthetic-session'));
 await page.route('**/*',async route=>{const u=route.request().url();if(u===url+'/config.js') return route.fulfill({contentType:'text/javascript',body:'export const SUPABASE_URL='+JSON.stringify(url)+'; export const ANON_KEY="synthetic";'});
  if(u.startsWith(url)&&!u.includes('/rest/v1/rpc/'))return route.continue();
  if(!u.startsWith(url+'/rest/v1/rpc/'))return route.abort();
  const action=route.request().postDataJSON();const {accion,datos}=action;let result;
  if(u.endsWith('/seguimiento_academico')){if(accion==='inicio')result={role:admin?'Dirección':'Consejero',email:'qa@example.invalid',periods:[]};else if(accion==='alertas')result={items:[]};}
  else if(u.endsWith('/seguimiento_integral')){if(accion==='listar')result={periodos:{},fuentes:[],vinculos:[],casos:[],historial:[]};}
  else if(u.endsWith('/seguimiento_conexion')){
   if(accion==='historial')result=cuts;
   if(accion==='importar'){imported=datos;cuts=[{id:'cut1',periodo:datos.periodo,corte:datos.corte,creado:'2026-12-21',inscripciones:datos.rows.length}];result={id:'cut1'};}
   if(accion==='leer')result={rows:imported.rows};
   if(accion==='derivar'){queue=[{periodo:'2026-05',rut:'22222222-2',nombre:'Persona B QA',carrera:'TNS Gestión Logística',riesgo:'En riesgo',aulas:1,estado:'Pendiente',plazo:'2026-12-28',responsable:'qa@example.invalid',corte:'2026-12-21',ficha:null},{periodo:'2026-05',rut:'33333333-3',nombre:'Persona C QA',carrera:'TNS Gestión Logística',riesgo:'Nunca conectado a alguna aula',aulas:1,estado:'Pendiente',plazo:'2026-12-28',responsable:'qa@example.invalid',corte:'2026-12-21',ficha:null}];result={created:2};}
  }else if(u.endsWith('/seguimiento_conexion_gestion')){
   if(accion==='previsualizar')result={personas:2,casos:2,asignables:2,existentes:0,sinResponsable:0,pendientes:[]};
   if(accion==='cola')result=queue;
   if(accion==='historial')result=events;
   if(accion==='registrar'){assert.equal(datos.rut,'22222222-2');events.push({...datos,fecha:'2026-12-22',autor:'qa@example.invalid'});queue[0].estado=datos.resultado;result={id:datos.id};}
  }
  if(result===undefined){errors.push('RPC inesperada: '+accion);return route.fulfill({status:500,contentType:'application/json',body:'{}'});}
  return route.fulfill({status:200,contentType:'application/json',headers:{'Access-Control-Allow-Origin':'*'},body:JSON.stringify(result)});
 });
 // Genera libro XLSX mínimo, nunca utiliza datos reales ni archivos de producción.
 const columns=['rut dv','nombre completo','Sede','Escuela','Carrera','Modalidad','rol','Estado Académico','nombre corto del curso','ESTADO DE CONEXIÓN','DIAS SIN CONEXIÓN','ESTADO DE RIESGO'];
 const row=(rut,name,days,connection,risk)=>[rut,name,'Virtual','ESCUELA DE GESTIÓN NEGOCIOS Y MARÍTIMA','TNS Gestión Logística','Virtual','student','VIGENTE','QA_2026_5',connection,days,risk];
 const rows=[columns,row('11111111-1','Persona A QA','6','CON CONEXIÓN','OK'),row('22222222-2','Persona B QA','7','CON CONEXIÓN','OK'),row('33333333-3','Persona C QA','NUNCA','SIN CONEXIÓN','EN RIESGO')];
 const zip=new JSZip();zip.file('xl/workbook.xml','<workbook xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="ESTUDIANTES" r:id="rId1"/></sheets></workbook>');zip.file('xl/_rels/workbook.xml.rels','<Relationships><Relationship Id="rId1" Target="worksheets/sheet1.xml"/></Relationships>');
 const e=s=>String(s).replace(/&/g,'&amp;').replace(/</g,'&lt;');zip.file('xl/worksheets/sheet1.xml','<worksheet><sheetData>'+rows.map((r,i)=>'<row>'+r.map((v,j)=>'<c r="'+String.fromCharCode(65+j)+(i+1)+'" t="inlineStr"><is><t>'+e(v)+'</t></is></c>').join('')+'</row>').join('')+'</sheetData></worksheet>');
 const workbook=await zip.generateAsync({type:'nodebuffer'});
 await page.goto(url+'/');await page.locator('[data-tab=connection]').click();await page.locator('#connPeriod').fill('2026-05');await page.locator('#connDate').fill('2026-12-21');await page.locator('#connFile').setInputFiles({name:'sintetico.xlsx',mimeType:'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',buffer:workbook});
 await page.getByRole('button',{name:'Validar planilla'}).click();await page.getByRole('heading',{name:'Vista previa (sin guardar)'}).waitFor();assert.match(await page.locator('#connPreview').innerText(),/Diferencias de clasificación/);
 await page.locator('#connSave').click();await page.getByText('Corte guardado.').waitFor();assert.deepEqual(imported.rows.map(x=>x.risk),[false,true,true]);
 await page.locator('#connLoad').click();await page.getByRole('heading',{name:'Previsión de derivaciones (por estudiante y carrera)'}).waitFor();assert(await page.locator('#connDerive').isDisabled());await page.locator('#connConfirm').check();await page.locator('#connDerive').click();
 await page.getByText('Persona B QA',{exact:false}).first().waitFor();await page.locator('#connSearch').fill('Persona B QA');assert.equal(await page.locator('[data-case]').count(),1);await page.locator('[data-case]').click();await page.getByRole('heading',{name:'Registrar gestión'}).waitFor();
 await page.locator('#connEvent select[name=resultado]').selectOption('Contacto efectivo');await page.locator('#connEvent textarea').fill('Contacto sintético de prueba');await page.getByRole('button',{name:'Guardar gestión'}).click();await page.getByText('Gestión registrada en la ficha de conexión.').waitFor();assert.equal(events.length,1);
 await page.locator('#connSearch').fill('Persona B QA');await page.locator('[data-case]').click();await page.getByText('Contacto sintético de prueba').waitFor();
 // Comprobar perfil de consejería, sin controles de importación.
 admin=false;await page.reload();await page.getByRole('heading',{name:'Cartera integral de estudiantes'}).waitFor();assert(!await page.locator('[data-tab=connection]').isVisible());assert.equal(await page.locator('#connDashboard').count(),0);assert.equal(await page.locator('#connForm').count(),0);
 assert.deepEqual(errors,[]);console.log('OK: carga XLSX, umbral inclusivo, dashboard, historial, derivación, gestión y vista consejería (RPC simuladas).');
}finally{if(browser)await browser.close();server.close();}
