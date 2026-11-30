import {test,before,beforeEach,after} from 'node:test';
import assert from 'node:assert/strict';
import {createRequire} from 'node:module';
import {RestFirestore,RestTimestamp,restValues} from './firestore-rest.mjs';
import {createCheckoutWorker} from './handler.mjs';
import {verifyCustomerToken,checkoutServiceToken} from './auth.mjs';
const require=createRequire(import.meta.url),{initializeApp,deleteApp}=require('firebase-admin/app'),{getAuth}=require('firebase-admin/auth'),{getFirestore}=require('firebase-admin/firestore');
assert.equal(process.env.FIRESTORE_EMULATOR_HOST,'127.0.0.1:9184');assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST,'127.0.0.1:9197');
const project='demo-shoppad-security',app=initializeApp({projectId:project},'worker-rest-tests'),admin=getFirestore(app),auth=getAuth(app);
const env={FIREBASE_PROJECT_ID:project,FIREBASE_WEB_API_KEY:'fake-api-key',CHECKOUT_SERVICE_EMAIL:'worker-service@example.invalid',CHECKOUT_SERVICE_PASSWORD:'WorkerTest!Password-Only-In-Emulator-2026',SHOPPAD_ALLOWED_ORIGINS:'https://shop.example'};
const googleEmulator=(url,options)=>{const parsed=new URL(url);assert.equal(parsed.hostname,'identitytoolkit.googleapis.com');return fetch('http://127.0.0.1:9197/identitytoolkit.googleapis.com'+parsed.pathname+parsed.search,options);};
let customerToken;
// Only the isolated test transport uses the SDK's explicit emulator verification.
// Production keeps verifyCustomerToken and never accepts unsigned emulator tokens.
const worker=createCheckoutWorker({verify:token=>auth.verifyIdToken(token,true),fetcher:googleEmulator,dbFactory:()=>new RestFirestore({project,token:()=>checkoutServiceToken(env,googleEmulator),endpoint:'http://127.0.0.1:9184'})});
function sale(id,extra={}){return {id,storeCode:'WORKER',cashierUid:'worker-cashier',paymentMethod:'Cash',createdAt:new Date().toISOString(),items:[{productId:'worker-pen',barcode:'123',name:'Pen',price:2,quantity:1}],total:2,vatRate:0,...extra};}
const send=input=>worker.fetch(new Request('https://backend.example/checkout',{method:'POST',headers:{Origin:'https://shop.example','Content-Type':'application/json',Authorization:'Bearer '+customerToken},body:JSON.stringify(input)}),env);
before(async()=>{
 for(const [uid,email] of [['worker-service',env.CHECKOUT_SERVICE_EMAIL],['worker-cashier','worker-cashier@example.invalid']]){await auth.createUser({uid,email,password:env.CHECKOUT_SERVICE_PASSWORD,emailVerified:true}).catch(error=>{if(error.code!=='auth/uid-already-exists')throw error;});}
 await auth.setCustomUserClaims('worker-service',{checkoutService:true});
 const r=await googleEmulator('https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=fake-api-key',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({email:'worker-cashier@example.invalid',password:env.CHECKOUT_SERVICE_PASSWORD,returnSecureToken:true})});const body=await r.json();assert.ok(body.idToken);customerToken=body.idToken;
 await admin.doc('system/checkoutService').set({uid:'worker-service',enabled:true});
});
beforeEach(async()=>{await Promise.all([admin.doc('users/worker-cashier').set({uid:'worker-cashier',role:'cashier',storeCode:'WORKER',status:'active',isActive:true,fullName:'Cashier'}),admin.doc('stores/WORKER').set({ownerUid:'worker-owner',storeName:'Worker test',vatRegistered:false}),admin.doc('products/worker-pen').set({storeCode:'WORKER',name:'Pen',barcode:'123',price:2,stock:50,quantity:50}),admin.doc('memberships/WORKER_worker-cashier').set({uid:'worker-cashier',storeCode:'WORKER',status:'active'})]);});
after(()=>deleteApp(app));
async function absent(id){assert.equal((await admin.doc('sales/'+id).get()).exists,false);assert.equal((await admin.doc('products/worker-pen').get()).data().stock,50);}
test('real Auth emulator SDK verification validates the integration-test caller',async()=>{const identity=await auth.verifyIdToken(customerToken,true);assert.equal(identity.uid,'worker-cashier');});
test('production token verification rejects unsigned emulator tokens even in tests',async()=>{await assert.rejects(()=>verifyCustomerToken(customerToken,env,googleEmulator));});
test('REST service identity confirms a normal sale atomically under restrictive rules',async()=>{const r=await send(sale('worker-normal'));assert.equal(r.status,200,await r.text());const s=(await admin.doc('sales/worker-normal').get()).data();assert.equal(s.total,2);assert.equal(s.cashierName,'Cashier');assert.ok(s.syncedAt.toDate());assert.equal((await admin.doc('products/worker-pen').get()).data().stock,49);});
test('underpriced requests are refused with no receipt or stock change',async()=>{const r=await send(sale('worker-underprice',{items:[{productId:'worker-pen',barcode:'123',name:'Pen',price:0.01,quantity:1}],total:0.01}));assert.equal(r.status,409,await r.text());await absent('worker-underprice');});
test('hidden unknown lines anywhere in a cart are rejected',async()=>{const input=sale('worker-hidden');input.items.push({productId:'unknown_WORKER_12345678',barcode:'12345678',name:'Hidden',price:0.01,quantity:1});input.total=2.01;assert.equal((await send(input)).status,409);await absent(input.id);});
test('identical retries do not deduct stock twice and changed replay is rejected',async()=>{const input=sale('worker-retry');assert.equal((await send(input)).status,200);assert.equal((await send(input)).status,200);assert.equal((await send({...input,total:1})).status,409);assert.equal((await admin.doc('products/worker-pen').get()).data().stock,49);});
test('concurrent identical requests confirm one receipt and deduct once',async()=>{const input=sale('worker-concurrent');const responses=await Promise.all([send(input),send(input)]);for(const r of responses)assert.equal(r.status,200,await r.text());assert.equal((await admin.doc('products/worker-pen').get()).data().stock,49);});
for(const status of ['removed','disabled'])test('authoritative '+status+' membership rejects a stale active profile',async()=>{await admin.doc('memberships/WORKER_worker-cashier').update({status});assert.equal((await send(sale('worker-'+status))).status,403);await absent('worker-'+status);});
test('foreign-store products cannot be sold',async()=>{await admin.doc('products/worker-pen').update({storeCode:'OTHER'});assert.equal((await send(sale('worker-foreign'))).status,409);await absent('worker-foreign');});
test('a cart with 100 distinct products remains supported with image fields excluded',async()=>{const items=[];const batch=admin.batch();for(let i=0;i<100;i++){const productId='worker-many-'+i;batch.set(admin.doc('products/'+productId),{storeCode:'WORKER',name:'Item '+i,barcode:'barcode-'+i,price:0.02,stock:5,image:'data:image/png;base64,'+'x'.repeat(20000)});items.push({productId,barcode:'barcode-'+i,name:'Item '+i,price:0.02,quantity:1});}await batch.commit();const r=await send(sale('worker-many',{items,total:2}));assert.equal(r.status,200,await r.text());for(const doc of await admin.getAll(...items.map(x=>admin.doc('products/'+x.productId))))assert.equal(doc.data().stock,4);});
test('stock shortage corrections remain audited rather than inventing inventory',async()=>{await admin.doc('products/worker-pen').update({stock:0,quantity:0});const r=await send(sale('worker-correction',{correctStockShortages:true}));assert.equal(r.status,200,await r.text());const s=(await admin.doc('sales/worker-correction').get()).data();assert.equal(s.stockCorrectionUnits,1);assert.ok((await admin.doc('products/worker-pen').get()).data().lastStockCorrection.recordedAt.toDate());});
test('a second service account listed in uids confirms sales; an unlisted one cannot',async()=>{
 const make=async(uid,email)=>{await auth.createUser({uid,email,password:env.CHECKOUT_SERVICE_PASSWORD,emailVerified:true}).catch(error=>{if(error.code!=='auth/uid-already-exists')throw error;});await auth.setCustomUserClaims(uid,{checkoutService:true});};
 await make('worker-service-new','worker-service-new@example.invalid');await make('worker-service-rogue','worker-service-rogue@example.invalid');
 const workerFor=email=>{const e={...env,CHECKOUT_SERVICE_EMAIL:email};return input=>createCheckoutWorker({verify:token=>auth.verifyIdToken(token,true),fetcher:googleEmulator,dbFactory:()=>new RestFirestore({project,token:()=>checkoutServiceToken(e,googleEmulator),endpoint:'http://127.0.0.1:9184'})}).fetch(new Request('https://backend.example/checkout',{method:'POST',headers:{Origin:'https://shop.example','Content-Type':'application/json',Authorization:'Bearer '+customerToken},body:JSON.stringify(input)}),e);};
 await admin.doc('system/checkoutService').update({uids:['worker-service-new']});
 try{
  const rogue=await workerFor('worker-service-rogue@example.invalid')(sale('worker-rogue'));assert.equal(rogue.status,503);await absent('worker-rogue');
  const listed=await workerFor('worker-service-new@example.invalid')(sale('worker-second-host'));assert.equal(listed.status,200,await listed.text());
  assert.equal((await admin.doc('sales/worker-second-host').get()).data().total,2);
  const primary=await send(sale('worker-primary-still'));assert.equal(primary.status,200,await primary.text());
 }finally{await admin.doc('system/checkoutService').set({uid:'worker-service',enabled:true});}
});
test('disabling the dedicated service blocks financial writes',async()=>{await admin.doc('system/checkoutService').update({enabled:false});try{const r=await send(sale('worker-service-disabled'));assert.equal(r.status,503);await absent('worker-service-disabled');}finally{await admin.doc('system/checkoutService').update({enabled:true});}});

