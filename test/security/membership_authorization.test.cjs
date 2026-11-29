'use strict';
const {test,beforeEach}=require('node:test');
const assert=require('node:assert/strict');
const port=process.env.SHOPPAD_EMULATOR_PORT;
assert.equal(port,'9184','Use only the dedicated demo emulator');
const root='http://127.0.0.1:9184/v1/projects/demo-shoppad-security/databases/(default)/documents';
const code='MEMBERSHIP_QA',uid='membership-cashier',owner='membership-owner';
function token(user){const enc=x=>Buffer.from(JSON.stringify(x)).toString('base64url');return enc({alg:'none',typ:'JWT'})+'.'+enc({iss:'https://securetoken.google.com/demo-shoppad-security',aud:'demo-shoppad-security',sub:user,user_id:user,iat:Math.floor(Date.now()/1000),exp:Math.floor(Date.now()/1000)+3600,email:user+'@test.invalid',email_verified:true,firebase:{sign_in_provider:'password',identities:{}}})+'.';}
function value(v){if(typeof v==='boolean')return {booleanValue:v};if(typeof v==='number')return {integerValue:String(v)};return {stringValue:v};}
async function call(path,user,{method='GET',data,mask=false}={}){
 const query=mask?'?'+Object.keys(data).map(k=>'updateMask.fieldPaths='+k).join('&'):'';
 const response=await fetch(root+'/'+path+query,{method,headers:{'Content-Type':'application/json',Authorization:'Bearer '+(user==='ADMIN'?'owner':token(user))},body:data?JSON.stringify({fields:Object.fromEntries(Object.entries(data).map(([k,v])=>[k,value(v)]))}):undefined});
 return response.status;
}
async function put(path,data){assert.equal(await call(path,'ADMIN',{method:'PATCH',data}),200);}
async function membership(extra={}){await put('memberships/'+code+'_'+uid,{storeCode:code,storeName:'QA',uid,email:uid+'@test.invalid',fullName:'QA Cashier',role:'cashier',status:'active',canEditProducts:true,canAdjustStock:true,...extra});}
beforeEach(async()=>{
 await put('users/'+owner,{uid:owner,role:'owner',storeCode:code,isActive:true,status:'active'});
 await put('stores/'+code,{storeCode:code,ownerUid:owner,storeName:'QA'});
 await put('users/'+uid,{uid,role:'cashier',storeCode:code,isActive:true,status:'active',canEditProducts:true,canAdjustStock:true});
 await put('products/membership-product',{storeCode:code,name:'QA Pen',price:2,stock:3,barcode:'12345678'});
 await membership();
});
for(const status of ['removed','disabled'])test('membership '+status+' denies store access even with a stale active user profile',async()=>{
 await membership({status});
 assert.equal(await call('products/membership-product',uid),403);
 assert.equal(await call('stores/'+code,uid),403);
 assert.equal(await call('users/'+uid,uid),200,'Personal profile remains accessible');
});
test('revoked membership edit permission overrides stale copied profile flags',async()=>{
 await membership({canEditProducts:false});
 assert.equal(await call('products/membership-product',uid,{method:'PATCH',data:{price:1},mask:true}),403);
 assert.equal(await call('products/membership-product',uid),200,'Active membership still permits reading');
});
test('active membership allows granted edit and cannot access another store',async()=>{
 assert.equal(await call('products/membership-product',uid,{method:'PATCH',data:{price:3},mask:true}),200);
 await put('products/membership-foreign',{storeCode:'OTHER_QA',name:'Private',price:2,stock:3});
 assert.equal(await call('products/membership-foreign',uid),403);
});

test('setup dismissal is persistent, owner-only, and cannot change protected store fields',async()=>{
 const path='stores/'+code;
 assert.equal(await call(path,uid,{method:'PATCH',data:{setupDismissed:true},mask:true}),403);
 await put('users/other-setup-owner',{uid:'other-setup-owner',role:'owner',storeCode:'OTHER_SETUP',isActive:true,status:'active'});
 assert.equal(await call(path,'other-setup-owner',{method:'PATCH',data:{setupDismissed:true},mask:true}),403);
 assert.equal(await call(path,owner,{method:'PATCH',data:{setupDismissed:'true'},mask:true}),403);
 assert.equal(await call(path,owner,{method:'PATCH',data:{setupDismissed:true,ownerUid:uid},mask:true}),403);
 assert.equal(await call(path,owner,{method:'PATCH',data:{setupDismissed:true},mask:true}),200);
 const r=await fetch(root+'/'+path,{headers:{Authorization:'Bearer '+token(owner)}});
 assert.equal((await r.json()).fields.setupDismissed.booleanValue,true);
});