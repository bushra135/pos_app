// Minimal Firestore REST transaction adapter. No privileged SDK is bundled.
export class RestTimestamp {
  constructor(value) { this.value = new Date(value); }
  toDate() { return new Date(this.value); }
  static fromDate(value) { return new RestTimestamp(value); }
}
const serverTimestamp = Symbol('server timestamp');
export const restValues = {
  Timestamp: RestTimestamp,
  FieldValue: {serverTimestamp: () => serverTimestamp},
};
function encodeValue(value, path, transforms) {
  if (value === serverTimestamp) { transforms.push({fieldPath:path,setToServerValue:'REQUEST_TIME'}); return undefined; }
  if (value === null) return {nullValue:null};
  if (value instanceof RestTimestamp || value instanceof Date) return {timestampValue:(value instanceof RestTimestamp ? value.toDate() : value).toISOString()};
  if (typeof value === 'string') return {stringValue:value};
  if (typeof value === 'boolean') return {booleanValue:value};
  if (typeof value === 'number' && Number.isFinite(value)) return Number.isSafeInteger(value) ? {integerValue:String(value)} : {doubleValue:value};
  if (Array.isArray(value)) return {arrayValue:{values:value.map((item,index)=>encodeValue(item,`${path}.${index}`,transforms))}};
  if (value && typeof value === 'object') return {mapValue:{fields:encodeFields(value,path,transforms)}};
  throw new TypeError('Unsupported Firestore value');
}
function encodeFields(data, parent, transforms) {
  const fields = Object.create(null);
  for (const [key,value] of Object.entries(data)) {
    if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(key)) throw new TypeError('Invalid field name');
    const encoded=encodeValue(value,parent ? `${parent}.${key}` : key,transforms);
    if (encoded !== undefined) fields[key]=encoded;
  }
  return fields;
}
function decodeValue(value) {
  if ('stringValue' in value) return value.stringValue;
  if ('booleanValue' in value) return value.booleanValue;
  if ('integerValue' in value) { const n=Number(value.integerValue); if(!Number.isSafeInteger(n))throw new TypeError('Invalid integer');return n; }
  if ('doubleValue' in value) return value.doubleValue;
  if ('timestampValue' in value) return new RestTimestamp(value.timestampValue);
  if ('nullValue' in value) return null;
  if ('arrayValue' in value) return (value.arrayValue.values??[]).map(decodeValue);
  if ('mapValue' in value) return decodeFields(value.mapValue.fields??{});
  throw new TypeError('Unsupported Firestore response');
}
function decodeFields(fields) { return Object.fromEntries(Object.entries(fields).map(([key,value])=>[key,decodeValue(value)])); }
// Product/profile photographs are deliberately excluded from transaction reads.
const checkoutFields=['uid','role','storeCode','isActive','status','fullName','ownerUid','storeName','vatRegistered','vatNumber','storeAddress','sharedPriceSales','sharedPriceMax','requestDigest','id','cashierUid','type','createdAt','paymentMethod','items','discountAmount','offerDiscount','vatRate','total','correctStockShortages','invoiceNumber','invoiceKind','buyerName','buyerAddress','buyerVatNumber','name','barcode','price','stock','quantity','offerActive','offerWithId','offerWithName','offerPercent','cost','contributedBy'];
export class RestFirestore {
  constructor({project,token,fetcher=fetch,endpoint='https://firestore.googleapis.com'}) {
    if(!/^[a-z][a-z0-9-]{4,62}$/.test(project))throw new Error('Invalid project');
    this.project=project;this.token=token;this.fetcher=(...args)=>fetcher(...args);
    this.name=`projects/${project}/databases/(default)/documents`;
    this.endpoint=endpoint;this.base=`${endpoint}/v1/${this.name}`;
  }
  collection(collection) {
    if(!/^[A-Za-z][A-Za-z0-9]*$/.test(collection))throw new Error('Invalid collection');
    return {doc:id=>{
      if(typeof id!=='string'||!id||id.includes('/')||id==='.'||id==='..')throw new Error('Invalid document ID');
      return {id,path:`${collection}/${id}`,name:`${this.name}/${collection}/${id}`};
    }};
  }
  async request(operation,body) {
    const response=await this.fetcher(this.base+operation,{method:'POST',headers:{Authorization:`Bearer ${await this.token()}`,'Content-Type':'application/json'},body:JSON.stringify(body),signal:AbortSignal.timeout(12000)});
    const data=await response.json();
    if(!response.ok){const error=new Error('Firestore request failed');error.status=(Array.isArray(data)?data[0]?.error:data.error)?.status;throw error;}
    return data;
  }
  // Firebase client identities use optimistic transactions: every read version
  // is checked in the same atomic commit, including permissions and store policy.
  async runTransaction(action) {
    for(let attempt=0;attempt<5;attempt++) {
      const writes=[],reads=new Map(),written=new Set();
      const conflict=()=>{const e=new Error('Concurrent document change');e.status='ABORTED';throw e;};
      const precondition=found=>found ? {updateTime:found.updateTime} : {exists:false};
      const getAll=async(...refs)=>{
        if(writes.length)throw new Error('Transaction reads must precede writes');
        const rows=await this.request(':batchGet',{documents:refs.map(ref=>ref.name),mask:{fieldPaths:checkoutFields}});
        if(!Array.isArray(rows))throw new Error('Invalid batch response');
        const documents=new Map(rows.map(row=>[row.found?.name??row.missing,row.found]));
        return refs.map(ref=>{
          if(!documents.has(ref.name))throw new Error('Incomplete batch response');
          const found=documents.get(ref.name);
          if(found&&!found.updateTime)throw new Error('Missing document version');
          if(reads.has(ref.name)&&reads.get(ref.name)?.updateTime!==found?.updateTime)conflict();
          reads.set(ref.name,found);
          const data=found ? decodeFields(found.fields??{}) : undefined;
          return {id:ref.id,exists:!!found,data:()=>data};
        });
      };
      const write=(ref,data,create)=>{
        if(!reads.has(ref.name)||written.has(ref.name))throw new Error('Write must have one prior read');
        const found=reads.get(ref.name);
        if(create&&found||!create&&!found)conflict();
        const transforms=[],fields=encodeFields(data,'',transforms);
        writes.push({update:{name:ref.name,fields},currentDocument:precondition(found),...(!create?{updateMask:{fieldPaths:Object.keys(data)}}:{}),...(transforms.length?{updateTransforms:transforms}:{})});
        written.add(ref.name);
      };
      try {
        const result=await action({getAll,get:async ref=>(await getAll(ref))[0],create:(ref,data)=>write(ref,data,true),update:(ref,data)=>write(ref,data,false)});
        // Verify read-only profile, membership, policy, and replay documents too.
        const verify=[...reads].filter(([name])=>!written.has(name)).map(([name,found])=>({verify:name,currentDocument:precondition(found)}));
        await this.request(':commit',{writes:[...writes,...verify]});return result;
      } catch(error) {
        if(['ABORTED','FAILED_PRECONDITION','ALREADY_EXISTS'].includes(error.status)&&attempt<4)continue;
        // A simultaneous receipt create can be denied by immutable-history rules
        // before the create precondition is reported. Retry only if a read version
        // really changed; an ordinary permission failure is never bypassed.
        if(error.status==='PERMISSION_DENIED'&&attempt<4&&reads.size){
          let changed=false;
          try{
            const rows=await this.request(':batchGet',{documents:[...reads.keys()],mask:{fieldPaths:['uid']}});
            if(Array.isArray(rows)){
              const current=new Map(rows.map(row=>[row.found?.name??row.missing,row.found]));
              changed=[...reads].some(([name,found])=>current.has(name)&&current.get(name)?.updateTime!==found?.updateTime);
            }
          }catch(_){}
          if(changed)continue;
        }
        throw error;
      }
    }
  }
}
