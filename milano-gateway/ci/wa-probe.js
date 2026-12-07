'use strict';
// فحص فعلي لمحرك المتصفح + مكتبة واتساب (بلا إرسال، بلا ربط رقم، جلسة مؤقتة تُحذف).
// 1) probeLaunch بنفس منطق البرنامج  2) Client.initialize حتى حدث QR (أو انتهاء المهلة).
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { listBrowsers, probeLaunch, STRATEGIES } = require('../src/providers/wa-launch');
const { createClient } = require('../src/providers/wwebjs');

(async () => {
  const out = { puppeteer: null, wwebjs: null, browsers: [], probe: null, qr: null };
  out.puppeteer = require('puppeteer/package.json').version;
  out.wwebjs = require('whatsapp-web.js/package.json').version;
  const extra = process.platform === 'darwin' ? ['/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge'] : [];
  out.browsers = [...new Set([...listBrowsers(), ...extra.filter((p) => fs.existsSync(p))])];
  if (!out.browsers.length) { out.probe = 'no-browser-on-this-machine'; console.log(JSON.stringify(out, null, 2)); process.exit(0); }
  const r = await probeLaunch({ puppeteer: require('puppeteer'), browsers: out.browsers, strategies: STRATEGIES, log: (l, m) => console.log(l, m) });
  out.probe = r.chosen ? { ok: true, exe: r.chosen.exe, version: r.chosen.version, strategy: r.chosen.strategy.name } : { ok: false, attempts: r.attempts };
  if (r.chosen) {
    const { Client, LocalAuth } = require('whatsapp-web.js');
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'wa-qr-'));
    const ch = r.chosen;
    const client = createClient(Client, {
      authStrategy: new LocalAuth({ clientId: 'probe', dataPath: dir }),
      puppeteer: { executablePath: ch.exe, headless: ch.strategy.headless, pipe: ch.strategy.pipe, args: ch.strategy.args, protocolTimeout: 120000 },
    });
    out.qr = await new Promise((resolve) => {
      const t = setTimeout(() => resolve('timeout-90s (لا QR؛ غالباً لا إنترنت بجهاز البناء)'), 90000);
      client.on('qr', () => { clearTimeout(t); resolve('QR emitted'); });
      client.on('ready', () => { clearTimeout(t); resolve('ready?!'); });
      client.initialize().catch((e) => { clearTimeout(t); resolve(`init error: ${String(e.message).split('\n')[0]}`); });
    });
    try { await client.destroy(); } catch (_) { /* ignore */ }
    fs.rmSync(dir, { recursive: true, force: true });
  }
  console.log(JSON.stringify(out, null, 2));
  process.exit(out.probe && out.probe.ok === false ? 2 : 0);
})().catch((e) => { console.error('probe crashed:', e); process.exit(3); });
