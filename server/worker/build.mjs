import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
const root=path.dirname(fileURLToPath(import.meta.url));
const source=fs.readFileSync(path.join(root,'../checkout_core.cjs'),'utf8').replace("'use strict';",'').replace('module.exports={createCheckoutCore,CheckoutError};','export {createCheckoutCore,CheckoutError};');
fs.writeFileSync(path.join(root,'checkout-core.mjs'),source);
console.log('Portable checkout core generated from canonical server source');
