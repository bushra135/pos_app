# Trusted checkout server

Production Flutter uses `TrustedSaleGateway` to call the Cloudflare Worker at `https://shoppad-checkout.shoppad-pos.workers.dev/checkout` (the owner's own Cloudflare account, free plan; deploy from `server/worker` with `npx wrangler deploy`, configuration in `server/worker/wrangler.toml`). The earlier host `https://shoppad-secure-checkout.genuinebread.chatgpt.site/checkout` is kept running as a rollback option. The static app is published at `https://shoppad-f3d43.web.app`; Firebase Hosting does not execute server code. The corresponding restrictive Firestore rules are deployed.

## Active implementation and retained reference server

- `checkout_core.cjs` is the canonical validation and transaction logic.
- `worker/handler.mjs`, `worker/auth.mjs` and `worker/firestore-rest.mjs` implement the deployed Worker transport, Firebase token verification and conditional atomic REST writes. `worker/build.mjs` generates `worker/checkout-core.mjs` from the canonical core.
- Runtime authentication secrets stay in the hosting secret store. The limited checkout-service identity is protected infrastructure, never a test account to clean up. Both the fixed app origin and the existing preview origin are explicitly allowed.
- `index.cjs`, `checkout.cjs` and `receipt_seals.cjs` retain the Node/Firebase Admin reference implementation used by emulator and compatibility tests. The Node setup instructions below describe that alternative, not the deployed Worker configuration.
- Production checkout has no insecure direct-client-write fallback. Preserve the coordinated app, backend and restrictive-rules configuration.

## Server setup (requires an authorized hosting environment)

1. `npm ci --prefix server --ignore-scripts`
2. Configure `GCLOUD_PROJECT=shoppad-f3d43`, `NODE_ENV=production`, `PORT`, and `SHOPPAD_ALLOWED_ORIGINS` (comma-separated exact frontend origins, including the current preview URL).
3. Provide server-side Application Default Credentials. Prefer workload identity where supported; otherwise use a host secret store for the credential file. Never copy privileged credentials, CLI login files or service-account JSON into Flutter, Hosting assets, Git, screenshots or chat. Grant only Firestore data access and the Auth user-read permission needed for revoked/disabled-token checking. Do not use an administrative personal login as a deployed server credential.
4. Run `npm start --prefix server` behind HTTPS. The only operation is `POST /checkout`. Requires a Firebase ID token in the Authorization bearer header and JSON content.
5. Build Flutter with `--dart-define=SHOPPAD_CHECKOUT_URL=https://YOUR_AUTHORIZED_HOST/checkout`. This URL is public configuration, not a secret.
6. Verify Auth, CORS, checkout, retry, stock, VAT and owner/cashier behavior on that host. Then coordinate publishing the restrictive rules and matching app/server. Never leave an insecure client-write fallback active.

## Security behavior

- Firebase SDK verifies the token and checks revocation/disabled Auth users. The transaction independently checks current store membership, active status and actual store owner.
- Every product line is checked against authoritative store data; unit prices, stock, totals, tax and correction audit are server-derived.
- Unknown items are detected anywhere in the list. Only one standalone, owner-authorized shared-reference item is allowed; no permanent product is created.
- The receipt and stock are one atomic transaction, including carts of 100 distinct products. Stable intent digests make concurrent retries idempotent. Matching legacy confirmed receipts are not deducted again.
- Existing manual discounts remain permitted up to the subtotal, as in the original cashier interface. Owner bundle offers are validated separately. The actual receipt identifies the discount; a client cannot disguise it as a lower unit price. Changing discount permissions would be a separate product policy decision.
- Stock shortage correction remains supported because the existing checkout explicitly allows sales of physical items that exceed the recorded count. Corrections are computed and audited by the server, never copied from client-supplied audit data.
- Private cost snapshots are read from owner-only cost data for owner sales only; a cashier cannot inject private costs.
- Owner product edits, restock permissions, refunds and backups retain their existing privileges. The owner is a trusted administrator of their own store, not an adversary excluded from changing their own data.
- JSON requests are bounded to 512 KiB; origins are exact, replies are not cached, and internal SDK errors are not returned to clients. Configure host-level abuse/rate protection before public activation. CORS is not authentication.

## Local verification

Use a demo project only. Tests assert the dedicated local ports and will not run against production:

- Firestore: `127.0.0.1:9184`, project `demo-shoppad-security`.
- Authentication: `127.0.0.1:9197`.
- `node --test --test-concurrency=1 server/test/*.test.cjs`

Run within Firebase `emulators:exec` with Auth and Firestore configured. The isolated local config used for this task is `.security-audit/trusted-server-emulator.json`. The separate Firestore client-denial suite remains `test/security/firestore_rules.test.cjs` (set its emulator port explicitly).

## Remaining boundaries

This prevents the two reproduced client-write bypasses after coordinated activation. It does not prove cash or bank payment actually occurred, make a malicious device trustworthy, provide end-to-end encryption, encrypt existing IndexedDB/Sembast queues, or guarantee there are no undiscovered flaws. Device encryption needs a key/unlock/recovery policy and a tested migration that never loses pending receipts. App Check and host-level rate controls require deployment configuration; neither replaces the financial checks above.

## Digital receipt seals in the Node reference implementation

This optional signing workflow belongs to the retained Node reference implementation and its tests. The deployed Worker does not expose `/verify` or issue these signatures; ordinary app exports do not pass a verified seal. Do not describe this as an active production feature.

The Node server signs confirmed receipts with Ed25519. Configure `SHOPPAD_RECEIPT_KEY_ID` and `SHOPPAD_RECEIPT_KEY_FILE` through the host secret store. Generate the production key on the authorized host, never in Flutter or public Hosting assets. Startup refuses missing signing configuration; tests use ephemeral in-memory keys only. Retain old **public** keys in `SHOPPAD_RECEIPT_PUBLIC_KEYS_JSON` when rotating so old receipts remain verifiable. Back up the private key only in a protected administrative secret store.

`GET /verify?token=...` shows a bilingual receipt verification page; `POST /verify` verifies the token for the authenticated app's receipt rendering. Neither route returns buyer details, cashier IDs, store codes, costs or the signing key. The signed digest covers invoice/customer/cashier/line details; a per-receipt nonce kept in the protected Firestore record blinds that digest against guessing private fields from the public token. The verifier checks both signature and the authoritative saved receipt. Verification responses are not cached, scripts/frames are blocked, and the page uses no external assets or analytics. Configure the host access logs to redact verification query tokens.

The app only shows the verification action after server verification. PDF export uses the canonical saved receipt and adds its QR seal. Pending, legacy unsigned or unverifiable receipts retain ordinary printing without an authenticity claim. No decorative mark is used as proof. A valid QR can be copied: the verifier must compare the displayed reference, amount, merchant and date with the paper; the same valid receipt can be reprinted and this does not prove a second payment. This is a ShopPad cryptographic seal, not a legally qualified governmental signature or proof of bank settlement.
