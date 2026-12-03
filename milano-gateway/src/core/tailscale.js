'use strict';
// Tailscale Serve (HTTPS داخل الـ tailnet فقط). لا Funnel أبداً ولا فتح منافذ للإنترنت.
// الخادم يبقى على نفس المنفذ؛ Serve يمرّر https://<name>.ts.net → http://127.0.0.1:<port>.
const fs = require('node:fs');
const path = require('node:path');
const https = require('node:https');
const { execFile } = require('node:child_process');

function run(cmd, args, timeout = 8000) {
  return new Promise((resolve) => {
    execFile(cmd, args, { timeout, windowsHide: true, encoding: 'utf8' }, (err, stdout, stderr) => {
      resolve({ ok: !err, code: err ? err.code : 0, out: String(stdout || ''), err: String(stderr || '') });
    });
  });
}

/** مسارات tailscale بالترتيب؛ MILANO_TAILSCALE يتجاوزها. */
function candidates(env = process.env, platform = process.platform) {
  const list = [];
  if (env.MILANO_TAILSCALE) list.push(env.MILANO_TAILSCALE);
  if (platform === 'win32') {
    for (const b of [env.ProgramFiles || 'C:\\Program Files', env['ProgramFiles(x86)'] || 'C:\\Program Files (x86)', env.LOCALAPPDATA && path.join(env.LOCALAPPDATA, 'Programs')]) {
      if (b) list.push(path.join(b, 'Tailscale', 'tailscale.exe'));
    }
    list.push('tailscale.exe');
  } else {
    list.push('tailscale', '/usr/bin/tailscale', '/usr/local/bin/tailscale', '/Applications/Tailscale.app/Contents/MacOS/Tailscale');
  }
  return list;
}

async function findExe(runner = run, exists = fs.existsSync, env = process.env, platform = process.platform) {
  for (const c of candidates(env, platform)) {
    if (path.isAbsolute(c) && !exists(c)) continue;
    const r = await runner(c, ['version'], 5000);
    if (r.ok) return c;
  }
  return null;
}

function parseStatus(text) {
  const j = JSON.parse(text);
  const self = j.Self || {};
  const dns = String(self.DNSName || '').replace(/\.$/, '');
  return {
    backend: j.BackendState || 'Unknown',
    running: j.BackendState === 'Running',
    dnsName: dns,
    ips: self.TailscaleIPs || j.TailscaleIPs || [],
    // CertDomains غير فارغ فقط إذا HTTPS Certificates مفعّل لهذا الـ tailnet
    httpsCerts: Array.isArray(j.CertDomains) ? j.CertDomains.length > 0 : null,
    magicDNS: j.CurrentTailnet ? j.CurrentTailnet.MagicDNSEnabled !== false : null,
    tailnet: j.CurrentTailnet ? j.CurrentTailnet.Name || null : null,
  };
}

/** يحلل `serve status --json`: هل 443 يمرّر لمنفذنا؟ هل أي Funnel مفعّل؟ */
function parseServe(text, port) {
  let j = {};
  try { j = JSON.parse(text || '{}') || {}; } catch (_) { return { configured: false, ours: false, funnel: false, targets: [] }; }
  const targets = [];
  for (const [host, w] of Object.entries(j.Web || {})) {
    for (const [mount, h] of Object.entries((w && w.Handlers) || {})) if (h && h.Proxy) targets.push({ host, mount, proxy: h.Proxy });
  }
  const tcp443 = !!(j.TCP && j.TCP['443'] && j.TCP['443'].HTTPS);
  const ours = targets.some((t) => /:443$/.test(t.host) && t.mount === '/' && new RegExp(`^https?://(127\\.0\\.0\\.1|localhost|\\[::1\\]):${port}/?$`).test(t.proxy));
  const funnel = Object.values(j.AllowFunnel || {}).some(Boolean);
  return { configured: tcp443 && targets.length > 0, ours, funnel, targets };
}

