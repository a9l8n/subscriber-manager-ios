'use strict';
/**
 * عملية الخادم: SQLite + المحرك + واتساب + REST API على المنفذ 8765.
 * تشتغل كعملية منفصلة (Electron utilityProcess) حتى لو تعطلت ترجع تشتغل بدون ما تسقط الواجهة،
 * وتكدر تشتغل بـ Node مباشرة للاختبارات.
 */
const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { Db } = require('../core/db');
const { Engine } = require('../core/engine');
const { createApi, sha256 } = require('../core/api');
const { Logger } = require('../core/log');
const N = require('../core/net');
const B = require('../core/backup');
const R = require('../core/rules');
const pkg = require('../../package.json');

process.removeAllListeners('warning');
process.on('warning', (w) => { if (w.name !== 'ExperimentalWarning') console.warn(w.message); });

// ───────── قناة التواصل مع العملية الأم ─────────
const channel = (() => {
  if (process.parentPort) {
    return { post: (m) => process.parentPort.postMessage(m), on: (fn) => process.parentPort.on('message', (e) => fn(e.data)) };
  }
  if (process.send) {
    return { post: (m) => { try { process.send(m); } catch (_) { /* parent gone */ } }, on: (fn) => process.on('message', fn) };
  }
  return { post: () => {}, on: () => {} };
})();

let G = null; // حالة الخادم بعد التهيئة

function capabilities(provider) {
  // نعلن فقط اللي منفذ ومختبر بهذا الخادم
  const caps = ['messages', 'cancel', 'cancel_by', 'pause', 'sync_subscribers', 'sync_rules', 'sync_templates', 'dry_run', 'retry'];
  if (provider && provider.receipts.delivery) caps.push('delivery_receipts');
  if (provider && provider.receipts.read) caps.push('read_receipts');
  return caps;
}

async function qrToDataUrl(text) {
  try { return await require('qrcode').toDataURL(text, { margin: 1, width: 320 }); } catch (_) { return null; }
}

function makeProvider(cfg, log) {
  if (cfg.fakeProvider || process.env.MILANO_FAKE_PROVIDER === '1') {
    const { FakeProvider } = require('../providers/fake');
    const f = new FakeProvider({ state: process.env.MILANO_FAKE_STATE || 'connected' });
    f.delayMs = Number(process.env.MILANO_FAKE_DELAY_MS) || 0;
    f.on('sent', () => {});
    return f;
  }
  const { WwebjsProvider } = require('../providers/wwebjs');
  return new WwebjsProvider({ dataDir: cfg.dataDir, log, qrToDataUrl });
}

async function start(cfg) {
  fs.mkdirSync(cfg.dataDir, { recursive: true });
  const logger = new Logger(path.join(cfg.dataDir, 'logs'), { echo: !!cfg.echo });
  const log = logger.fn();
  const db = new Db(path.join(cfg.dataDir, 'gateway.db'));
  log('info', `start v${pkg.version} sqlite=${db.backend} schema=${db.version} pid=${process.pid}`);
  const provider = makeProvider(cfg, log);
  const engine = new Engine(db, { provider, log });
  G = {
    cfg, logger, log, db, engine, provider, server: null, bindError: null, listening: false,
    tokenHash: cfg.tokenHash || null, backupKey: cfg.backupKey ? Buffer.from(cfg.backupKey, 'hex') : null,
    lan: N.lanAddresses(), win: null, tailscale: null, diag: [], lastDiagAt: 0, ticking: false, timers: [],
  };

  provider.on('state', (st) => {
    log('info', `whatsapp ${st.state}`);
    if (st.state !== 'connected') engine.emit('whatsapp');
    notify();
  });
  provider.on('qr', () => notify());
  provider.on('ack', (id, kind) => engine.providerAck(id, kind));
  engine.on(() => notify());

  const api = createApi({
    engine,
    whatsapp: () => provider.status(),
    tokenHash: () => G.tokenHash,
    version: pkg.version,
    capabilities: () => capabilities(provider),
    log,
  });
  await listen(api);

  G.timers.push(setInterval(tick, 2000));
  G.timers.push(setInterval(watchNetwork, 15000));
  G.timers.push(setInterval(autoBackup, 30 * 60000));
  G.timers.push(setInterval(() => channel.post({ type: 'resources', data: { rss: process.memoryUsage().rss, heap: process.memoryUsage().heapUsed, pid: process.pid } }), 30000));
  provider.start().catch((e) => log('error', `provider start: ${e.message}`));
  runDiagnostics().catch(() => {});
  return G;
}

