'use strict';
/**
 * فحص ذاتي للنسخة المثبّتة (يُستعمل بالـ CI على ويندوز): يشغّل الخادم الحقيقي بعملية Electron منفصلة
 * بمزوّد تجربة (ما يرسل لأي أحد)، ويفحص: SQLite المدمج، DPAPI، الاستماع على localhost و LAN،
 * المصادقة، نقاط العقد، مكتبة واتساب ويب ومتصفح Edge، وجدار الحماية.
 */
const { app, utilityProcess, safeStorage } = require('electron');
const path = require('node:path');
const fs = require('node:fs');
const os = require('node:os');
const http = require('node:http');
const crypto = require('node:crypto');

function req(host, port, method, p, body, token) {
  return new Promise((resolve) => {
    const data = body ? Buffer.from(JSON.stringify(body)) : null;
    const r = http.request({ host, port, method, path: p, timeout: 8000, headers: { ...(token ? { Authorization: `Bearer ${token}` } : {}), ...(data ? { 'Content-Type': 'application/json' } : {}) } }, (res) => {
      let t = ''; res.on('data', (c) => { t += c; }); res.on('end', () => { let b = null; try { b = JSON.parse(t); } catch (_) { b = t; } resolve({ status: res.statusCode, body: b }); });
    });
    r.on('error', (e) => resolve({ status: 0, error: e.code || e.message }));
    r.on('timeout', () => { r.destroy(); resolve({ status: 0, error: 'timeout' }); });
    if (data) r.write(data); r.end();
  });
}

