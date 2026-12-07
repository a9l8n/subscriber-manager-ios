'use strict';
/**
 * MILANO Connect Gateway — العملية الرئيسية (Electron).
 * الواجهة + الأيقونة بجنب الساعة + إدارة عملية الخادم (إعادة تشغيل تلقائية عند التعطل)
 * + المفاتيح محمية بـ DPAPI (safeStorage) + إصلاح الشبكة بموافقة المستخدم.
 */
const {
  app, BrowserWindow, Tray, Menu, ipcMain, utilityProcess, safeStorage, dialog, shell, clipboard, nativeImage, powerMonitor, Notification,
} = require('electron');
const path = require('node:path');
const fs = require('node:fs');
const crypto = require('node:crypto');
const { execFile } = require('node:child_process');
const pkg = require('../../package.json');

const SELFTEST = process.argv.find((a) => a.startsWith('--selftest'));
const HIDDEN = process.argv.includes('--hidden');
const ASSETS = path.join(__dirname, '..', 'ui', 'assets');

app.setAppUserModelId('iq.milano.connect.gateway');
if (SELFTEST) {
  require('./selftest').run(SELFTEST.split('=')[1] || path.join(process.cwd(), 'selftest.json'));
  return;
}

if (!app.requestSingleInstanceLock()) {
  app.quit();
  return;
}

const USER = app.getPath('userData');
const DATA = path.join(USER, 'data');
const SECRETS = path.join(USER, 'secrets');
const PREFS_FILE = path.join(USER, 'prefs.json');

let win = null;
let tray = null;
let quitting = false;
let lastState = null;
let metrics = { app: null, server: null };

// ───────── تفضيلات بسيطة للواجهة ─────────
function prefs() { try { return JSON.parse(fs.readFileSync(PREFS_FILE, 'utf8')); } catch (_) { return {}; } }
function setPref(k, v) { const p = prefs(); p[k] = v; fs.mkdirSync(USER, { recursive: true }); fs.writeFileSync(PREFS_FILE, JSON.stringify(p, null, 2)); }

// ───────── أسرار محمية بـ DPAPI ─────────
function secret(name, gen) {
  fs.mkdirSync(SECRETS, { recursive: true });
  const f = path.join(SECRETS, `${name}.bin`);
  if (!safeStorage.isEncryptionAvailable()) throw new Error('حماية ويندوز (DPAPI) غير متاحة؛ ما نخزن مفاتيح بدونها');
  if (fs.existsSync(f)) return safeStorage.decryptString(fs.readFileSync(f));
  const v = gen();
  fs.writeFileSync(f, safeStorage.encryptString(v), { mode: 0o600 });
  return v;
}
function setSecret(name, v) { fs.writeFileSync(path.join(SECRETS, `${name}.bin`), safeStorage.encryptString(v), { mode: 0o600 }); }
const newToken = () => crypto.randomBytes(32).toString('base64url');
const hashToken = (t) => crypto.createHash('sha256').update(t).digest('hex');

// ───────── عملية الخادم ─────────
const srv = { child: null, ready: false, seq: 0, pending: new Map(), crashes: [], fatal: null, restartTimer: null };

function startServer() {
  clearTimeout(srv.restartTimer);
  const child = utilityProcess.fork(path.join(__dirname, '..', 'server', 'index.js'), [], {
    serviceName: 'MILANO Gateway Server', stdio: 'pipe', env: { ...process.env },
  });
  srv.child = child;
  srv.ready = false;
  if (child.stdout) child.stdout.on('data', () => {});
  if (child.stderr) child.stderr.on('data', () => {});
  child.on('message', (m) => {
    if (!m) return;
    if (m.type === 'reply' && srv.pending.has(m.id)) {
      const p = srv.pending.get(m.id); srv.pending.delete(m.id); clearTimeout(p.t);
      if (m.ok) p.res(m.result); else p.rej(new Error(m.error));
    } else if (m.type === 'event') {
      onChanged();
    } else if (m.type === 'resources') {
      metrics.server = m.data;
    }
  });
  child.on('exit', (code) => {
    srv.ready = false;
    for (const [, p] of srv.pending) { clearTimeout(p.t); p.rej(new Error('الخادم توقف')); }
    srv.pending.clear();
    if (quitting) return;
    if (code === 75) { startServer(); return; } // بعد استرجاع نسخة احتياطية
    const now = Date.now();
    srv.crashes = srv.crashes.filter((t) => now - t < 10 * 60000);
    srv.crashes.push(now);
    const n = srv.crashes.length;
    srv.fatal = n > 5 ? `الخادم تعطل ${n} مرات خلال 10 دقايق (آخر رمز ${code}). شوف السجل.` : null;
    const delay = [1000, 2000, 5000, 10000, 30000, 60000][Math.min(n - 1, 5)];
    srv.restartTimer = setTimeout(startServer, delay);
    onChanged();
  });
  const token = secret('api-token', newToken);
  const backupKey = secret('backup-key', () => crypto.randomBytes(32).toString('hex'));
  const init = () => call('init', { dataDir: DATA, tokenHash: hashToken(token), backupKey, port: Number(prefs().port) || 8765 }, 60000)
    .then(() => { srv.ready = true; onChanged(); })
    .catch(() => {});
  child.once('spawn', init);
}

