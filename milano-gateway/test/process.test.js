'use strict';
// اختبارات على مستوى العملية: خادم حقيقي (src/server/index.js) يشتغل كعملية منفصلة ويتقتل فجأة (محاكاة انقطاع الكهرباء).
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const http = require('node:http');
const crypto = require('node:crypto');
const { fork } = require('node:child_process');
const { tmpDir, sub, msg, iso } = require('./helpers');

const TOKEN = crypto.randomBytes(24).toString('base64url');
const SERVER = path.join(__dirname, '..', 'src', 'server', 'index.js');
let portSeq = 18765 + Math.floor(Math.random() * 500);

function start(dir, { port, env = {} } = {}) {
  return new Promise((resolve, reject) => {
    const child = fork(SERVER, [], {
      env: { ...process.env, MILANO_FAKE_PROVIDER: '1', MILANO_FAKE_SENT_LOG: path.join(dir, 'sent.log'), ...env },
      stdio: ['ignore', 'ignore', 'pipe', 'ipc'],
      execArgv: ['--no-warnings'],
    });
    let n = 0; const pending = new Map();
    child.on('message', (m) => {
      if (m && m.type === 'reply' && pending.has(m.id)) { const p = pending.get(m.id); pending.delete(m.id); m.ok ? p.res(m.result) : p.rej(new Error(m.error)); }
    });
    const cmd = (c, args) => new Promise((res, rej) => { n += 1; pending.set(n, { res, rej }); child.send({ cmd: c, id: n, args }); });
    const keyHex = crypto.createHash('sha256').update(TOKEN).digest('hex');
    cmd('init', { dataDir: dir, tokenHash: keyHex, backupKey: crypto.randomBytes(32).toString('hex'), port, host: '127.0.0.1', fakeProvider: true })
      .then(() => resolve({ child, cmd, port })).catch(reject);
  });
}

