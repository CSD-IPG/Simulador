// Prueba de interfaz con Excel y respuestas sintéticas; sin datos reales ni acceso externo.
import assert from 'node:assert/strict';
import {createServer} from 'node:http';
import {readFile} from 'node:fs/promises';
import {resolve,extname} from 'node:path';
import {createRequire} from 'node:module';
import {chromium} from 'playwright';
const require=createRequire(import.meta.url),JSZip=require('../escuela/seguimiento/vendor/jszip.min.js');
const home=resolve('escuela/seguimiento'),types={'.html':'text/html','.js':'text/javascript','.mjs':'text/javascript','.css':'text/css'};
const server=createServer(async(req,res)=>{try{const path=resolve(home,'.'+new URL(req.url,'http://localhost').pathname.replace(/\/$/,'/index.html'));if(!path.startsWith(home+'/'))throw Error('Invalid');res.writeHead(200,{'Content-Type':types[extname(path)]||'application/octet-stream'});res.end(await readFile(path));}catch{res.writeHead(404);res.end();}});
await new Promise(r=>server.listen(0,'127.0.0.1',r));const url='http://127.0.0.1:'+server.address().port;
const headers=['Campus','Curso','Rut','Nombre','Apellido','Canal','Tipo','Tema','Subtema','Estado','Comentario','Fecha de gestión','Gestión Activa (bool)','Mail del Gestor','Nombre del Gestor','ID Gestión','Fecha de ingreso de gestión','Fecha última gestión','Correo Personal','Teléfono'];
const row=['Virtual','Carrera QA','0-0','Persona QA','Apellido QA','Email','Seguimiento','Seguimiento conexión','null','Cerrado','Gestión NIMBI sintética','2026-12-20','TRUE','gestor@example.invalid','Gestor QA','11','2026-12-20','2026-12-21','privado@example.invalid','999999999'];
const xml=s=>String(s).replace(/&/g,'&amp;').replace(/</g,'&lt;');
const col=i=>String.fromCharCode(65+i);
const zip=new JSZip();zip.file('xl/workbook.xml','<workbook xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="NIMBI" r:id="rId1"/></sheets></workbook>');
zip.file('xl/_rels/workbook.xml.rels','<Relationships><Relationship Id="rId1" Target="worksheets/sheet1.xml"/></Relationships>');
zip.file('xl/worksheets/sheet1.xml','<worksheet><sheetData>'+[headers,row,[...row.slice(0,2),'1-9',...row.slice(3,15),'12',...row.slice(16)]].map((r,i)=>'<row r="'+(i+1)+'">'+r.map((v,j)=>'<c r="'+col(j)+(i+1)+'" t="inlineStr"><is><t>'+xml(v)+'</t></is></c>').join('')+'</row>').join('')+'</sheetData></worksheet>');
const bytes=await zip.generateAsync({type:'nodebuffer'});
let browser;
try{
 browser=await chromium.launch({headless:true,args:['--no-sandbox']});
 const page=await browser.newPage();let imported=false,previews=0,saves=0,prepared=0,errors=[],viewingRole='Dirección',supervisionActive=true,supervisedCase=null,supervisionEvents=[];
 const base={rut:'0-0',ck:'carreraqa',carrera:'Carrera QA',nombre:'Persona QA',periodo:'2026-05',corte:'2026-12-21',fuente:'conexion',riesgo:true,total:1,alertas:1,extra:{nunca:0,dias:7},detalle:[]};
 const link={...base,origen:'automatico',abierto:true,responsable:null,supervisor:'other-jc@example.invalid',clave_rut:'0-0'};
 const source={periodos:{conexion:'2026-05'},fuentes:[base],vinculos:[link],casos:[],csd_accesos:[],observaciones:[]};
 page.on('pageerror',e=>errors.push(e.message));await page.addInitScript(()=>sessionStorage.setItem('seguimiento_token','synthetic-session'));
 await page.route('**/*',async route=>{const u=route.request().url();if(u===url+'/config.js')return route.fulfill({contentType:'text/javascript',body:'export const SUPABASE_URL='+JSON.stringify(url)+'; export const ANON_KEY="synthetic";'});if(u.startsWith(url)&&!u.includes('/rest/v1/rpc/'))return route.continue();if(!u.startsWith(url+'/rest/v1/rpc/'))return route.abort();
 const {accion,datos}=route.request().postDataJSON();let result;
 if(u.endsWith('/seguimiento_academico')){if(accion==='inicio')result={role:viewingRole,email:'qa@example.invalid',periods:[],members:viewingRole==='Dirección'?[{email:'supervision@example.invalid',role:'Supervisión',active:supervisionActive,linked:true}]:[]};else if(accion==='alertas')result={items:[]};else if(accion==='equipo'){assert.equal(datos.role,'Supervisión');assert.equal(datos.email,'supervision@example.invalid');supervisionActive=datos.active;result=true;}}
 if(u.endsWith('/seguimiento_nimbi')){
 if(accion==='cartera')result=[{rut:'0-0',ck:'carreraqa'}];
 if(accion==='historial')result=imported?[{fecha:'2026-12-29T15:00:00Z',filas:1,nuevas:1,repetidas:0,revisiones:0,excluidas:0,antiguas:0,lotes:1}]:[];
 if(accion==='previsualizar'||accion==='importar'){assert.equal(datos.rows.length,1);assert.equal(datos.rows[0].id_gestion,'11');assert(!JSON.stringify(datos.rows).includes('privado@example.invalid'));assert(!JSON.stringify(datos.rows).includes('999999999'));if(accion==='previsualizar')previews++;else{assert.equal(datos.confirmado,true);saves++;imported=true;}result={filas:1,nuevas:1,repetidas:0,revisiones:0,excluidas:0,antiguas:0};}
 }
 if(u.endsWith('/seguimiento_contacto_inicial')){if(accion==='preparar'){assert.equal(datos.confirmado,true);prepared++;}result={estudiantes_elegibles:prepared?0:1,motivos_elegibles:prepared?0:1,notas:0,conexion:prepared?0:1,ent:0,sin_correo_verificado:prepared?1:0,enviados:0,preparados_ahora:prepared?1:0,transportador_habilitado:false};}
 if(u.endsWith('/seguimiento_integral')){
  if(['registrar','cerrar','reabrir'].includes(accion)){
   assert.equal(viewingRole,'Supervisión');assert.equal(datos.rut,'0-0');assert.equal(datos.ck,'carreraqa');assert(datos.causas.includes('conexion'));
   if(accion==='cerrar'){assert.equal(datos.confirmado,true);assert.equal(datos.motivo_cierre,'Gestión concluida');}
   const estado=accion==='cerrar'?'Cerrado':accion==='reabrir'?'Reabierto':'Seguimiento';
   supervisedCase={rut:'0-0',clave_carrera:'carreraqa',responsable:null,supervisor:'other-jc@example.invalid',periodo:'2026-05',cerrado:accion==='cerrar',evidencia:'No solicitada'};
   supervisionEvents.push({rut:'0-0',ck:'carreraqa',origen:'integral',periodo:'2026-05',id:datos.id,autor:'qa@example.invalid',fecha:'2026-12-30T03:00:00Z',canal:datos.canal,resultado:estado,nota:datos.nota,causas:datos.causas});result={id:datos.id};
  }else{
   result={...source,casos:supervisedCase?[supervisedCase]:[],nimbi:imported?[{rut:'0-0',ck:'carreraqa',estado:'Cerrado',ultima:'2026-12-21',cantidad:1,revisar:true}]:[],historial:accion==='ficha'&&imported?[{rut:'0-0',ck:'carreraqa',origen:'nimbi',periodo:'2026-05',id:'test-nimbi',autor:'Gestor QA',fecha:'2026-12-20T03:00:00Z',canal:'Email',resultado:'Cerrado',nota:'Gestión NIMBI sintética'},...supervisionEvents]:[]};
  }
 }
 if(u.endsWith('/seguimiento_estado_academico'))result={observacion:null,historial:[]};
 if(result===undefined){errors.push('RPC inesperada '+accion);return route.fulfill({status:500,body:'{}'});}return route.fulfill({status:200,contentType:'application/json',body:JSON.stringify(result)});});
 await page.goto(url+'/');await page.getByRole('heading',{name:'Cartera integral de estudiantes'}).waitFor();
 await page.getByRole('button',{name:'Carga NIMBI'}).click();await page.locator('#nimbi-file').setInputFiles({name:'reporte-qa.xlsx',mimeType:'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',buffer:bytes});
 await page.locator('#nimbi-preview').click();await page.getByText('Validación finalizada. Confirme para guardar las gestiones elegibles.').waitFor();assert.equal(previews,1);assert.equal(saves,0);
 page.once('dialog',d=>d.accept());await page.locator('#nimbi-save').click();await page.getByText('Importación registrada. Consulte la cartera y las fichas consolidadas.').waitFor();assert.equal(saves,1);
 await page.getByRole('button',{name:'Seguimiento',exact:true}).click();await page.getByRole('heading',{name:'Cartera integral de estudiantes'}).waitFor();assert.match(await page.locator('#int-list').innerText(),/Gestión NIMBI/);assert.match(await page.locator('#int-list').innerText(),/Cerrado en NIMBI · pendiente Escuela/);
 await page.getByRole('button',{name:'Preparar correo inicial'}).click();await page.getByRole('heading',{name:'Primer contacto institucional'}).waitFor();assert.equal(prepared,0);await page.getByRole('button',{name:'Confirmar preparación de la cola privada'}).click();await page.getByText('1 contactos preparados; ningún correo enviado. 1 esperan dirección corroborada.').waitFor();assert.equal(prepared,1);await page.locator('#int-contact-close').click();await page.locator('select[name=nimbi]').selectOption('revisar');assert.equal(await page.locator('[data-person]').count(),1);await page.locator('[data-person]').click();await page.getByRole('heading',{name:'Bitácora consolidada'}).waitFor();assert.match(await page.locator('#int-events').innerText(),/Gestión NIMBI sintética/);assert.equal(errors.length,0,errors.join('\n'));
 await page.getByRole('button',{name:'Equipo',exact:true}).click();await page.getByRole('heading',{name:'Equipo de seguimiento'}).waitFor();
 assert.match(await page.locator('#content').innerText(),/Supervisión/);await page.getByRole('button',{name:'Suspender acceso'}).click();await page.getByRole('button',{name:'Habilitar acceso'}).waitFor();assert.equal(supervisionActive,false);
 await page.getByRole('button',{name:'Habilitar acceso'}).click();await page.getByRole('button',{name:'Suspender acceso'}).waitFor();assert.equal(supervisionActive,true);
 viewingRole='Supervisión';await page.reload();await page.getByRole('heading',{name:'Cartera integral de estudiantes'}).waitFor();assert.match(await page.locator('#identity').innerText(),/Todas las carreras \(gestión\)/);
 assert.equal(await page.getByRole('button',{name:'Carga NIMBI'}).count(),0);assert.equal(await page.getByRole('button',{name:'Equipo',exact:true}).count(),0);assert.equal(await page.getByRole('button',{name:'Preparar correo inicial'}).count(),0);
 await page.locator('[data-person]').click();await page.getByRole('heading',{name:'Bitácora consolidada'}).waitFor();
 assert.match(await page.locator('#int-events').innerText(),/Gestión NIMBI sintética/);assert.equal(await page.locator('#int-observe,#int-print,#int-reopen-case').count(),0);assert.equal(await page.locator('#int-event,#int-close-case').count(),2);
 await page.locator('#int-event textarea[name=nota]').fill('Seguimiento transversal de prueba');await page.getByRole('button',{name:'Guardar intervención única'}).click();await page.getByText('Intervención registrada una sola vez.').waitFor();assert.equal(supervisionEvents.length,1);
 await page.locator('#int-close-case').click();await page.locator('#int-close-form textarea[name=nota]').fill('Cierre transversal de prueba');await page.locator('#int-close-form input[name=confirmado]').check();await page.getByRole('button',{name:'Confirmar cierre del caso'}).click();await page.getByText('Caso cerrado correctamente. El registro especial, si existe, continúa disponible.').waitFor();assert.equal(supervisedCase.cerrado,true);
 await page.locator('#int-reopen-case').click();await page.locator('#int-event textarea[name=nota]').fill('Reapertura transversal de prueba');await page.getByRole('button',{name:'Reabrir gestión integral'}).click();await page.getByText('Intervención registrada una sola vez.').waitFor();assert.equal(supervisedCase.cerrado,false);assert.equal(supervisionEvents.length,3);
 assert.equal(errors.length,0,errors.join('\n'));
 console.log('NIMBI y supervisión: carga, tablero, bitácora, suspensión, reactivación y gestión, cierre y reapertura transversal sin controles administrativos comprobadas.');
}finally{await browser?.close();server.close();}