function listen(api) {
  return new Promise((resolve) => {
    const port = G.cfg.port || N.PORT;
    const server = http.createServer((req, res) => { api(req, res).catch(() => { try { res.destroy(); } catch (_) { /* */ } }); });
    server.headersTimeout = 15000;
    server.requestTimeout = 30000;
    server.keepAliveTimeout = 5000;
    server.on('error', (e) => {
      G.bindError = e.code || String(e);
      G.listening = false;
      G.log('error', `listen ${port} failed: ${G.bindError}`);
      notify();
      runDiagnostics().catch(() => {});
      // نعيد المحاولة كل 10 ثواني (مثلاً بعد ما تنسكر النسخة القديمة)
      setTimeout(() => server.listen(port, G.cfg.host || '0.0.0.0'), 10000);
      resolve();
    });
    server.on('listening', () => {
      G.bindError = null;
      G.listening = true;
      G.log('info', `listening on ${G.cfg.host || '0.0.0.0'}:${port}`);
      notify();
      resolve();
    });
    server.listen(port, G.cfg.host || '0.0.0.0');
    G.server = server;
  });
}

async function tick() {
  if (!G || G.ticking) return;
  G.ticking = true;
  try {
    await G.engine.tick({ canSendReal: () => G.provider.info.state === 'connected' });
  } catch (e) {
    G.log('error', `tick: ${e.message}`);
  } finally { G.ticking = false; }
}

function watchNetwork() {
  const now = N.lanAddresses();
  const a = G.lan.map((x) => x.address).join(','); const b = now.map((x) => x.address).join(',');
  if (a !== b) {
    G.log('info', `network changed: ${a || '-'} → ${b || '-'}`);
    G.lan = now;
    notify();
    runDiagnostics().catch(() => {});
  }
}

async function runDiagnostics() {
  if (!G) return [];
  G.win = await N.windowsChecks(G.cfg.port || N.PORT).catch(() => null);
  G.tailscale = await N.tailscaleInfo(G.cfg.port || N.PORT).catch(() => null);
  G.diag = N.diagnose({ listening: G.listening, bindError: G.bindError, lan: G.lan, win: G.win, selfPids: [process.pid] });
  G.lastDiagAt = Date.now();
  notify();
  return G.diag;
}

function autoBackup() {
  if (!G.backupKey) return;
  const last = G.db.meta('lastBackupAt', null);
  if (last && Date.now() - R.parseTs(last) < 24 * 3600000) return;
  try {
    const dir = path.join(G.cfg.dataDir, 'backups');
    B.createBackup(G.db, G.backupKey, dir);
    B.pruneBackups(dir, 14);
    G.db.setMeta('lastBackupAt', R.iso(Date.now()));
    G.log('info', 'auto backup done');
  } catch (e) { G.log('error', `auto backup: ${e.message}`); }
}

let notifyTimer = null;
function notify() {
  if (notifyTimer) return;
  notifyTimer = setTimeout(() => { notifyTimer = null; channel.post({ type: 'event', kind: 'changed' }); }, 250);
}

function urls() {
  const port = G.cfg.port || N.PORT;
  const lan = G.lan.filter((x) => !x.tailscale).map((x) => ({ kind: 'lan', name: x.name, url: `http://${x.address}:${port}` }));
  const ts = G.tailscale && G.tailscale.running && G.tailscale.https && G.tailscale.url ? [{ kind: 'tailscale', name: 'Tailscale', url: G.tailscale.url }] : [];
  return [...ts, ...lan];
}