function call(cmd, args, timeout = 20000) {
  return new Promise((res, rej) => {
    if (!srv.child) { rej(new Error('الخادم مو شغّال')); return; }
    srv.seq += 1;
    const id = srv.seq;
    const t = setTimeout(() => { srv.pending.delete(id); rej(new Error('الخادم ما رد')); }, timeout);
    srv.pending.set(id, { res, rej, t });
    srv.child.postMessage({ cmd, id, args });
  });
}

// ───────── تحديث الواجهة والأيقونة ─────────
let changedTimer = null;
function onChanged() {
  if (changedTimer) return;
  changedTimer = setTimeout(async () => {
    changedTimer = null;
    if (srv.ready) { try { lastState = await call('state'); } catch (_) { /* ignore */ } }
    updateTray();
    if (win && !win.isDestroyed()) win.webContents.send('gw:changed');
  }, 300);
}

function trayLevel() {
  if (!srv.ready || !lastState) return 'red';
  const s = lastState;
  if (s.whatsapp.state !== 'connected' || !s.net.listening) return 'red';
  if (s.status.sending.paused || (s.net.diag || []).length) return 'amber';
  return 'ok';
}

function updateTray() {
  if (!tray) return;
  const lvl = trayLevel();
  const icon = lvl === 'ok' ? 'tray.png' : lvl === 'amber' ? 'tray-amber.png' : 'tray-red.png';
  tray.setImage(nativeImage.createFromPath(path.join(ASSETS, icon)));
  const s = lastState;
  const wa = s ? { connected: 'متصل', qr_required: 'يحتاج مسح QR', disconnected: 'مفصول', restricted: 'مقيّد' }[s.whatsapp.state] : '—';
  const paused = s && s.settings.paused;
  tray.setToolTip(`MILANO Connect Gateway\nواتساب: ${wa}${paused ? '\nالإرسال موقوف' : ''}`);
  tray.setContextMenu(Menu.buildFromTemplate([
    { label: 'فتح البرنامج', click: showWindow },
    { label: `واتساب: ${wa}`, enabled: false },
    { type: 'separator' },
    paused
      ? { label: 'استئناف الإرسال', click: () => confirmResume() }
      : { label: 'إيقاف طارئ للإرسال', click: () => call('pause', { reason: 'emergency_stop' }).then(onChanged) },
    { type: 'separator' },
    { label: 'خروج كامل (يوقف البوابة)', click: () => fullQuit() },
  ]));
}

async function confirmResume() {
  const r = await dialog.showMessageBox({ type: 'question', buttons: ['استئناف', 'إلغاء'], defaultId: 1, cancelId: 1, title: 'استئناف الإرسال', message: 'متأكد تريد ترجع الإرسال؟', detail: 'الرسائل المنتظرة تتحقق من جديد قبل ما تنرسل.' });
  if (r.response === 0) { await call('resume'); onChanged(); }
}

function showWindow() {
  if (!win || win.isDestroyed()) createWindow();
  win.show();
  if (win.isMinimized()) win.restore();
  win.focus();
}

