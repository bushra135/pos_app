'use strict';
const {createHash}=require('node:crypto');
const {Timestamp,FieldValue}=require('firebase-admin/firestore');
const {createCheckoutCore,CheckoutError}=require('./checkout_core.cjs');

// Node and edge transports share the same authoritative checkout transaction.
function createCheckout(db,{seals}={}){
 return createCheckoutCore(db,{
  Timestamp,FieldValue,seals,
  hash:value=>createHash('sha256').update(value).digest('hex'),
 });
}
module.exports={createCheckout,CheckoutError};