function uiState() {
  const E = G.engine;
  const s = E.settings();
  return {
    version: pkg.version,
    status: E.status({ whatsapp: G.provider.status(), version: pkg.version, capabilities: capabilities(G.provider) }),
    whatsapp: { ...G.provider.status(), detail: G.provider.detail(), qr: G.provider.qr, kind: G.provider.kind },
    settings: s,
    net: { listening: G.listening, bindError: G.bindError, port: G.cfg.port || N.PORT, lan: G.lan, urls: urls(), tailscale: G.tailscale, win: G.win, diag: G.diag, lastDiagAt: G.lastDiagAt },
    tokenSet: !!G.tokenHash,
    lastBackupAt: G.db.meta('lastBackupAt', null),
    sqlite: G.db.backend,
    pid: process.pid,
  };
}

function uiMessages({ status = '', search = '', offset = 0, limit = 100 } = {}) {
  const where = []; const p = [];
  if (status && R.STATUSES.includes(status)) { where.push('status = ?'); p.push(status); }
  if (search) { where.push('(subscriber_id LIKE ? OR phone LIKE ? OR event_type LIKE ? OR text LIKE ?)'); const q = `%${search}%`; p.push(q, q, q, q); }
  const w = where.length ? `WHERE ${where.join(' AND ')}` : '';
  const rows = G.db.all(`SELECT * FROM messages ${w} ORDER BY updated_at DESC LIMIT ? OFFSET ?`, ...p, Math.min(200, limit), offset);
  const total = G.db.get(`SELECT COUNT(*) AS n FROM messages ${w}`, ...p).n;
  return { total, items: rows.map((r) => ({ ...G.engine._publicMessage(r, true) })) };
}

const commands = {
  init: async (a) => { if (G) return { already: true }; await start(a); return { ok: true }; },
  state: () => uiState(),
  'messages.list': (a) => uiMessages(a),
  'message.get': (a) => G.engine.getMessage(a.id),
  'message.cancel': (a) => G.engine.cancel(a.id),
  'message.retry': (a) => G.engine.retry(a.id),
  'subscribers.list': (a) => G.engine.listSubscribers(a || {}),
  pause: (a) => G.engine.pause((a && a.reason) || 'emergency_stop'),
  resume: () => G.engine.resume(),
  dryRun: (a) => G.engine.setDryRun(!!a.enabled),
  'settings.set': (a) => {
    const allowed = ['quiet', 'limits', 'maxStalenessMinutes', 'realSendingEnabled'];
    for (const [k, v] of Object.entries(a || {})) {
      if (k === 'role') { G.engine.setRole(v); continue; }
      if (!allowed.includes(k)) throw new Error(`setting ${k} not allowed`);
      if (k === 'limits') {
        const pm = Math.max(1, Math.min(20, Number(v.perMinute) || 6));
        const ph = Math.max(pm, Math.min(600, Number(v.perHour) || 120));
        G.engine.setSetting('limits', { perMinute: pm, perHour: ph });
      } else if (k === 'quiet') {
        const okM = (x) => Number.isInteger(x) && x >= 0 && x < 1440;
        if (!okM(v.startMinutes) || !okM(v.endMinutes)) throw new Error('invalid quiet hours');
        G.engine.setSetting('quiet', { enabled: !!v.enabled, startMinutes: v.startMinutes, endMinutes: v.endMinutes });
      } else if (k === 'maxStalenessMinutes') {
        G.engine.setSetting(k, Math.max(10, Math.min(10080, Number(v) || 720)));
      } else {
        G.engine.setSetting(k, !!v);
        G.log('warn', `realSendingEnabled=${!!v}`);
      }
    }
    return G.engine.settings();
  },
  'wa.logout': async () => { await G.provider.logout(); return { ok: true }; },
  'wa.relink': async () => { await G.provider.relink(); return { ok: true }; },
  'wa.diagnostics': () => ({ diag: G.provider.diagnostics ? G.provider.diagnostics() : null, log: G.logger.recent.filter((x) => /whatsapp|browser probe|browser locks/i.test(x.msg)).slice(-60), version: pkg.version }),
  'wa.probe': async () => (G.provider.probe ? G.provider.probe() : { chosen: null, attempts: [] }),
  'wa.restart': async () => { await G.provider.stop(); await G.provider.start(); return { ok: true }; },
  'wa.testSend': async (a) => {
    // رسالة تجربة يطلبها صاحب البرنامج بنفسه لرقمه هو (ما تمر بالطابور ولا تخص المشتركين)
    const phone = String(a.phone || '').replace(/\D/g, '');
    if (!/^\d{8,15}$/.test(phone)) throw new Error('رقم غير صالح');
    const text = String(a.text || 'رسالة تجربة من MILANO Connect Gateway').slice(0, 500);
    G.log('warn', `test send requested to ${phone}`);
    const r = await G.provider.send(phone, text);
    return { ok: true, id: r.id };
  },
  'token.setHash': (a) => { G.tokenHash = a.hash || null; G.log('warn', 'token updated'); return { ok: true }; },
  'net.diagnose': async () => { await runDiagnostics(); return uiState().net; },
  'backup.create': () => {
    if (!G.backupKey) throw new Error('مفتاح النسخ الاحتياطي غير متوفر');
    const r = B.createBackup(G.db, G.backupKey, a2dir());
    B.pruneBackups(a2dir(), 14);
    G.db.setMeta('lastBackupAt', R.iso(Date.now()));
    return r;
  },
  'backup.list': () => B.listBackups(a2dir()),
  'backup.restore': (a) => {
    if (!G.backupKey) throw new Error('مفتاح النسخ الاحتياطي غير متوفر');
    const restored = B.decryptBackup(a.file, G.backupKey, path.join(G.cfg.dataDir, 'tmp'));
    // نوقف كل شي، نستبدل، ونخرج — العملية الأم تعيد تشغيل الخادم على القاعدة الجديدة
    for (const t of G.timers) clearInterval(t);
    G.db.close();
    const prev = B.swapDatabase(path.join(G.cfg.dataDir, 'gateway.db'), restored);
    G.log('warn', 'database restored from backup; restarting server');
    setTimeout(() => process.exit(75), 300);
    return { ok: true, previous: prev };
  },
  'logs.recent': () => G.logger.recent.slice(-200),
  shutdown: async () => {
    for (const t of G.timers) clearInterval(t);
    try { await G.provider.stop(); } catch (_) { /* */ }
    try { G.server.close(); } catch (_) { /* */ }
    G.db.close();
    setTimeout(() => process.exit(0), 100);
    return { ok: true };
  },
};
function a2dir() { return path.join(G.cfg.dataDir, 'backups'); }

