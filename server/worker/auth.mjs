// Google validates customer ID tokens. Backend credentials never reach Flutter.
export class CheckoutAuthError extends Error {}
const serviceTokens = new Map();
function authConfig(env) {
  const project=env.FIREBASE_PROJECT_ID,key=env.FIREBASE_WEB_API_KEY;
  if(!/^[a-z][a-z0-9-]{4,62}$/.test(project??'')||typeof key!=='string'||!key)throw new Error('Authentication is not configured');
  return {project,key};
}
export async function verifyCustomerToken(token,env,fetcher=fetch) {
  const {project,key}=authConfig(env);
  if(typeof token!=='string'||token.length>16000)throw new CheckoutAuthError();
  const parts=token.split('.');if(parts.length!==3||parts.some(part=>!part||!/^[A-Za-z0-9_-]+$/.test(part)))throw new CheckoutAuthError();
  let claims;try{claims=JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(parts[1].replaceAll('-','+').replaceAll('_','/')),x=>x.charCodeAt(0))));}catch(_){throw new CheckoutAuthError();}
  const now=Math.floor(Date.now()/1000);
  if(claims.aud!==project||claims.iss!==`https://securetoken.google.com/${project}`||typeof claims.sub!=='string'||!claims.sub||claims.sub.length>128||claims.sub.includes('/')||!Number.isFinite(claims.exp)||claims.exp<=now||!Number.isFinite(claims.iat)||claims.iat>now+60||!Number.isFinite(claims.auth_time)||claims.auth_time>now+60)throw new CheckoutAuthError();
  // This lookup validates the signature/project/token server-side; decoding alone never authorizes a request.
  const response=await fetcher(`https://identitytoolkit.googleapis.com/v1/accounts:lookup?key=${encodeURIComponent(key)}`,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({idToken:token}),signal:AbortSignal.timeout(10000)});
  if(!response.ok){if(response.status>=500||response.status===429)throw new Error('Identity provider unavailable');throw new CheckoutAuthError();}
  const body=await response.json(),user=body.users?.[0];
  if(body.users?.length!==1||user.localId!==claims.sub||user.disabled===true||user.emailVerified!==true||claims.email_verified!==true||!/^\d+$/.test(String(user.validSince??''))||claims.auth_time<Number(user.validSince))throw new CheckoutAuthError();
  return {uid:user.localId,email_verified:true,email:user.email};
}
export async function checkoutServiceToken(env,fetcher=fetch) {
  const {project,key}=authConfig(env);
  const refresh=env.CHECKOUT_SERVICE_REFRESH_TOKEN;
  if(typeof refresh==='string'&&refresh.length>=32){
    const cacheKey=project+':refresh:'+refresh,existing=serviceTokens.get(cacheKey);
    if(existing&&existing.until>Date.now()+60000)return existing.token;
    const response=await fetcher('https://securetoken.googleapis.com/v1/token?key='+encodeURIComponent(key),{
      method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},
      body:new URLSearchParams({grant_type:'refresh_token',refresh_token:refresh}).toString(),signal:AbortSignal.timeout(10000)});
    if(!response.ok)throw new Error('Checkout service unavailable');
    const result=await response.json();
    if(typeof result.id_token!=='string'||!result.id_token||!Number.isFinite(Number(result.expires_in)))throw new Error('Invalid service authentication');
    serviceTokens.clear();serviceTokens.set(cacheKey,{token:result.id_token,until:Date.now()+Math.min(Number(result.expires_in),3600)*1000});return result.id_token;
  }
  const email=env.CHECKOUT_SERVICE_EMAIL,password=env.CHECKOUT_SERVICE_PASSWORD;
  if(typeof email!=='string'||typeof password!=='string'||password.length<32)throw new Error('Checkout service is not configured');
  const cacheKey=`${project}:${email}:${password}`;
  const existing=serviceTokens.get(cacheKey);
  if(existing&&existing.until>Date.now()+60000)return existing.token;
  const response=await fetcher(`https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=${encodeURIComponent(key)}`,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({email,password,returnSecureToken:true}),signal:AbortSignal.timeout(10000)});
  if(!response.ok)throw new Error('Checkout service unavailable');
  const result=await response.json();
  if(typeof result.idToken!=='string'||!result.idToken||!Number.isFinite(Number(result.expiresIn)))throw new Error('Invalid service authentication');
  serviceTokens.clear();serviceTokens.set(cacheKey,{token:result.idToken,until:Date.now()+Math.min(Number(result.expiresIn),3600)*1000});return result.idToken;
}
