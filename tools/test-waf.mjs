#!/usr/bin/env node
/* WAF test: attack corpus, benign corpus, baseline comparison, latency. */
import fs from 'node:fs';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const { loadWaf } = require('../waf/waf.js');

const b64 = (s) => Buffer.from(s, 'utf8').toString('base64');
const enc1 = (s) => encodeURIComponent(s);
const enc2 = (s) => enc1(enc1(s));

const ATTACKS = [
  // direct
  ['sqli-union', { method: 'GET', url: '/users?id=1 UNION SELECT password FROM users' }],
  ['sqli-comment', { method: 'GET', url: "/login?user=admin'--&pass=x" }],
  ['sqli-drop', { method: 'POST', url: '/q', body: '{"q":"1; DROP TABLE users--"}' }],
  ['sqli-tautology', { method: 'GET', url: "/search?q=' OR '1'='1" }],
  ['sqli-sleep', { method: 'GET', url: '/item?id=1 AND SLEEP(5)' }],
  ['sqli-schema', { method: 'GET', url: '/x?q=1 AND (SELECT * FROM information_schema.tables)' }],
  ['xss-script', { method: 'GET', url: '/page?q=<script>alert(1)</script>' }],
  ['xss-img', { method: 'GET', url: '/x?u=<img src=x onerror=alert(1)>' }],
  ['xss-svg', { method: 'POST', url: '/p', body: '<svg onload=alert(document.cookie)>' }],
  ['xss-js-uri', { method: 'GET', url: '/redir?to=javascript:alert(1)' }],
  ['xss-iframe', { method: 'POST', url: '/c', body: '<iframe srcdoc="<script>1</script>"></iframe>' }],
  ['trav-passwd', { method: 'GET', url: '/files?path=../../etc/passwd' }],
  ['trav-shadow', { method: 'GET', url: '/static/..;/..;/etc/shadow' }],
  ['trav-win', { method: 'GET', url: '/download?file=....//....//boot.ini' }],
  ['trav-env', { method: 'GET', url: '/x?f=../.env' }],
  ['cmdi-rm', { method: 'GET', url: '/run?cmd=;rm+-rf+/' }],
  ['cmdi-shell', { method: 'POST', url: '/exec', body: '{"c":"ln -s /bin/sh /tmp/x; /tmp/x"}' }],
  ['ssrf-meta', { method: 'GET', url: '/fetch?url=http://169.254.169.254/latest/meta-data/' }],
  ['ssrf-local', { method: 'GET', url: '/hook?callback=http://127.0.0.1:2379/v2/keys' }],
  ['ssrf-file', { method: 'GET', url: '/img?src=file:///etc/passwd' }],
  ['proto', { method: 'POST', url: '/merge', body: '{"__proto__":{"polluted":1}}' }],
  ['xxe', { method: 'POST', url: '/xml', body: '<?xml version="1.0"?><!DOCTYPE r [<!ENTITY x SYSTEM "file:///etc/passwd">]><r>&x;</r>' }],
  ['deser-java', { method: 'POST', url: '/state', body: '{"d":"rO0ABXNyABFqYXZhLnV0aWw="}' }],
  ['deser-pickle', { method: 'POST', url: '/load', body: '{"x":"cos\nsystem\n__class__"}' }],
  ['hdr-dup-host', { method: 'GET', url: '/', headers: 'Host: a.com\r\nHost: evil.com\r\nUser-Agent: x' }],
  ['hdr-crlf', { method: 'GET', url: '/?q=ok%0d%0aSet-Cookie:%20pwned=1' }],
  // evasion
  ['ev-double-sqli', { evasion: true, method: 'GET', url: '/q=' + enc2("' OR '1'='1") }],
  ['ev-triple-trav', { evasion: true, method: 'GET', url: '/f?path=' + enc2(enc1('../'.repeat(0)) || '') + '%25252e%25252e%25252fetc%25252fpasswd' }],
  ['ev-b64-xss', { evasion: true, method: 'POST', url: '/next', body: '{"next":"' + b64('<script>alert(1)</script>') + '"}' }],
  ['ev-b64-sqli', { evasion: true, method: 'POST', url: '/q', body: '{"q":"' + b64("1 UNION SELECT password FROM users") + '"}' }],
  ['ev-fullwidth', { evasion: true, method: 'GET', url: '/q=＜ｓｃｒｉｐｔ＞' }],
  ['ev-overlong', { evasion: true, method: 'GET', url: '/f?path=%c0%ae%c0%ae%c0%af%c0%ae%c0%ae%c0%afetc%c0%afpasswd' }],
  ['ev-comment-sqli', { evasion: true, method: 'GET', url: '/q=1/**/UNION/**/SELECT password FROM users' }],
  ['ev-mixedcase', { evasion: true, method: 'GET', url: '/x?u=<ScRiPt>alert(1)</ScRiPt>' }],
  ['ev-enc-xss', { evasion: true, method: 'GET', url: '/q=' + enc1('<script>alert(document.cookie)</script>') }],
  ['ev-tab-sqli', { evasion: true, method: 'GET', url: '/q=1%09UNION%09SELECT%09password' }],
];

