#!/usr/bin/env node
// Minimal App Store Connect API client (no dependencies).
//   ASC_KEY_ID=… ASC_ISSUER_ID=… ASC_KEY_PATH=AuthKey.p8 node scripts/asc.js METHOD PATH [json-body]
//   node scripts/asc.js profile-content "<profile name>" > out.mobileprovision   (base64-decoded profile)
const crypto = require('crypto'), fs = require('fs'), https = require('https');
const { ASC_KEY_ID, ASC_ISSUER_ID } = process.env;
const keyPath = process.env.ASC_KEY_PATH || `${process.env.HOME}/private_keys/AuthKey_${ASC_KEY_ID}.p8`;
function token() {
  const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
  const now = Math.floor(Date.now() / 1000);
  const data = b64({ alg: 'ES256', kid: ASC_KEY_ID, typ: 'JWT' }) + '.' +
    b64({ iss: ASC_ISSUER_ID, iat: now, exp: now + 900, aud: 'appstoreconnect-v1' });
  const sig = crypto.sign('sha256', Buffer.from(data), { key: fs.readFileSync(keyPath), dsaEncoding: 'ieee-p1363' });
  return data + '.' + sig.toString('base64url');
}
function call(method, path, body) {
  return new Promise((resolve, reject) => {
    const req = https.request({ host: 'api.appstoreconnect.apple.com', path: path.startsWith('/') ? path : '/' + path, method,
      headers: { Authorization: 'Bearer ' + token(), 'Content-Type': 'application/json' } }, (res) => {
      let d = ''; res.on('data', (c) => (d += c)); res.on('end', () => resolve({ status: res.statusCode, body: d }));
    });
    req.on('error', reject); if (body) req.write(body); req.end();
  });
}
(async () => {
  const [cmd, a, b] = process.argv.slice(2);
  if (cmd === 'profile-content') {
    const r = await call('GET', `/v1/profiles?filter[name]=${encodeURIComponent(a)}&fields[profiles]=profileContent,name,profileState&limit=5`);
    const p = JSON.parse(r.body).data?.find((x) => x.attributes.name === a && x.attributes.profileState === 'ACTIVE');
    if (!p) { console.error('profile not found/active:', a, r.status); process.exit(1); }
    process.stdout.write(Buffer.from(p.attributes.profileContent, 'base64'));
    return;
  }
  const r = await call(cmd, a, b);
  console.log(r.status); console.log(r.body);
  if (r.status >= 400) process.exit(1);
})();
