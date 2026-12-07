'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { listBrowsers, STRATEGIES, classifyError, cleanStaleLocks, probeLaunch } = require('../src/providers/wa-launch');

function fakePuppeteer(rule) {
  const calls = [];
  return {
    calls,
    async launch(o) {
      calls.push(o);
      const r = rule(o, calls.length);
      if (r instanceof Error) throw r;
      return { version: async () => 'Edge/142.0', close: async () => {} };
    },
  };
}

test('probe: يجرّب الاستراتيجيات بالترتيب ويختار أول ناجح، ويسجّل كل محاولة', async () => {
  const p = fakePuppeteer((o, n) => (n < 3 ? new Error('Failed to launch the browser process!') : null));
  const r = await probeLaunch({ puppeteer: p, browsers: ['C:\\edge.exe'] });
  assert.equal(r.attempts.length, 3);
  assert.equal(r.attempts[0].ok, false);
  assert.equal(r.chosen.strategy.name, STRATEGIES[2].name);
  assert.ok(r.chosen.strategy.args.includes('--no-sandbox'));
  assert.ok(!STRATEGIES[0].args.includes('--no-sandbox'), 'الاستراتيجية الأولى بلا no-sandbox');
});

test('probe: ينتقل لمتصفح ثاني إذا فشل الأول بكل الاستراتيجيات', async () => {
  const p = fakePuppeteer((o) => (o.executablePath.includes('edge') ? new Error('spawn ENOENT') : null));
  const r = await probeLaunch({ puppeteer: p, browsers: ['C:\\edge.exe', 'C:\\chrome.exe'] });
  assert.equal(r.chosen.exe, 'C:\\chrome.exe');
  assert.equal(r.attempts.filter((a) => !a.ok).length, STRATEGIES.length);
});

test('probe: فشل الكل يعيد chosen=null مع أسباب، ولا يرمي', async () => {
  const p = fakePuppeteer(() => new Error('Target closed'));
  const r = await probeLaunch({ puppeteer: p, browsers: ['C:\\edge.exe'] });
  assert.equal(r.chosen, null);
  assert.equal(r.attempts.length, STRATEGIES.length);
  assert.ok(r.attempts.every((a) => a.error));
});

test('probe: يستعمل ملف مؤقت منفصل ولا يلمس جلسة واتساب', async () => {
  const p = fakePuppeteer(() => null);
  await probeLaunch({ puppeteer: p, browsers: ['x'] });
  const udd = p.calls[0].args.find((a) => a.startsWith('--user-data-dir='));
  assert.ok(udd && udd.includes('milano-probe-'));
  assert.ok(!fs.existsSync(udd.split('=')[1]), 'المؤقت يُحذف');
});

test('تصنيف الأخطاء لأسباب عربية مفهومة', () => {
  assert.equal(classifyError('Failed to launch the browser process! spawn C:\\x ENOENT').code, 'launch_failed');
  assert.equal(classifyError("Cannot find module 'puppeteer'").code, 'module_missing');
  assert.equal(classifyError('Navigation timeout of 30000 ms exceeded').code, 'timeout');
  assert.equal(classifyError('net::ERR_INTERNET_DISCONNECTED').code, 'network');
  assert.equal(classifyError('Protocol error (Target.setDiscoverTargets): Target closed').code, 'browser_crashed');
  assert.equal(classifyError('something odd').code, 'unknown');
  assert.ok(classifyError('x').fix.length > 5);
});

