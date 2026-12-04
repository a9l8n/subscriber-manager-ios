'use strict';
const fs = require('node:fs');
const path = require('node:path');
const { Provider, SendError } = require('./base');

const { listBrowsers, STRATEGIES, classifyError, cleanStaleLocks, killOrphans, probeLaunch, writeDiagnostics } = require('./wa-launch');

function findBrowser() { return listBrowsers()[0] || null; }

function createClient(Client, options) {
  // whatsapp-web.js 1.34.8 still calls isConnected() to close the browser
  // before releasing its LocalAuth profile. Puppeteer 26 uses connected.
  function addConnectionCheck(browser) {
    if (browser && typeof browser.isConnected !== 'function') {
      browser.isConnected = () => browser.connected;
    }
  }

  return new (class extends Client {
    destroy() {
      addConnectionCheck(this.pupBrowser);
      return super.destroy();
    }

    logout() {
      addConnectionCheck(this.pupBrowser);
      return super.logout();
    }
  })(options);
}

const RESTRICTED = new Set(['TOS_BLOCK', 'SMB_TOS_BLOCK', 'PROXYBLOCK', 'DEPRECATED_VERSION']);

/**
 * واتساب ويب عبر whatsapp-web.js (غير رسمي — قد يتعطل إذا غيّرت واتساب صفحتها، وممكن تقيّد الرقم إذا
 * انرسلت رسائل مزعجة). ما نستعمل أي أسلوب للتحايل على قيود واتساب: حدود الإرسال محافظة وبس للمشتركين
 * الموافقين. الجلسة محفوظة بمجلد البرنامج (ملف المستخدم بويندوز).
 */
class WwebjsProvider extends Provider {
  constructor({ dataDir, log = () => {}, qrToDataUrl = null, puppeteerLoader = null, browsers = null } = {}) {
    super();
    this.puppeteerLoader = puppeteerLoader || (() => require('puppeteer'));
    this.browserList = browsers;
    this.diag = null;
    this.watchdog = null;
    this.lockRetries = 0;
    this.orphanRun = null;
    this.platform = undefined;
    this.dataDir = dataDir;
    this.log = log;
    this.qrToDataUrl = qrToDataUrl;
    this.client = null;
    this.stopped = true;
    this.retry = 0;
    this.timer = null;
    this.browser = findBrowser();
    this.chosen = null;
  }

  get kind() { return 'whatsapp-web'; }
  get receipts() { return { delivery: true, read: true }; }