function createWindow() {
  win = new BrowserWindow({
    width: 1180, height: 780, minWidth: 940, minHeight: 620, show: !HIDDEN,
    title: `MILANO Connect Gateway ${pkg.version}`,
    icon: path.join(ASSETS, 'icon.png'),
    backgroundColor: '#0b1512',
    autoHideMenuBar: true,
    webPreferences: { preload: path.join(__dirname, 'preload.js'), contextIsolation: true, nodeIntegration: false, sandbox: true, spellcheck: false },
  });
  win.removeMenu();
  win.loadFile(path.join(__dirname, '..', 'ui', 'index.html'));
  win.webContents.setWindowOpenHandler(({ url }) => { if (/^https:\/\//.test(url)) shell.openExternal(url); return { action: 'deny' }; });
  win.webContents.on('will-navigate', (e) => e.preventDefault());
  win.webContents.on('render-process-gone', () => { setTimeout(() => { if (win && !win.isDestroyed()) win.reload(); }, 1000); });
  win.on('close', (e) => {
    if (quitting) return;
    e.preventDefault();
    win.hide();
    if (!prefs().trayHintShown) {
      setPref('trayHintShown', true);
      if (Notification.isSupported()) new Notification({ title: 'MILANO Connect Gateway', body: 'البرنامج باقي يشتغل بالخلفية (جنب الساعة). للخروج الكامل: كليك يمين على الأيقونة ← خروج كامل.' }).show();
    }
  });
}

async function fullQuit() {
  const r = await dialog.showMessageBox({ type: 'warning', buttons: ['خروج كامل', 'إلغاء'], defaultId: 1, cancelId: 1, title: 'خروج كامل', message: 'إذا طلعت، البوابة تتوقف: الآيفون ما يكدر يرسل ولا يزامن لحد ما تفتح البرنامج.', detail: 'الطابور محفوظ، ويكمل لما ترجع تفتحه.' });
  if (r.response !== 0) return;
  quitting = true;
  try { await call('shutdown', {}, 8000); } catch (_) { /* ignore */ }
  app.quit();
}

// ───────── أوامر بصلاحية مسؤول (بعد موافقة صريحة) ─────────
function scriptPath() {
  const packed = path.join(process.resourcesPath || '', 'network-fix.ps1');
  return fs.existsSync(packed) ? packed : path.join(__dirname, '..', '..', 'scripts', 'network-fix.ps1');
}

function elevated(args) {
  return new Promise((resolve) => {
    if (process.platform !== 'win32') { resolve({ ok: false, error: 'ويندوز فقط' }); return; }
    const inner = `-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "${scriptPath()}" ${args}`;
    const cmd = `try { $p = Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden -PassThru -Wait -ArgumentList '${inner.replace(/'/g, "''")}'; exit $p.ExitCode } catch { exit 1223 }`;
    execFile('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', cmd], { windowsHide: true, timeout: 120000 }, (err) => {
      const code = err ? (err.code || 1) : 0;
      resolve(code === 0 ? { ok: true } : { ok: false, error: code === 1223 ? 'ما انطت موافقة المسؤول' : `فشل (رمز ${code})` });
    });
  });
}

async function ask(message, detail, ok = 'موافق') {
  const r = await dialog.showMessageBox(win, { type: 'question', buttons: [ok, 'إلغاء'], defaultId: 0, cancelId: 1, title: 'MILANO Connect Gateway', message, detail });
  return r.response === 0;
}

// ───────── أوامر الواجهة ─────────
const appCommands = {
  'app.info': () => ({
    version: pkg.version, platform: process.platform, arch: process.arch, electron: process.versions.electron, node: process.versions.node,
    autostart: app.getLoginItemSettings({ args: ['--hidden'] }).openAtLogin, theme: prefs().theme || 'dark', dataDir: USER,
    serverReady: srv.ready, serverFatal: srv.fatal, crashes: srv.crashes.length, metrics, signed: false,
  }),
  'app.state': async () => (srv.ready ? call('state') : null),
  'app.token.reveal': () => secret('api-token', newToken),
  'app.token.copy': () => { clipboard.writeText(secret('api-token', newToken)); setTimeout(() => { if (clipboard.readText() === secret('api-token', newToken)) clipboard.clear(); }, 120000); return true; },
  'app.token.rotate': async () => {
    if (!(await ask('تغيير مفتاح الربط؟', 'المفتاح القديم يبطل فوراً، ولازم تلصق الجديد بتطبيق الآيفون (الإعدادات ← MILANO ← السيرفرات).', 'غيّر المفتاح'))) return null;
    const t = newToken(); setSecret('api-token', t);
    await call('token.setHash', { hash: hashToken(t) });
    return t;
  },
  'app.copy': (a) => { clipboard.writeText(String(a.text || '')); return true; },
  'app.autostart': (a) => { app.setLoginItemSettings({ openAtLogin: !!a.enabled, args: ['--hidden'] }); return app.getLoginItemSettings({ args: ['--hidden'] }).openAtLogin; },
  'app.theme': (a) => { setPref('theme', a.theme === 'light' ? 'light' : 'dark'); return true; },
  'app.realSending': async (a) => {
    if (a.enabled && !(await ask('تفعيل الإرسال الحقيقي للمشتركين؟', 'بعد التفعيل، الرسائل اللي يبعثها تطبيق الآيفون تنرسل فعلاً من رقم الواتساب المربوط (بعد التحقق: البيانات حديثة، الموافقة، الرقم، ساعات الهدوء، الحدود).\nتكدر توقفه بأي وقت بـ «إيقاف طارئ».', 'فعّل الإرسال'))) return null;
    return call('settings.set', { realSendingEnabled: !!a.enabled });
  },
  'app.role': async (a) => {
    const toBackup = a.role === 'backup';
    const ok = await ask(toBackup ? 'تحويل هاي الحاسبة لـ «احتياطي»؟' : 'تحويل هاي الحاسبة لـ «رئيسي»؟',
      toBackup ? 'الاحتياطي ما يقبل رسائل ولا يرسل أي شي.' : 'تأكد إن الحاسبة الرئيسية الثانية موقوفة أو مفصولة عن واتساب. الرسائل القديمة اللي هنا تنحجز للمراجعة وما تنرسل تلقائياً.');
    if (!ok) return null;
    return call('settings.set', { role: toBackup ? 'backup' : 'primary' });
  },
  'app.net.fix': async () => {
    if (!(await ask('إصلاح الشبكة؟', 'راح نضيف قاعدة بجدار حماية ويندوز للمنفذ 8765 (الشبكات الخاصة فقط ومن نفس الشبكة فقط) وننظف تحويل المنافذ القديم الخاص بالنسخة السابقة.\nويندوز راح يطلب موافقة المسؤول.', 'أصلح'))) return null;
    const r = await elevated(`-Action fix -Port ${Number(prefs().port) || 8765}`);
    await call('net.diagnose').catch(() => {});
    return r;
  },
  'app.net.private': async (a) => {
    if (!(await ask(`تعتبر شبكة «${a.alias}» شبكة خاصة؟`, 'سوّيها بس إذا هاي شبكة البيت أو الشغل (مو شبكة مقهى أو مطار). ويندوز راح يطلب موافقة المسؤول.', 'نعم، خاصة'))) return null;
    const r = await elevated(`-Action private -Alias "${String(a.alias).replace(/["`$]/g, '')}"`);
    await call('net.diagnose').catch(() => {});
    return r;
  },
  'app.net.killOwner': async (a) => {
    if (!(await ask(`تسكّر «${a.name}» (رقم ${a.pid})؟`, 'هذا البرنامج ماسك المنفذ 8765. إذا هو النسخة القديمة من البوابة، سكّره.', 'سكّره'))) return null;
    try { process.kill(Number(a.pid)); } catch (e) { return { ok: false, error: e.message }; }
    setTimeout(() => call('net.diagnose').catch(() => {}), 2000);
    return { ok: true };
  },
  'app.tailscale.serve': async () => {
    const N = require('../core/net');
    const r = await N.TS.enable(Number(prefs().port) || 8765);
    await call('net.diagnose').catch(() => {});
    return r;
  },
  'app.tailscale.off': async () => {
    const N = require('../core/net');
    const r = await N.TS.disable(Number(prefs().port) || 8765);
    await call('net.diagnose').catch(() => {});
    return r;
  },
  'app.tailscale.check': async () => {
    const N = require('../core/net');
    const port = Number(prefs().port) || 8765;
    const i = await N.TS.info(port);
    if (i.installed && i.https && i.url) { const v = await N.TS.probeHttps(i.url); i.verified = v.ok; i.verifyError = v.ok ? null : v.error; }
    return i;
  },
  'app.backup.export': async () => {
    const b = await call('backup.create');
    const r = await dialog.showSaveDialog(win, { title: 'حفظ نسخة احتياطية', defaultPath: path.basename(b.file), filters: [{ name: 'MILANO backup', extensions: ['mbk'] }] });
    if (r.canceled || !r.filePath) return null;
    fs.copyFileSync(b.file, r.filePath);
    return { ok: true, file: r.filePath };
  },
  'app.backup.restore': async (a) => {
    let file = a && a.file;
    if (!file) {
      const r = await dialog.showOpenDialog(win, { title: 'استرجاع نسخة احتياطية', properties: ['openFile'], filters: [{ name: 'MILANO backup', extensions: ['mbk'] }] });
      if (r.canceled || !r.filePaths[0]) return null;
      file = r.filePaths[0];
    }
    if (!(await ask('استرجاع النسخة؟', 'الطابور والمشتركين الحاليين يتبدلون بمحتوى النسخة (القاعدة الحالية تنحفظ جنبها). البرنامج يعيد تشغيل الخادم.', 'استرجع'))) return null;
    return call('backup.restore', { file }, 60000);
  },
  'app.openLogs': () => shell.openPath(path.join(DATA, 'logs')),
  'app.quit': () => fullQuit(),
  'app.hide': () => { if (win) win.hide(); return true; },
};