function call(port, method, p, body) {
  return new Promise((resolve, reject) => {
    const data = body ? Buffer.from(JSON.stringify(body)) : null;
    const r = http.request({ host: '127.0.0.1', port, method, path: p, headers: { Authorization: `Bearer ${TOKEN}`, ...(data ? { 'Content-Type': 'application/json' } : {}) } }, (res) => {
      let t = ''; res.on('data', (c) => { t += c; }); res.on('end', () => resolve({ status: res.statusCode, body: t ? JSON.parse(t) : null }));
    });
    r.on('error', reject); if (data) r.write(data); r.end();
  });
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
async function waitFor(fn, ms = 8000) {
  const end = Date.now() + ms;
  while (Date.now() < end) { const v = await fn(); if (v) return v; await sleep(100); }
  throw new Error('timeout');
}
function sentLog(dir) {
  try { return fs.readFileSync(path.join(dir, 'sent.log'), 'utf8').trim().split('\n').filter(Boolean).map((l) => JSON.parse(l)); } catch (_) { return []; }
}

test('خادم كعملية: تعطل مفاجئ أثناء الإرسال → unknown بعد الإقلاع، وما تنعاد، والطابور الباقي يكمل', async () => {
  const dir = tmpDir('proc');
  const port = portSeq++;
  const now = Date.now();
  let s = await start(dir, { port, env: { MILANO_FAKE_DELAY_MS: '3000' } });
  await s.cmd('settings.set', { realSendingEnabled: true, quiet: { enabled: false, startMinutes: 1320, endMinutes: 540 } });
  await call(port, 'POST', '/api/v1/sync/subscribers', { batchId: 'b1', changes: [sub('p_1', 1, now - 1000)] });
  const mk = (k) => msg(k, { scheduledAt: iso(now), expiresAt: iso(now + 3600000), sourceUpdatedAt: iso(now - 1000) }, now);
  const r = await call(port, 'POST', '/api/v1/messages', { messages: [mk('k1'), mk('k2')] });
  assert.equal(r.status, 200);
  const [id1, id2] = r.body.results.map((x) => x.id);
  await waitFor(async () => (await call(port, 'GET', `/api/v1/messages/${id1}`)).body.status === 'sending');
  s.child.kill('SIGKILL'); // «انقطاع كهرباء»
  await sleep(300);
  s = await start(dir, { port, env: { MILANO_FAKE_DELAY_MS: '0' } });
  const m1 = (await call(port, 'GET', `/api/v1/messages/${id1}`)).body;
  assert.equal(m1.status, 'unknown');
  await waitFor(async () => (await call(port, 'GET', `/api/v1/messages/${id2}`)).body.status === 'sent');
  const rr = await call(port, 'POST', `/api/v1/messages/${id1}/retry`, {});
  assert.equal(rr.status, 409);
  await sleep(2500);
  const log = sentLog(dir);
  assert.equal(log.filter((x) => x.text.includes('k1')).length, 0, 'k1 ما انرسلت من جديد');
  assert.equal(log.filter((x) => x.text.includes('k2')).length, 1, 'k2 انرسلت مرة وحدة بالضبط');
  await s.cmd('shutdown');
});

test('الإيقاف الطارئ والطابور يبقون بعد إعادة تشغيل العملية', async () => {
  const dir = tmpDir('proc2');
  const port = portSeq++;
  const now = Date.now();
  let s = await start(dir, { port });
  await s.cmd('settings.set', { realSendingEnabled: true, quiet: { enabled: false, startMinutes: 1320, endMinutes: 540 } });
  await call(port, 'POST', '/api/v1/sync/subscribers', { batchId: 'b1', changes: [sub('p_1', 1, now - 1000)] });
  await call(port, 'POST', '/api/v1/control/pause', { reason: 'emergency_stop' });
  s.child.kill('SIGKILL');
  await sleep(300);
  s = await start(dir, { port });
  const st = (await call(port, 'GET', '/api/v1/status')).body;
  assert.equal(st.sending.paused, true);
  assert.equal(st.sending.reason, 'emergency_stop');
  assert.equal(st.sync.subscribers, 1);
  const r = await call(port, 'POST', '/api/v1/messages', { messages: [msg('k1', { scheduledAt: iso(now), expiresAt: iso(now + 3600000), sourceUpdatedAt: iso(now) }, now)] });
  assert.equal(r.status, 423);
  await s.cmd('shutdown');
});

test('رئيسي + احتياطي: الاحتياطي ما يقبل رسائل ولا يرسل (لا إرسال مزدوج)', async () => {
  const d1 = tmpDir('pri'); const d2 = tmpDir('bak');
  const p1 = portSeq++; const p2 = portSeq++;
  const now = Date.now();
  const a = await start(d1, { port: p1 }); const b = await start(d2, { port: p2 });
  for (const s of [a, b]) await s.cmd('settings.set', { realSendingEnabled: true, quiet: { enabled: false, startMinutes: 1320, endMinutes: 540 } });
  await b.cmd('settings.set', { role: 'backup' });
  const m = msg('debtReminder:p_1:w9', { scheduledAt: iso(now), expiresAt: iso(now + 3600000), sourceUpdatedAt: iso(now - 1000) }, now);
  for (const p of [p1, p2]) await call(p, 'POST', '/api/v1/sync/subscribers', { batchId: 'b1', changes: [sub('p_1', 1, now - 1000)] });
  const ra = await call(p1, 'POST', '/api/v1/messages', { messages: [m] });
  const rb = await call(p2, 'POST', '/api/v1/messages', { messages: [m] });
  assert.equal(ra.status, 200);
  assert.equal(rb.status, 423);
  const sb = (await call(p2, 'GET', '/api/v1/status')).body;
  assert.equal(sb.server.role, 'backup');
  assert.equal(sb.sending.paused, true);
  await waitFor(async () => (await call(p1, 'GET', `/api/v1/messages/${ra.body.results[0].id}`)).body.status === 'sent');
  await sleep(2500);
  assert.equal(sentLog(d1).length + sentLog(d2).length, 1, 'انرسلت مرة وحدة بس');
  await a.cmd('shutdown'); await b.cmd('shutdown');
});

test('تعارض المنفذ: نسخة ثانية تكشف إن المنفذ مشغول وتبلّغ بالسبب', async () => {
  const d1 = tmpDir('pc1'); const d2 = tmpDir('pc2');
  const port = portSeq++;
  const a = await start(d1, { port });
  const b = await start(d2, { port });
  const st = await b.cmd('state');
  assert.equal(st.net.listening, false);
  assert.equal(st.net.bindError, 'EADDRINUSE');
  await waitFor(async () => ((await b.cmd('state')).net.diag || []).some((x) => x.code === 'port_in_use'));
  await a.cmd('shutdown'); await b.cmd('shutdown');
});
