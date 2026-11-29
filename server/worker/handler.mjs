import {createCheckoutCore,CheckoutError} from './checkout-core.mjs';
import {RestFirestore,restValues} from './firestore-rest.mjs';
import {verifyCustomerToken,checkoutServiceToken,CheckoutAuthError} from './auth.mjs';
async function checkoutJson(request) {
  if(!/^application\/json(?:;|$)/i.test(request.headers.get('Content-Type')??''))return null;
  const reader=request.body?.getReader();if(!reader)throw new SyntaxError();
  let size=0;const chunks=[];
  while(true){const item=await reader.read();if(item.done)break;size+=item.value.length;if(size>512*1024){await reader.cancel();throw new RangeError();}chunks.push(item.value);}
  const bytes=new Uint8Array(size);let offset=0;for(const chunk of chunks){bytes.set(chunk,offset);offset+=chunk.length;}
  return JSON.parse(new TextDecoder().decode(bytes));
}
async function checkoutHash(value) {return [...new Uint8Array(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(value)))].map(x=>x.toString(16).padStart(2,'0')).join('');}
export function createCheckoutWorker({verify=verifyCustomerToken,dbFactory,fetcher=fetch}={}) {
  return {async fetch(request,env) {
    const url=new URL(request.url),origin=request.headers.get('Origin');
    if(url.pathname==='/'&&request.method==='GET')return Response.json({service:'ShopPad secure checkout',version:'optimistic-final-20261129',authentication:'Firebase ID token required'},{headers:{'Cache-Control':'no-store','X-Content-Type-Options':'nosniff'}});
    const allowed=(env.SHOPPAD_ALLOWED_ORIGINS??'').split(',').map(x=>x.trim()).filter(Boolean);
    const headers={'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store','X-Content-Type-Options':'nosniff','Vary':'Origin'};
    const send=(status,body)=>new Response(JSON.stringify(body),{status,headers});
    if(!allowed.length)return send(503,{error:'unavailable'});
    if(origin&&!allowed.includes(origin))return send(403,{error:'forbidden'});
    if(origin)headers['Access-Control-Allow-Origin']=origin;
    if(url.pathname!=='/checkout'||url.search)return send(404,{error:'not-found'});
    if(request.method==='OPTIONS')return new Response(null,{status:204,headers:{...headers,'Access-Control-Allow-Methods':'POST, OPTIONS','Access-Control-Allow-Headers':'Authorization, Content-Type'}});
    if(request.method!=='POST')return send(405,{error:'method-not-allowed'});
    if(!/^application\/json(?:;|$)/i.test(request.headers.get('Content-Type')??''))return send(415,{error:'unsupported-media-type'});
    const bearer=/^Bearer (\S+)$/.exec(request.headers.get('Authorization')??'');if(!bearer)return send(401,{error:'unauthorized'});
    try {
      const identity=await verify(bearer[1],env,fetcher);
      const body=await checkoutJson(request);
      const db=dbFactory?dbFactory(env):new RestFirestore({project:env.FIREBASE_PROJECT_ID,token:()=>checkoutServiceToken(env,fetcher),fetcher});
      const checkout=createCheckoutCore(db,{...restValues,hash:checkoutHash});
      return send(200,await checkout(body,identity));
    }catch(error){
      if(error instanceof CheckoutAuthError)return send(401,{error:'unauthorized'});
      if(error instanceof RangeError)return send(413,{error:'request-too-large'});
      if(error instanceof SyntaxError)return send(400,{error:'invalid-json'});
      if(error instanceof CheckoutError)return send({unauthorized:401,forbidden:403,conflict:409}[error.code]??400,{error:error.code,message:error.message});
      console.error(JSON.stringify({event:'checkout_unavailable',code:error.status??error.name??'Error',reason:['Firestore request failed','Checkout service unavailable','Authentication is not configured','Checkout service is not configured','Identity provider unavailable','Invalid service authentication','Invalid batch response','Incomplete batch response','Missing document version','Unsupported Firestore value','Unsupported Firestore response','Transaction reads must precede writes','Write must have one prior read'].includes(error.message)?error.message:'internal-runtime-error'}));
      return send(503,{error:'unavailable'});
    }
  }};
}
export default createCheckoutWorker();
