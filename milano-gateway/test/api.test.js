'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');
const crypto = require('node:crypto');
const { createApi, sha256 } = require('../src/core/api');
const { lanAddresses } = require('../src/core/net');
const { setup, sub, msg, T0 } = require('./helpers');

const VERSION = require('../package.json').version;
const TOKEN = crypto.randomBytes(32).toString('base64url');

function req(host, port, method, path, body, token = TOKEN) {
  return new Promise((resolve, reject) => {
    const data = body === undefined ? null : Buffer.from(JSON.stringify(body));
    const r = http.request({ host, port, method, path, headers: { ...(token ? { Authorization: `Bearer ${token}` } : {}), ...(data ? { 'Content-Type': 'application/json', 'Content-Length': data.length } : {}) } }, (res) => {
      const chunks = [];
      res.on('data', (c) => chunks.push(c));
      res.on('end', () => {
        const t = Buffer.concat(chunks).toString('utf8');
        resolve({ status: res.statusCode, body: t ? JSON.parse(t) : null, headers: res.headers });
      });
    });
    r.on('error', reject);
    if (data) r.write(data);
    r.end();
  });
}

async function boot(opts = {}) {
  const env = setup(opts);
  let wa = { state: 'connected', since: new Date(T0).toISOString(), account: '9647700000000' };
  const logs = [];
  const api = createApi({
    engine: env.engine, whatsapp: () => wa, tokenHash: () => sha256(TOKEN).toString('hex'), version: VERSION,
    capabilities: () => ['messages', 'cancel', 'cancel_by', 'pause', 'sync_subscribers', 'sync_rules', 'sync_templates', 'dry_run', 'retry', 'delivery_receipts', 'read_receipts'],
    log: (l, m) => logs.push(`${l} ${m}`),
  });
  const server = http.createServer((q, s) => api(q, s));
  await new Promise((r) => server.listen(0, '0.0.0.0', r));
  return { ...env, server, port: server.address().port, setWa: (s) => { wa = { ...wa, state: s }; }, logs };
}

test('المصادقة: بدون مفتاح أو مفتاح خاطئ → 401 auth_invalid بالشكل الموحّد، والمفتاح ما ينكتب بالسجل', async () => {
  const g = await boot();
  const a = await req('127.0.0.1', g.port, 'GET', '/api/v1/status', undefined, null);
  assert.equal(a.status, 401);
  assert.deepEqual(a.body, { error: { code: 'auth_invalid', message: 'invalid token' } });
  const b = await req('127.0.0.1', g.port, 'GET', '/api/v1/status', undefined, 'wrong-token-123');
  assert.equal(b.status, 401);
  assert.ok(!g.logs.join('\n').includes('wrong-token-123'));
  assert.ok(!g.logs.join('\n').includes(TOKEN));
  const h = await req('127.0.0.1', g.port, 'GET', '/health', undefined, null);
  assert.equal(h.status, 200);
  assert.equal(h.body.ok, true);
  g.server.close();
});

test('GET /status بنفس حقول العقد', async () => {
  const g = await boot();
  const r = await req('127.0.0.1', g.port, 'GET', '/api/v1/status');
  assert.equal(r.status, 200);
  const s = r.body;
  assert.equal(s.server.name, 'MILANO Connect Gateway');
  assert.equal(s.server.version, VERSION);
  assert.ok(s.server.time);
  assert.equal(s.whatsapp.state, 'connected');
  for (const k of ['paused', 'reason', 'dryRun']) assert.ok(k in s.sending);
  for (const k of ['scheduled', 'queued', 'held', 'sending', 'sent', 'delivered', 'read', 'failed', 'cancelled', 'simulated', 'unknown']) assert.equal(typeof s.queue[k], 'number', k);
  for (const k of ['lastSyncAt', 'sourceUpdatedAt', 'maxStalenessMinutes', 'subscribers', 'watermark']) assert.ok(k in s.sync, k);
  assert.equal(s.limits.quietHours.tz, 'Asia/Baghdad');
  assert.equal(s.limits.quietHours.start, '22:00');
  for (const c of ['messages', 'cancel_by', 'sync_subscribers']) assert.ok(s.capabilities.includes(c), c);
  assert.ok('lastActivityAt' in s);
  assert.equal(r.headers['cache-control'], 'no-store');
  g.server.close();
});