ipcMain.handle('gw:call', async (_e, cmd, args) => {
  try {
    if (appCommands[cmd]) return { ok: true, result: await appCommands[cmd](args || {}) };
    const allowed = ['state', 'messages.list', 'message.get', 'message.cancel', 'message.retry', 'subscribers.list', 'pause', 'resume', 'dryRun', 'settings.set', 'wa.logout', 'wa.relink', 'wa.restart', 'wa.diagnostics', 'wa.probe', 'wa.testSend', 'net.diagnose', 'backup.list', 'logs.recent'];
    if (!allowed.includes(cmd)) throw new Error('أمر غير معروف');
    if (cmd === 'settings.set' && args && ('realSendingEnabled' in args || 'role' in args)) throw new Error('استعمل الأمر المخصص');
    if (cmd === 'resume') {
      if (!(await ask('استئناف الإرسال؟', 'الرسائل المنتظرة تتحقق من جديد قبل ما تنرسل.', 'استئناف'))) return { ok: true, result: null };
    }
    if (cmd === 'wa.logout' || cmd === 'wa.relink') {
      if (!(await ask('فصل رقم الواتساب؟', 'الجلسة تنمسح وتحتاج تمسح QR من جديد. الإرسال يتوقف لحد الربط.', 'افصل'))) return { ok: true, result: null };
    }
    if (cmd === 'wa.testSend') {
      if (!(await ask(`إرسال رسالة تجربة حقيقية للرقم ${args.phone}؟`, 'هاي رسالة حقيقية من رقم الواتساب المربوط. ابعثها بس لرقم أنت موافق عليه (رقمك مثلاً).', 'ابعث'))) return { ok: true, result: null };
    }
    return { ok: true, result: await call(cmd, args || {}, cmd === 'wa.testSend' ? 60000 : 20000) };
  } catch (e) {
    return { ok: false, error: e.message };
  }
});