async function run(outFile) {
  await app.whenReady();
  const res = { startedAt: new Date().toISOString(), version: require('../../package.json').version, electron: process.versions.electron, node: process.versions.node, platform: `${process.platform}-${process.arch}`, checks: [] };
  const check = (name, ok, detail = null, critical = true) => { res.checks.push({ name, ok: !!ok, critical, detail }); };
  let child = null;
  try {
    // DPAPI
    const enc = safeStorage.isEncryptionAvailable() ? safeStorage.encryptString('milano-selftest') : null;
    check('dpapi_safeStorage', enc && safeStorage.decryptString(enc) === 'milano-selftest', enc ? `${enc.length} bytes` : 'unavailable');
    // node:sqlite داخل Electron
    let sqliteOk = false; try { sqliteOk = !!require('node:sqlite').DatabaseSync; } catch (e) { check('node_sqlite_main', false, e.message); }
    if (sqliteOk) check('node_sqlite_main', true);
    // مكتبات
    let wwebjs = false; try { require('whatsapp-web.js'); wwebjs = true; } catch (e) { check('whatsapp_web_js_load', false, e.message); }
    if (wwebjs) check('whatsapp_web_js_load', true);
    let qr = null; try { qr = await require('qrcode').toDataURL('selftest'); } catch (_) { /* */ }
    check('qrcode', qr && qr.startsWith('data:image/png'));
    const { findBrowser } = require('../providers/wwebjs');
    check('browser_for_whatsapp', !!findBrowser(), findBrowser(), false);

    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'milano-selftest-'));
    const token = crypto.randomBytes(32).toString('base64url');
    const port = Number(process.env.MILANO_SELFTEST_PORT) || 8765;
    child = utilityProcess.fork(path.join(__dirname, '..', 'server', 'index.js'), [], { serviceName: 'MILANO Selftest', stdio: 'pipe', env: { ...process.env, MILANO_FAKE_PROVIDER: '1' } });
    const pending = new Map(); let seq = 0;
    child.on('message', (m) => { if (m && m.type === 'reply' && pending.has(m.id)) { const p = pending.get(m.id); pending.delete(m.id); m.ok ? p.res(m.result) : p.rej(new Error(m.error)); } });
    await new Promise((r) => { child.once('spawn', r); setTimeout(r, 10000); });
    const call = (cmd, args) => new Promise((resolve, reject) => { seq += 1; pending.set(seq, { res: resolve, rej: reject }); child.postMessage({ cmd, id: seq, args }); setTimeout(() => reject(new Error(`timeout ${cmd}`)), 30000); });
    await call('init', { dataDir: dir, tokenHash: crypto.createHash('sha256').update(token).digest('hex'), backupKey: crypto.randomBytes(32).toString('hex'), port, fakeProvider: true });
    const st = await call('state');
    check('server_listening_0.0.0.0', st.net.listening, `port ${port} bindError=${st.net.bindError}`);
    check('server_sqlite_backend', st.sqlite === 'node:sqlite', st.sqlite);
    res.lan = st.net.lan; res.urls = st.net.urls;
    const h = await req('127.0.0.1', port, 'GET', '/health');
    check('localhost_health', h.status === 200, h);
    const a = await req('127.0.0.1', port, 'GET', '/api/v1/status');
    check('auth_required', a.status === 401 && a.body && a.body.error && a.body.error.code === 'auth_invalid', a.status);
    const s = await req('127.0.0.1', port, 'GET', '/api/v1/status', null, token);
    check('localhost_status', s.status === 200 && s.body.server.name === 'MILANO Connect Gateway', s.status);
    for (const l of (st.net.lan || []).filter((x) => !x.tailscale)) {
      const r = await req(l.address, port, 'GET', '/api/v1/status', null, token);
      check(`lan_status_${l.address}`, r.status === 200, `${l.name}: ${r.status || r.error}`);
    }
    if (!(st.net.lan || []).length) check('lan_present', false, 'no LAN address on this machine', false);
    const now = Date.now();
    const iso = (x) => new Date(x).toISOString();
    const sync = await req('127.0.0.1', port, 'POST', '/api/v1/sync/subscribers', { batchId: 'st1', changes: [{ subscriberId: 'p_1', revision: 1, sourceUpdatedAt: iso(now), data: { name: 'x', phone: '9647700000001', consent: { status: 'granted', types: ['debtReminder'] }, messagingStopped: false } }] }, token);
    check('sync_subscribers', sync.status === 200 && sync.body.accepted.length === 1, sync.status);
    await req('127.0.0.1', port, 'POST', '/api/v1/control/dry-run', { enabled: true }, token);
    const m = await req('127.0.0.1', port, 'POST', '/api/v1/messages', { messages: [{ idempotencyKey: 'dry:debtReminder:p_1:w1', subscriberId: 'p_1', phone: '9647700000001', text: 'selftest', eventType: 'debtReminder', ruleId: 'r', eventId: 'debtReminder:p_1:w1', scheduledAt: iso(now), expiresAt: iso(now + 3600000), sourceUpdatedAt: iso(now), subscriberRevision: 1, validationRequired: true, dryRun: true, maxDataAgeMinutes: 720, requiresPortalData: false }] }, token);
    check('enqueue_dry_run', m.status === 200 && m.body.results[0].result === 'created', m.status);
    const pause = await req('127.0.0.1', port, 'POST', '/api/v1/control/pause', { reason: 'selftest' }, token);
    check('pause', pause.status === 200 && pause.body.paused === true);
    const b = await call('backup.create');
    check('encrypted_backup', b && b.bytes > 0, b && b.bytes);
    const net = await call('net.diagnose');
    res.windows = net.win; res.diag = net.diag;
    check('firewall_rule_present', net.win && net.win.firewall && net.win.firewall.present, net.win && net.win.firewall, false);
    await call('shutdown').catch(() => {});
  } catch (e) {
    check('selftest_exception', false, e && e.stack ? e.stack : String(e));
    try { if (child) child.kill(); } catch (_) { /* */ }
  }
  res.finishedAt = new Date().toISOString();
  res.passed = res.checks.filter((c) => c.critical).every((c) => c.ok);
  fs.writeFileSync(outFile, JSON.stringify(res, null, 2));
  app.exit(res.passed ? 0 : 1);
}

module.exports = { run };
