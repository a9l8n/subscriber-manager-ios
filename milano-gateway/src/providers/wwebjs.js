'use strict';
const fs = require('node:fs');
const path = require('node:path');
const { Provider, SendError } = require('./base');

/** مسار متصفح Edge/Chrome المثبت بويندوز (ما نحمّل Chromium منفصل). */
function findBrowser() {
  const env = process.env;
  const c = [
    env.MILANO_BROWSER,
    path.join(env['ProgramFiles(x86)'] || 'C:\\Program Files (x86)', 'Microsoft\\Edge\\Application\\msedge.exe'),
    path.join(env.ProgramFiles || 'C:\\Program Files', 'Microsoft\\Edge\\Application\\msedge.exe'),
    path.join(env.ProgramFiles || 'C:\\Program Files', 'Google\\Chrome\\Application\\chrome.exe'),
    path.join(env['ProgramFiles(x86)'] || 'C:\\Program Files (x86)', 'Google\\Chrome\\Application\\chrome.exe'),
    env.LOCALAPPDATA ? path.join(env.LOCALAPPDATA, 'Google\\Chrome\\Application\\chrome.exe') : null,
    '/usr/bin/chromium', '/usr/bin/chromium-browser', '/usr/bin/google-chrome',
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  ].filter(Boolean);
  return c.find((p) => { try { return fs.statSync(p).isFile(); } catch (_) { return false; } }) || null;
}

const RESTRICTED = new Set(['TOS_BLOCK', 'SMB_TOS_BLOCK', 'PROXYBLOCK', 'DEPRECATED_VERSION']);

/**
 * واتساب ويب عبر whatsapp-web.js (غير رسمي — قد يتعطل إذا غيّرت واتساب صفحتها، وممكن تقيّد الرقم إذا
 * انرسلت رسائل مزعجة). ما نستعمل أي أسلوب للتحايل على قيود واتساب: حدود الإرسال محافظة وبس للمشتركين
 * الموافقين. الجلسة محفوظة بمجلد البرنامج (ملف المستخدم بويندوز).
 */
class WwebjsProvider extends Provider {
  constructor({ dataDir, log = () => {}, qrToDataUrl = null } = {}) {
    super();
    this.dataDir = dataDir;
    this.log = log;
    this.qrToDataUrl = qrToDataUrl;
    this.client = null;
    this.stopped = true;
    this.retry = 0;
    this.timer = null;
    this.browser = findBrowser();
  }

  get kind() { return 'whatsapp-web'; }
  get receipts() { return { delivery: true, read: true }; }

  async start() {
    this.stopped = false;
    if (!this.browser) {
      this.setState('disconnected', { detail: 'ما لگيت متصفح Edge أو Chrome بالحاسبة (واتساب ويب يحتاجه)' });
      return;
    }
    await this._init();
  }