// ───────── دورة حياة التطبيق ─────────
app.on('second-instance', () => showWindow());
app.on('before-quit', () => { quitting = true; });
app.on('window-all-closed', (e) => { if (!quitting) e.preventDefault(); });

app.whenReady().then(() => {
  fs.mkdirSync(DATA, { recursive: true });
  if (prefs().firstRunDone !== true) {
    setPref('firstRunDone', true);
    app.setLoginItemSettings({ openAtLogin: true, args: ['--hidden'] }); // تشغيل تلقائي افتراضياً، ويكدر يطفيه من الإعدادات
  }
  tray = new Tray(nativeImage.createFromPath(path.join(ASSETS, 'tray-red.png')));
  tray.on('click', showWindow);
  updateTray();
  startServer();
  createWindow();
  setInterval(() => {
    try {
      const m = app.getAppMetrics();
      metrics.app = { memoryMB: Math.round(m.reduce((a, x) => a + (x.memory ? x.memory.workingSetSize : 0), 0) / 1024), cpu: Math.round(m.reduce((a, x) => a + (x.cpu ? x.cpu.percentCPUUsage : 0), 0) * 10) / 10, processes: m.length };
    } catch (_) { /* ignore */ }
  }, 30000);
  setInterval(onChanged, 5000);
  powerMonitor.on('suspend', () => { /* الطابور محفوظ بالقرص؛ ما يرسل شي والجهاز نايم */ });
  powerMonitor.on('resume', () => {
    setTimeout(async () => {
      try {
        await call('net.diagnose');
        const s = await call('state');
        if (s.whatsapp.state !== 'connected') await call('wa.restart', {}, 60000);
      } catch (_) { /* ignore */ }
      onChanged();
    }, 20000);
  });
});
