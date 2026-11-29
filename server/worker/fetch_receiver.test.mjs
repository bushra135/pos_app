import {test} from 'node:test';
import assert from 'node:assert/strict';
import {RestFirestore} from './firestore-rest.mjs';
test('Firestore transport does not receive the database instance as its receiver',async()=>{
 let called=false;
 async function transport(){assert.equal(this,undefined);called=true;return Response.json({ok:true});}
 const db=new RestFirestore({project:'demo-shoppad-security',token:async()=> 'test-token',fetcher:transport});
 assert.deepEqual(await db.request(':batchGet',{}),{ok:true});assert.equal(called,true);
});