channel.on(async (msg) => {
  if (!msg || !msg.cmd) return;
  const fn = commands[msg.cmd];
  try {
    if (!fn) throw new Error(`unknown command ${msg.cmd}`);
    if (msg.cmd !== 'init' && !G) throw new Error('not ready');
    const result = await fn(msg.args || {});
    channel.post({ type: 'reply', id: msg.id, ok: true, result });
  } catch (e) {
    channel.post({ type: 'reply', id: msg.id, ok: false, error: e && e.message ? e.message : String(e), code: e && e.code });
  }
});

process.on('uncaughtException', (e) => {
  try { if (G) G.log('error', `uncaught: ${e && e.stack ? e.stack.split('\n').slice(0, 4).join(' | ') : e}`); } catch (_) { /* */ }
  // ما نكمل بحالة مجهولة: نخرج والعملية الأم تعيد التشغيل؛ أي رسالة «تنرسل» تصير unknown عند الإقلاع
  process.exit(70);
});
process.on('unhandledRejection', (e) => {
  try { if (G) G.log('error', `unhandled: ${e && e.message ? e.message : e}`); } catch (_) { /* */ }
});

// تشغيل مباشر بدون عملية أم (اختبارات/CI): الإعداد من متغيرات البيئة
if (require.main === module && !process.parentPort && !process.send) {
  const token = process.env.MILANO_TOKEN || '';
  start({
    dataDir: process.env.MILANO_DATA_DIR || path.join(process.cwd(), 'gw-data'),
    tokenHash: token ? sha256(token).toString('hex') : null,
    backupKey: process.env.MILANO_BACKUP_KEY || crypto.randomBytes(32).toString('hex'),
    port: Number(process.env.MILANO_PORT) || N.PORT,
    host: process.env.MILANO_HOST || '0.0.0.0',
    fakeProvider: process.env.MILANO_FAKE_PROVIDER === '1',
    echo: true,
  }).then(() => console.log('READY'));
}

module.exports = { start, commands, capabilities, get state() { return G; } };