test('كل نقاط العقد عبر HTTP (localhost)', async () => {
  const g = await boot();
  const P = (path, body) => req('127.0.0.1', g.port, 'POST', path, body);
  let r = await P('/api/v1/sync/subscribers', { batchId: 'b1', changes: [sub('p_1', 1, T0 - 1000)] });
  assert.equal(r.status, 200); assert.equal(r.body.accepted[0].revision, 1); assert.match(r.body.watermark, /^w_\d+$/);
  r = await P('/api/v1/messages', { messages: [msg('debtReminder:p_1:w1')] });
  assert.equal(r.status, 200); const id = r.body.results[0].id;
  assert.equal(r.body.results[0].result, 'created');
  r = await P('/api/v1/messages', { messages: [msg('debtReminder:p_1:w1', { text: 'غير' })] });
  assert.equal(r.status, 409); assert.equal(r.body.error.code, 'idempotency_conflict');
  r = await P('/api/v1/messages', { messages: [msg('bad', { phone: 'x' })] });
  assert.equal(r.status, 422); assert.equal(r.body.error.code, 'invalid_request');
  r = await req('127.0.0.1', g.port, 'GET', '/api/v1/messages?limit=200');
  assert.equal(r.status, 200); assert.equal(r.body.items[0].id, id); assert.match(r.body.nextCursor, /^c_\d+$/);
  r = await req('127.0.0.1', g.port, 'GET', `/api/v1/messages?since=${r.body.nextCursor}`);
  assert.equal(r.body.items.length, 0);
  r = await req('127.0.0.1', g.port, 'GET', `/api/v1/messages/${id}`);
  assert.equal(r.body.text, msg('x').text.replace('x', 'debtReminder:p_1:w1')); assert.equal(r.body.phone, '9647700000001');
  r = await req('127.0.0.1', g.port, 'GET', '/api/v1/messages/msg_nope');
  assert.equal(r.status, 404); assert.equal(r.body.error.code, 'not_found');
  r = await P(`/api/v1/messages/${id}/retry`, {});
  assert.equal(r.status, 409); assert.equal(r.body.error.code, 'not_retryable');
  r = await P('/api/v1/control/pause', { reason: 'emergency_stop' });
  assert.deepEqual(r.body, { paused: true });
  r = await P('/api/v1/messages', { messages: [msg('k9')] });
  assert.equal(r.status, 423); assert.equal(r.body.error.code, 'sending_paused');
  r = await P('/api/v1/messages/cancel-by', { requestId: 'cancel:pay:1', subscriberId: 'p_1', eventTypes: ['debtReminder'], reason: 'paid' });
  assert.deepEqual(r.body, { requestId: 'cancel:pay:1', cancelled: 1, result: 'applied' });
  r = await P(`/api/v1/messages/${id}/cancel`, {});
  assert.equal(r.status, 409); assert.equal(r.body.error.code, 'not_cancellable');
  r = await P('/api/v1/control/resume', {});
  assert.deepEqual(r.body, { paused: false });
  r = await P('/api/v1/control/dry-run', { enabled: true });
  assert.deepEqual(r.body, { dryRun: true });
  r = await P('/api/v1/control/dry-run', { enabled: 'yes' });
  assert.equal(r.status, 422);
  await P('/api/v1/control/dry-run', { enabled: false });
  r = await req('127.0.0.1', g.port, 'PUT', '/api/v1/sync/templates', { baseVersion: 0, items: [{ id: 'tpl_1' }] });
  assert.deepEqual(r.body, { version: 1 });
  r = await req('127.0.0.1', g.port, 'PUT', '/api/v1/sync/templates', { baseVersion: 0, items: [] });
  assert.equal(r.status, 409); assert.equal(r.body.error.code, 'version_conflict');
  r = await req('127.0.0.1', g.port, 'GET', '/api/v1/sync/templates');
  assert.equal(r.body.version, 1);
  g.setWa('qr_required');
  r = await P('/api/v1/messages', { messages: [msg('k10')] });
  assert.equal(r.status, 503); assert.equal(r.body.error.code, 'whatsapp_unavailable');
  r = await req('127.0.0.1', g.port, 'POST', '/api/v1/messages', undefined);
  assert.equal(r.status, 400);
  g.server.close();
});