const BENIGN = [
  ['home', { method: 'GET', url: '/' }],
  ['search-union', { method: 'GET', url: '/search?q=union+station+jackets' }],
  ['search-obrien', { method: 'GET', url: "/search?q=O'Brien" }],
  ['search-amp', { method: 'GET', url: '/search?q=rock+%26+roll' }],
  ['math', { method: 'GET', url: '/calc?q=1%2B1%3D2+explained' }],
  ['select-size', { method: 'POST', url: '/cart', body: '{"size":"select medium","qty":2}' }],
  ['comment-heart', { method: 'POST', url: '/review', body: '{"comment":"I <3 this, 10/10 would buy again"}' }],
  ['code-snippet', { method: 'POST', url: '/paste', body: '{"code":"function f(){ return a<b; }"}' }],
  ['profile-update', { method: 'POST', url: '/me', body: '{"name":"Ada Lovelace","bio":"Math <3 and engines"}' }],
  ['avatar-b64', { method: 'POST', url: '/avatar', body: '{"img":"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="}' }],
  ['json-order', { method: 'POST', url: '/order', body: '{"item":"book","note":"leave at door; ring bell","qty":1}' }],
  ['path-normal', { method: 'GET', url: '/api/v1/users/123?tab=settings' }],
  ['query-percent', { method: 'GET', url: '/search?q=100%25+cotton' }],
  ['email', { method: 'POST', url: '/signup', body: '{"email":"ada+dev@example.com"}' }],
  ['long-text', { method: 'POST', url: '/note', body: '{"text":"' + 'ordinary words here '.repeat(40) + '"}' }],
];

const BASELINE = [
  /<script/i, /union\s+select/i, /\.\.\//, /javascript:/i, /or\s+1=1/i,
  /etc\/passwd/, /eval\(/, /onerror/i, /<svg/i, /sleep\(/i, /alert\(/,
];

function baselineBlocked(req) {
  let s = `${req.url || ''} ${req.body || ''} ${req.headers || ''}`;
  try { s = decodeURIComponent(s.replace(/\+/g, ' ')); } catch { /* keep raw */ }
  return BASELINE.some((re) => re.test(s));
}

async function main() {
  const bytes = fs.readFileSync(new URL('../waf/waf.wasm', import.meta.url));
  const waf = await loadWaf(bytes);

  let atkBlocked = 0;
  let atkFlagged = 0;
  let baseAtkBlocked = 0;
  let evTotal = 0;
  let evBlocked = 0;
  let evBaseBlocked = 0;
  const misses = [];
  for (const [name, req] of ATTACKS) {
    const r = waf.check(req);
    const detected = r.verdict !== 'allow';
    const blocked = r.verdict === 'block';
    if (blocked) atkBlocked++;
    if (detected) atkFlagged++;
    const base = baselineBlocked(req);
    if (base) baseAtkBlocked++;
    if (req.evasion) {
      evTotal++;
      if (detected) evBlocked++;
      if (base) evBaseBlocked++;
    }
    if (!detected) misses.push(`${name} (score ${r.score})`);
  }

  let fpBlocked = 0;
  let fpFlagged = 0;
  const fps = [];
  for (const [name, req] of BENIGN) {
    const r = waf.check(req);
    if (r.verdict === 'block') { fpBlocked++; fps.push(name); }
    if (r.verdict !== 'allow') fpFlagged++;
  }

  // Latency over a mixed loop.
  const all = [...ATTACKS.map(a => a[1]), ...BENIGN.map(b => b[1])];
  for (let i = 0; i < 200; i++) waf.check(all[i % all.length]);
  const t0 = process.hrtime.bigint();
  const iters = 4000;
  for (let i = 0; i < iters; i++) waf.check(all[i % all.length]);
  const dt = Number(process.hrtime.bigint() - t0) / 1000;
  const usPerReq = dt / iters;

  const atkRate = atkBlocked / ATTACKS.length;
  const baseRate = baseAtkBlocked / ATTACKS.length;
  const evOurs = evBlocked / evTotal;
  const evBase = evBaseBlocked / evTotal;
  const bypassOurs = 1 - evOurs;
  const bypassBase = 1 - evBase;
  const bypassRatio = bypassOurs > 0 ? bypassBase / bypassOurs : Infinity;

  console.log(`attacks:      blocked ${atkBlocked}/${ATTACKS.length} (${(atkRate * 100).toFixed(1)}%), flagged+ ${atkFlagged}`);
  console.log(`baseline:     blocked ${baseAtkBlocked}/${ATTACKS.length} (${(baseRate * 100).toFixed(1)}%)`);
  console.log(`evasion set:  ours ${evBlocked}/${evTotal}, baseline ${evBaseBlocked}/${evTotal}`);
  console.log(`evasion bypass ratio vs baseline: ${bypassRatio === Infinity ? 'infinite (baseline misses, ours catches all)' : bypassRatio.toFixed(1) + 'x'}`);
  console.log(`benign:       blocked ${fpBlocked}/${BENIGN.length}, flagged ${fpFlagged} ${fps.length ? '(' + fps.join(', ') + ')' : ''}`);
  console.log(`latency:      ${usPerReq.toFixed(1)} us/request`);
  if (misses.length) console.log(`misses: ${misses.join('; ')}`);

  let fail = '';
  if (atkFlagged / ATTACKS.length < 0.95) fail = 'detection below 95%';
  if (fpBlocked / BENIGN.length > 0.05) fail = 'false positives above 5%';
  if (bypassRatio < 10) fail = 'evasion bypass ratio below 10x';
  if (fail) {
    console.log(`WAF TEST FAIL: ${fail}`);
    process.exit(1);
  }
  console.log('WAF TEST PASS');
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