test('cleanStaleLocks يزيل الأقفال فقط ويبقي بيانات الجلسة', () => {
  const d = fs.mkdtempSync(path.join(os.tmpdir(), 'wa-sess-'));
  const prof = path.join(d, 'session-milano');
  fs.mkdirSync(path.join(prof, 'Default'), { recursive: true });
  fs.writeFileSync(path.join(prof, 'lockfile'), '');
  fs.writeFileSync(path.join(prof, 'DevToolsActivePort'), '1');
  fs.writeFileSync(path.join(prof, 'Default', 'Cookies'), 'keep');
  fs.writeFileSync(path.join(prof, 'Local State'), 'keep');
  const removed = cleanStaleLocks(d);
  assert.deepEqual(removed.sort(), ['DevToolsActivePort', 'lockfile']);
  assert.ok(fs.existsSync(path.join(prof, 'Default', 'Cookies')));
  assert.ok(fs.existsSync(path.join(prof, 'Local State')));
  fs.rmSync(d, { recursive: true, force: true });
});

test('listBrowsers: Edge قبل Chrome ويحترم MILANO_BROWSER وبلا تكرار', () => {
  const env = { ProgramFiles: 'C:\\P', 'ProgramFiles(x86)': 'C:\\P86', MILANO_BROWSER: 'D:\\custom.exe' };
  const all = new Set(['D:\\custom.exe', path.join('C:\\P86', 'Microsoft\\Edge\\Application\\msedge.exe'), path.join('C:\\P', 'Google\\Chrome\\Application\\chrome.exe')]);
  const l = listBrowsers(env, (p) => all.has(p));
  assert.equal(l[0], 'D:\\custom.exe');
  assert.ok(l[1].includes('msedge.exe'));
  assert.ok(l[2].includes('chrome.exe'));
  assert.equal(new Set(l).size, l.length);
});

test('WwebjsProvider: عند فشل المتصفح يسجّل تشخيصاً عربياً ويبقى غير متصل بدون QR وبلا إرسال', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'wa-prov-'));
  const { WwebjsProvider } = require('../src/providers/wwebjs');
  // مكتبة وهمية تمنع تحميل whatsapp-web.js الحقيقية
  const Module = require('node:module');
  const orig = Module._load;
  Module._load = function (req, ...a) {
    if (req === 'whatsapp-web.js') return { Client: class {}, LocalAuth: class {} };
    return orig.call(this, req, ...a);
  };
  try {
    const logs = [];
    const p = new WwebjsProvider({
      dataDir: dir, log: (l, m) => logs.push([l, m]), browsers: ['C:\\edge.exe'],
      puppeteerLoader: () => ({ launch: async () => { throw new Error('Failed to launch the browser process! ENOENT'); } }),
    });
    await p.start();
    clearTimeout(p.timer);
    await p.stop();
    assert.equal(p.info.state, 'disconnected');
    assert.match(p.detail(), /تعذر تشغيل المتصفح/);
    assert.equal(p.diagnostics().code, 'launch_failed');
    assert.equal(p.diagnostics().attempts.length, STRATEGIES.length);
    assert.ok(fs.existsSync(path.join(dir, 'wa-diagnostics.json')));
    await assert.rejects(() => p.send('9647700000000', 'x'), (e) => e.code === 'not_connected');
  } finally { Module._load = orig; fs.rmSync(dir, { recursive: true, force: true }); }
});

test('killOrphans: Windows runs PowerShell scoped to the session dir; parses pids; classify already-running', async () => {
  const { killOrphans, classifyError } = require('../src/providers/wa-launch');
  let seen;
  const pids = await killOrphans('C:\\Users\\U\\AppData\\Roaming\\MILANO Connect Gateway\\data\\wa-session', { platform: 'win32', run: async (cmd, args) => { seen = { cmd, script: args[args.length - 1] }; return { ok: true, out: '1234,5678\r\n' }; } });
  assert.deepEqual(pids, [1234, 5678]);
  assert.equal(seen.cmd, 'powershell.exe');
  assert.match(seen.script, /wa-session/);
  assert.match(seen.script, /msedge\|chrome/);
  assert.deepEqual(await killOrphans('x', { platform: 'win32', run: async () => ({ ok: true, out: '' }) }), []);
  assert.equal(classifyError('The browser is already running for C:\\x\\session-milano. Use a different `userDataDir`').code, 'profile_locked');
});