  async _init() {
    clearTimeout(this.timer);
    if (this.stopped) return;
    let lib;
    try { lib = require('whatsapp-web.js'); } catch (e) {
      this.setState('disconnected', { detail: 'مكتبة واتساب ويب غير موجودة بالنسخة' });
      this.log('error', `whatsapp-web.js missing: ${e.message}`);
      return;
    }
    const { Client, LocalAuth } = lib;
    this.setState('disconnected', { detail: 'جاري تشغيل واتساب ويب…' });
    const client = new Client({
      authStrategy: new LocalAuth({ clientId: 'milano', dataPath: path.join(this.dataDir, 'wa-session') }),
      puppeteer: {
        executablePath: this.browser,
        headless: true,
        args: ['--disable-extensions', '--no-first-run', '--no-default-browser-check'],
      },
      takeoverOnConflict: false,
    });
    this.client = client;

    client.on('qr', async (qr) => {
      this.retry = 0;
      this.setState('qr_required', { detail: 'امسح رمز QR من واتساب بالموبايل: الأجهزة المرتبطة ← ربط جهاز' });
      try { this.qr = this.qrToDataUrl ? await this.qrToDataUrl(qr) : null; } catch (_) { this.qr = null; }
      this.emit('qr', this.qr);
    });
    client.on('authenticated', () => this.log('info', 'whatsapp authenticated'));
    client.on('auth_failure', (m) => {
      this.log('warn', `whatsapp auth failure: ${m}`);
      this.setState('qr_required', { detail: 'الجلسة انتهت؛ لازم ربط جديد بـ QR' });
    });
    client.on('ready', () => {
      this.retry = 0;
      const user = client.info && client.info.wid ? client.info.wid.user : null;
      this.setState('connected', { account: user, detail: null });
      this.log('info', 'whatsapp ready');
    });
    client.on('change_state', (st) => {
      this.log('info', `whatsapp state ${st}`);
      if (RESTRICTED.has(st)) this.setState('restricted', { detail: `واتساب قيّد الجلسة (${st})` });
      else if (st === 'CONFLICT') this.setState('disconnected', { detail: 'واتساب ويب مفتوح بمكان ثاني' });
      else if (st === 'UNPAIRED' || st === 'UNPAIRED_IDLE') this.setState('qr_required', { detail: 'الجهاز انفصل؛ لازم ربط جديد' });
      else if (st === 'CONNECTED' && this.info.state !== 'connected') this.setState('connected', { detail: null });
    });
    client.on('disconnected', (reason) => {
      this.log('warn', `whatsapp disconnected: ${reason}`);
      const logout = String(reason).toUpperCase().includes('LOGOUT');
      this.setState(logout ? 'qr_required' : 'disconnected', { detail: logout ? 'انفصل الربط من الموبايل' : 'انقطع الاتصال؛ يعيد المحاولة تلقائياً' });
      this._scheduleReconnect();
    });
    client.on('message_ack', (msg, ack) => {
      const id = msg && msg.id ? msg.id._serialized : null;
      if (!id) return;
      if (ack === 2) this.emit('ack', id, 'delivered');
      else if (ack >= 3) this.emit('ack', id, 'read');
    });

    try {
      await client.initialize();
    } catch (e) {
      this.log('error', `whatsapp init failed: ${e && e.message}`);
      this.setState('disconnected', { detail: 'تعذر تشغيل واتساب ويب؛ يعيد المحاولة' });
      this._scheduleReconnect();
    }
  }

  _scheduleReconnect() {
    if (this.stopped) return;
    clearTimeout(this.timer);
    const delays = [5, 15, 30, 60, 120, 300];
    const d = delays[Math.min(this.retry, delays.length - 1)] * 1000;
    this.retry += 1;
    this.timer = setTimeout(async () => {
      try { if (this.client) await this.client.destroy(); } catch (_) { /* ignore */ }
      this.client = null;
      this._init();
    }, d);
  }

  async stop() {
    this.stopped = true;
    clearTimeout(this.timer);
    try { if (this.client) await this.client.destroy(); } catch (_) { /* ignore */ }
    this.client = null;
  }

  /** فصل الربط ومسح الجلسة، ثم QR جديد. */
  async logout() {
    try { if (this.client) await this.client.logout(); } catch (e) { this.log('warn', `logout: ${e.message}`); }
    await this.stop();
    fs.rmSync(path.join(this.dataDir, 'wa-session'), { recursive: true, force: true });
    this.setState('qr_required', { account: null, detail: 'انفصل الربط' });
    this.stopped = false;
    await this._init();
  }

  async relink() { await this.logout(); }

  async send(phone, text) {
    const c = this.client;
    if (!c || this.info.state !== 'connected') throw new SendError('not_connected', 'whatsapp not connected');
    let wid;
    try {
      wid = await c.getNumberId(phone);
    } catch (e) {
      throw new SendError('not_connected', e.message);
    }
    if (!wid) throw new SendError('not_on_whatsapp', 'الرقم مو على واتساب');
    try {
      const m = await c.sendMessage(wid._serialized, text);
      return { id: m && m.id ? m.id._serialized : null };
    } catch (e) {
      // ما نعرف إذا طلعت: unknown، وما تنعاد
      throw new SendError('uncertain', e.message);
    }
  }
}

module.exports = { WwebjsProvider, findBrowser };