  async start() {
    this.stopped = false;
    const list = this.browserList || listBrowsers();
    if (!list.length) {
      this._fail('no_browser', new Error('no Edge/Chrome found'), { title: 'لم يُعثر على Edge أو Chrome', fix: 'ثبّت Microsoft Edge أو Google Chrome ثم أعد تشغيل الاتصال.' });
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
    this.setState('disconnected', { detail: 'جاري فحص المتصفح وتشغيل واتساب ويب…' });
    const sessionDir = path.join(this.dataDir, 'wa-session');
    const killed = await killOrphans(sessionDir, { run: this.orphanRun, platform: this.platform }).catch(() => []);
    if (killed.length) { this.log('warn', `killed orphan browser processes holding the WhatsApp session: ${killed.join(',')}`); await new Promise((r) => setTimeout(r, 1500)); }
    const removed = cleanStaleLocks(sessionDir);
    if (removed.length) this.log('info', `removed stale browser locks: ${removed.join(',')}`);
    if (!this.chosen) {
      const probe = await this.probe();
      if (!probe.chosen) {
        const last = probe.attempts[probe.attempts.length - 1];
        this._fail('browser_launch', new Error(last ? last.error : 'no attempts'), { attempts: probe.attempts });
        this.setState('disconnected', { detail: `تعذر تشغيل المتصفح: ${this.diag.title}. ${this.diag.fix}` });
        this._scheduleReconnect();
        return;
      }
      this.chosen = probe.chosen;
    }
    const ch = this.chosen;
    const client = createClient(Client, {
      authStrategy: new LocalAuth({ clientId: 'milano', dataPath: sessionDir }),
      puppeteer: {
        executablePath: ch.exe,
        headless: ch.strategy.headless,
        pipe: ch.strategy.pipe,
        args: ch.strategy.args,
        protocolTimeout: 180000,
      },
      takeoverOnConflict: false,
    });
    clearTimeout(this.watchdog);
    this.watchdog = setTimeout(() => {
      if (this.stopped || this.info.state !== 'disconnected') return;
      this._fail('no_qr_timeout', new Error('no QR or ready within 120s'), { browser: ch.exe, version: ch.version });
      this.chosen = null;
      this._scheduleReconnect();
    }, 120000);
    client.on('loading_screen', (pct, msg) => this.log('info', `whatsapp loading ${pct}% ${msg || ''}`));
    this.client = client;

    client.on('qr', async (qr) => {
      this.retry = 0;
      clearTimeout(this.watchdog);
      this.diag = null; this.lockRetries = 0;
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
      clearTimeout(this.watchdog);
      this.diag = null; this.lockRetries = 0;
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
      this._fail('initialize', e, { browser: ch.exe, version: ch.version, strategy: ch.strategy.name });
      this.setState('disconnected', { detail: `تعذر تشغيل واتساب ويب: ${this.diag.title}. ${this.diag.fix}` });
      this.chosen = null; // يعاد فحص المتصفح بالمحاولة القادمة
      if (this.diag.code === 'profile_locked' && this.lockRetries < 3 && !this.stopped) {
        // متصفح يتيم ماسك الجلسة: _init التالي يقتله وينظف الأقفال؛ نعيد خلال ثوانٍ لا بعد 5 دقائق
        this.lockRetries += 1;
        this.log('warn', `profile locked by an old browser; retrying now (${this.lockRetries}/3)`);
        clearTimeout(this.timer);
        this.timer = setTimeout(() => { if (!this.stopped) this._init().catch(() => {}); }, 2500);
        return;
      }
      this._scheduleReconnect();
    }
  }

  /** فحص تشغيل المتصفح فعلياً (يُستعمل داخلياً ومن زر «فحص المتصفح»). */
  async probe() {
    let puppeteer;
    try { puppeteer = this.puppeteerLoader(); } catch (e) {
      const a = [{ exe: '-', strategy: '-', ok: false, error: `puppeteer: ${String(e.message).split('\n')[0]}` }];
      return { chosen: null, attempts: a };
    }
    const list = this.browserList || listBrowsers();
    return probeLaunch({ puppeteer, browsers: list, strategies: STRATEGIES, log: this.log });
  }

  /** يسجّل سبب الفشل الكامل (ملف تشخيص + سجل) بدون أرقام أو رموز. */
  _fail(stage, err, extra = {}) {
    const msg = String(err && err.message || err);
    const cls = classifyError(msg);
    this.diag = {
      at: new Date().toISOString(), stage, code: extra.code || cls.code,
      title: extra.title || cls.title, fix: extra.fix || cls.fix, message: msg.split('\n')[0].slice(0, 400),
      stack: String(err && err.stack || '').split('\n').slice(0, 6).join('\n'),
      browser: extra.browser || null, version: extra.version || null, strategy: extra.strategy || null,
      attempts: extra.attempts || null, platform: process.platform, node: process.version, retry: this.retry,
    };
    this.log('error', `whatsapp ${stage} failed [${this.diag.code}]: ${this.diag.message}`);
    writeDiagnostics(this.dataDir, this.diag);
  }

  diagnostics() { return this.diag; }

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
    clearTimeout(this.watchdog);
    try { if (this.client) await this.client.destroy(); } catch (_) { /* ignore */ }
    this.client = null;
    await killOrphans(path.join(this.dataDir, 'wa-session'), { run: this.orphanRun, platform: this.platform }).catch(() => []);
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

module.exports = { WwebjsProvider, createClient, findBrowser };