async function servicePatch(path,data){const response=await fetch('http://127.0.0.1:9184/v1/projects/demo-shoppad-security/databases/(default)/documents/'+path+'?'+Object.keys(data).map(key=>'updateMask.fieldPaths='+key).join('&'),{method:'PATCH',headers:{Authorization:'Bearer '+await checkoutServiceToken(env,googleEmulator),'Content-Type':'application/json'},body:JSON.stringify({fields:data})});return response.status;}
for(const [name,path,data] of [
 ['product price','products/worker-pen',{price:{doubleValue:0.01}}],
 ['store ownership','stores/WORKER',{ownerUid:{stringValue:'worker-service'}}],
 ['employee permissions','users/worker-cashier',{canEditProducts:{booleanValue:true}}],
 ['its own permissions profile','users/worker-service',{uid:{stringValue:'worker-service'},email:{stringValue:env.CHECKOUT_SERVICE_EMAIL},fullName:{stringValue:'Service'},role:{stringValue:'cashier'},storeCode:{stringValue:''},status:{stringValue:'unassigned'},isActive:{booleanValue:false}}],
 ['service control','system/checkoutService',{enabled:{booleanValue:false}}],
 ['stock without a new receipt','products/worker-pen',{stock:{integerValue:'49'},quantity:{integerValue:'49'},lastSaleId:{stringValue:'no-such-receipt'}}]
])test('dedicated service cannot modify '+name,async()=>{assert.equal(await servicePatch(path,data),403);});
test('dedicated service cannot rewrite old financial history',async()=>{await admin.doc('sales/worker-immutable').set({storeCode:'WORKER',cashierUid:'worker-cashier',total:2,status:'completed'});assert.equal(await servicePatch('sales/worker-immutable',{total:{doubleValue:0.01}}),403);});
test('owner-authorized shared reference sale uses the exact shared price without inventory',async()=>{await admin.doc('stores/WORKER').update({sharedPriceSales:true,sharedPriceMax:1});await admin.doc('catalog/12345678').set({name:'Chips',price:0.2,contributedBy:'store'});const input=sale('worker-shared',{items:[{productId:'unknown_WORKER_12345678',barcode:'12345678',name:'Chips',price:0.2,quantity:2}],total:0.4});const response=await send(input);assert.equal(response.status,200,await response.text());assert.equal((await admin.doc('products/unknown_WORKER_12345678').get()).exists,false);assert.equal((await admin.doc('sales/worker-shared').get()).data().total,0.4);});
test('a shared reference price cannot be overridden by the cashier',async()=>{await admin.doc('stores/WORKER').update({sharedPriceSales:true,sharedPriceMax:1});await admin.doc('catalog/12345678').set({name:'Chips',price:0.2,contributedBy:'store'});const input=sale('worker-shared-fake',{items:[{productId:'unknown_WORKER_12345678',barcode:'12345678',name:'Chips',price:0.01,quantity:2}],total:0.02});assert.equal((await send(input)).status,409);assert.equal((await admin.doc('sales/worker-shared-fake').get()).exists,false);});

for(const target of ['membership','price'])test('optimistic commit rechecks a concurrent '+target+' change before confirming',async()=>{
 let changed=false;
 const guardedFetch=async(url,options)=>{
  if(url.endsWith(':commit')&&!changed){changed=true;await (target==='membership'?admin.doc('memberships/WORKER_worker-cashier').update({status:'disabled'}):admin.doc('products/worker-pen').update({price:3}));}
  return fetch(url,options);
 };
 const guarded=createCheckoutWorker({verify:token=>auth.verifyIdToken(token,true),dbFactory:()=>new RestFirestore({project,token:()=>checkoutServiceToken(env,googleEmulator),endpoint:'http://127.0.0.1:9184',fetcher:guardedFetch})});
 const input=sale('worker-concurrent-'+target);
 const r=await guarded.fetch(new Request('https://backend.example/checkout',{method:'POST',headers:{Origin:'https://shop.example','Content-Type':'application/json',Authorization:'Bearer '+customerToken},body:JSON.stringify(input)}),env);
 assert.equal(changed,true);assert.equal(r.status,target==='membership'?403:409,await r.text());await absent(input.id);
});