test('JSON تالف → 400 invalid_request', async () => {
  const g = await boot();
  const r = await new Promise((resolve) => {
    const q = http.request({ host: '127.0.0.1', port: g.port, method: 'POST', path: '/api/v1/messages', headers: { Authorization: `Bearer ${TOKEN}` } }, (res) => {
      let t = ''; res.on('data', (c) => { t += c; }); res.on('end', () => resolve({ status: res.statusCode, body: JSON.parse(t) }));
    });
    q.end('{bad json');
  });
  assert.equal(r.status, 400); assert.equal(r.body.error.code, 'invalid_request');
  g.server.close();
});

test('يشتغل على عنوان الشبكة المحلية (LAN) مو بس 127.0.0.1', async (t) => {
  const lan = lanAddresses().filter((x) => !x.tailscale);
  if (!lan.length) { t.skip('ماكو شبكة محلية بهذا الجهاز'); return; }
  const g = await boot();
  const r = await req(lan[0].address, g.port, 'GET', '/api/v1/status');
  assert.equal(r.status, 200);
  assert.equal(r.body.server.name, 'MILANO Connect Gateway');
  g.server.close();
});

test('حماية التخمين: بعد 20 محاولة خاطئة يقفل العنوان مؤقتاً', async () => {
  const g = await boot();
  for (let i = 0; i < 20; i += 1) await req('127.0.0.1', g.port, 'GET', '/api/v1/status', undefined, `bad${i}`);
  const r = await req('127.0.0.1', g.port, 'GET', '/api/v1/status');
  assert.equal(r.status, 403);
  g.server.close();
});

test('all operation events are accepted once via the installed Gateway contract', async () => {
  const g = await boot();
  try {
    const P = (path, body) => req('127.0.0.1', g.port, 'POST', path, body);
    const synced = await P('/api/v1/sync/subscribers', {
      batchId: 'operations', changes: [sub('p_1', 1, T0 - 1000)]
    });
    assert.equal(synced.status, 200);
    const events = [
      'activation', 'renewal', 'extension', 'debtAdded', 'debtPartial',
      'debtPaid', 'archivedDebtPaid', 'serviceSuspended', 'serviceResumed'
    ];
    const body = { messages: events.map(eventType => {
      const eventId = `${eventType}:p_1:operation`;
      const requiresPortalData = ['activation', 'renewal', 'extension', 'serviceSuspended', 'serviceResumed'].includes(eventType);
      return msg(eventId, { eventType, eventId, ruleId: eventType, requiresPortalData });
    }) };
    const first = await P('/api/v1/messages', body);
    assert.equal(first.status, 200, JSON.stringify(first.body));
    assert.equal(first.body.results.length, events.length);
    assert.ok(first.body.results.every(result => result.result === 'created'));
    const retry = await P('/api/v1/messages', body);
    assert.equal(retry.status, 200);
    assert.ok(retry.body.results.every(result => result.result === 'duplicate'));
    assert.deepEqual(retry.body.results.map(r => r.id), first.body.results.map(r => r.id));
  } finally {
    g.server.close();
  }
});