function classifyError(text) {
  const t = String(text || '');
  if (/ENOENT|not recognized|no such file|cannot find/i.test(t)) return { code: 'not_installed', title: 'Tailscale غير منصّب', fix: 'نصّب Tailscale على الحاسبة وسجّل الدخول، ثم أعد المحاولة.' };
  if (/NeedsLogin|logged out|not logged in|NoState|Stopped/i.test(t)) return { code: 'not_running', title: 'Tailscale غير متصل', fix: 'افتح Tailscale على الحاسبة وسجّل الدخول (يجب أن تكون الحالة Connected).' };
  if (/https.*(not|isn't).*enabled|enable https|HTTPS cert|certificates? .*(not|disabled)|cert.*not.*available/i.test(t)) return { code: 'https_disabled', title: 'HTTPS Certificates غير مفعّل لشبكتك', fix: 'من لوحة Tailscale (login.tailscale.com/admin/dns): فعّل MagicDNS ثم «Enable HTTPS» (مرة واحدة)، ثم أعد المحاولة.' };
  if (/magicdns/i.test(t)) return { code: 'magicdns_off', title: 'MagicDNS غير مفعّل', fix: 'فعّل MagicDNS من لوحة Tailscale (DNS) ثم أعد المحاولة.' };
  if (/access denied|permission|operator|must be (an )?admin|requires? elevat/i.test(t)) return { code: 'permission', title: 'Tailscale رفض الأمر (صلاحيات)', fix: 'شغّل مرة واحدة في PowerShell كمسؤول: tailscale set --operator=%USERNAME% ثم أعد المحاولة.' };
  if (/already (in use|listening)|conflict|port.*in use/i.test(t)) return { code: 'port_conflict', title: 'المنفذ 443 عبر Tailscale مستخدم', fix: 'استعمل «إيقاف» ثم «إعداد»، أو راجع tailscale serve status.' };
  return { code: 'unknown', title: 'تعذّر إعداد Tailscale Serve', fix: 'افتح تشخيص الربط البعيد وأرسل النص.' };
}

function probeHttps(url, timeout = 8000) {
  return new Promise((resolve) => {
    // تحقق الشهادة الافتراضي مفعّل (لا rejectUnauthorized:false)
    const req = https.get(`${url}/health`, { timeout }, (res) => {
      let b = '';
      res.on('data', (d) => { b += d; if (b.length > 2000) req.destroy(); });
      res.on('end', () => {
        try { const j = JSON.parse(b); resolve(res.statusCode === 200 && j.name === 'MILANO Connect Gateway' ? { ok: true } : { ok: false, error: `HTTP ${res.statusCode}` }); } catch (_) { resolve({ ok: false, error: `HTTP ${res.statusCode} (ليس MILANO)` }); }
      });
    });
    req.on('timeout', () => { req.destroy(new Error('timeout')); });
    req.on('error', (e) => resolve({ ok: false, error: e.code || e.message }));
  });
}

/** حالة كاملة: مثبت؟ شغّال؟ Serve مضبوط لمنفذنا؟ الرابط الصحيح؟ */
async function info(port = 8765, deps = {}) {
  const runner = deps.run || run;
  const exe = deps.exe !== undefined ? deps.exe : await findExe(runner, deps.exists, deps.env, deps.platform);
  if (!exe) return { installed: false, running: false, ...classifyError('ENOENT') };
  const st = await runner(exe, ['status', '--json'], 8000);
  let s;
  try { s = parseStatus(st.out); } catch (_) { return { installed: true, running: false, exe, ...classifyError(st.err || st.out || 'NeedsLogin'), raw: (st.err || st.out).slice(0, 300) }; }
  const sv = await runner(exe, ['serve', 'status', '--json'], 8000);
  const serve = parseServe(sv.out, port);
  const url = s.dnsName ? `https://${s.dnsName}` : null;
  return { installed: true, exe, ...s, serve, https: serve.ours, funnel: serve.funnel, url, port };
}

async function enable(port = 8765, deps = {}) {
  const runner = deps.run || run;
  const i = await info(port, deps);
  if (!i.installed) return { ok: false, ...classifyError('ENOENT') };
  if (!i.running) return { ok: false, ...classifyError('NeedsLogin') };
  if (!i.dnsName) return { ok: false, ...classifyError('MagicDNS') };
  const log = [];
  if (i.funnel) { // لا نسمح بتعريض الخدمة للإنترنت
    const f = await runner(i.exe, ['funnel', '--https=443', 'off'], 15000);
    log.push(`funnel off: ${f.ok ? 'ok' : (f.err || f.out).slice(0, 200)}`);
  }
  // لا نستبدل Serve موجود يشير لوجهة أخرى بصمت
  if (i.serve.configured && !i.serve.ours) {
    return { ok: false, code: 'serve_other', title: 'Tailscale Serve مضبوط لوجهة أخرى على 443', fix: 'لا أغيّره تلقائياً. إن أردت استبداله: نفّذ tailscale serve reset ثم اضغط «إعداد» مرة ثانية.', url: i.url, log };
  }
  const r = await runner(i.exe, ['serve', '--bg', '--https=443', `http://127.0.0.1:${port}`], 20000);
  log.push(`serve: ${r.ok ? 'ok' : (r.err || r.out).slice(0, 300)}`);
  if (!r.ok) return { ok: false, ...classifyError(`${r.err}\n${r.out}`), detail: (r.err || r.out).slice(0, 400), log };
  const after = await info(port, deps);
  if (!after.https) return { ok: false, code: 'not_applied', title: 'نُفّذ الأمر لكن Serve لا يشير لمنفذ البرنامج', fix: 'راجع tailscale serve status.', url: i.url, log };
  const v = await (deps.probe || probeHttps)(after.url);
  log.push(`verify: ${v.ok ? 'ok' : v.error}`);
  return { ok: true, url: after.url, verified: v.ok, verifyError: v.ok ? null : v.error, funnel: !!after.funnel, log };
}

async function disable(port = 8765, deps = {}) {
  const runner = deps.run || run;
  const i = await info(port, deps);
  if (!i.installed) return { ok: false, ...classifyError('ENOENT') };
  if (!i.serve || !i.serve.ours) return { ok: true, note: 'لا يوجد ربط خاص بالبرنامج لإيقافه.' };
  const r = await runner(i.exe, ['serve', '--https=443', 'off'], 15000);
  return r.ok ? { ok: true } : { ok: false, ...classifyError(`${r.err}\n${r.out}`), detail: (r.err || r.out).slice(0, 300) };
}

module.exports = { candidates, findExe, parseStatus, parseServe, classifyError, probeHttps, info, enable, disable, run };
