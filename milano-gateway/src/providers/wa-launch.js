'use strict';
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

/** كل المتصفحات المثبتة (Edge ثم Chrome) بالترتيب؛ MILANO_BROWSER أولاً إن وُجد. */
function listBrowsers(env = process.env, exists = (p) => { try { return fs.statSync(p).isFile(); } catch (_) { return false; } }) {
  const pf86 = env['ProgramFiles(x86)'] || 'C:\\Program Files (x86)';
  const pf = env.ProgramFiles || 'C:\\Program Files';
  const c = [
    env.MILANO_BROWSER,
    path.join(pf86, 'Microsoft\\Edge\\Application\\msedge.exe'),
    path.join(pf, 'Microsoft\\Edge\\Application\\msedge.exe'),
    path.join(pf, 'Google\\Chrome\\Application\\chrome.exe'),
    path.join(pf86, 'Google\\Chrome\\Application\\chrome.exe'),
    env.LOCALAPPDATA ? path.join(env.LOCALAPPDATA, 'Google\\Chrome\\Application\\chrome.exe') : null,
    '/usr/bin/chromium', '/usr/bin/chromium-browser', '/usr/bin/google-chrome',
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  ].filter(Boolean);
  return [...new Set(c)].filter(exists);
}

/** استراتيجيات التشغيل بالترتيب: الأكثر أماناً أولاً، و --no-sandbox آخر حل فقط. */
const STRATEGIES = [
  { name: 'default', headless: true, pipe: false, args: ['--disable-extensions', '--no-first-run', '--no-default-browser-check'] },
  { name: 'pipe', headless: true, pipe: true, args: ['--disable-extensions', '--no-first-run', '--no-default-browser-check', '--disable-gpu'] },
  { name: 'no-sandbox', headless: true, pipe: false, args: ['--disable-extensions', '--no-first-run', '--no-default-browser-check', '--disable-gpu', '--disable-dev-shm-usage', '--no-sandbox'] },
];

/** تحويل رسالة الخطأ لسبب مفهوم + حل مقترح (عربي). */
function classifyError(message) {
  const m = String(message || '');
  const rules = [
    [/Cannot find module|MODULE_NOT_FOUND/i, 'module_missing', 'ملف ناقص داخل النسخة المثبتة', 'أعد تثبيت البرنامج (لا يحذف البيانات).'],
    [/Failed to launch|spawn .* (ENOENT|EACCES|EPERM)|ENOENT|EACCES|EPERM|not found/i, 'launch_failed', 'تعذر تشغيل المتصفح', 'تأكد أن Edge أو Chrome يفتح يدوياً، وأن مضاد الفيروسات لا يمنعه.'],
    [/already running for|browser is already running|profile.*in use|SingletonLock|user data directory is already in use|lockfile/i, 'profile_locked', 'ملف جلسة واتساب مقفل بعملية قديمة', 'إذا استمر القفل، أغلق عملية MILANO المرتبطة بهذه الجلسة أو أعد تشغيل Windows.'],
    [/Target closed|Protocol error|Browser closed|Connection closed|socket hang up|exited|crash/i, 'browser_crashed', 'المتصفح أُغلق فور تشغيله', 'غالباً تعارض صلاحيات أو مضاد فيروسات؛ جرّب استراتيجية بديلة (تلقائياً) أو حدّث Edge.'],
    [/timeout|timed out|Navigation/i, 'timeout', 'انتهت المهلة أثناء تحميل واتساب ويب', 'تحقق من الإنترنت والوقت والتاريخ بالحاسبة، وأن web.whatsapp.com غير محجوب.'],
    [/net::ERR|ERR_INTERNET|ERR_NAME|ERR_CONNECTION|ENOTFOUND|EAI_AGAIN/i, 'network', 'لا يوجد اتصال بواتساب ويب', 'تحقق من الإنترنت أو الـ DNS/Proxy.'],
    [/Execution context|evaluation failed|window\.Store|is not a function|undefined/i, 'wa_changed', 'واتساب غيّر صفحته ومكتبة الربط لا تتوافق', 'حدّث البرنامج لنسخة أحدث.'],
  ];
  for (const [re, code, title, fix] of rules) if (re.test(m)) return { code, title, fix };
  return { code: 'unknown', title: 'خطأ غير معروف', fix: 'انسخ التشخيص من الإعدادات وأرسله للدعم.' };
}

/** يزيل ملفات القفل المعلّقة من مجلد جلسة المتصفح دون المساس ببيانات الجلسة. */
function cleanStaleLocks(sessionDir) {
  const removed = [];
  const names = ['lockfile', 'SingletonLock', 'SingletonCookie', 'SingletonSocket', 'DevToolsActivePort'];
  const walk = (dir, depth) => {
    let ents = [];
    try { ents = fs.readdirSync(dir, { withFileTypes: true }); } catch (_) { return; }
    for (const e of ents) {
      const p = path.join(dir, e.name);
      if (e.isFile() || e.isSymbolicLink()) {
        if (names.includes(e.name)) { try { fs.rmSync(p, { force: true }); removed.push(e.name); } catch (_) { /* ignore */ } }
      } else if (e.isDirectory() && depth < 2) walk(p, depth + 1);
    }
  };
  walk(sessionDir, 0);
  return removed;
}

/**
 * يجرّب تشغيل المتصفح فعلياً (متصفح × استراتيجية) بملف مؤقت ويغلقه.
 * يعيد {chosen|null, attempts[]}. لا يلمس جلسة واتساب ولا يفتح واتساب.
 */
async function probeLaunch({ puppeteer, browsers, strategies = STRATEGIES, timeoutMs = 30000, log = () => {} }) {
  const attempts = [];
  for (const exe of browsers) {
    for (const s of strategies) {
      const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'milano-probe-'));
      const t0 = Date.now();
      let browser = null;
      try {
        browser = await puppeteer.launch({
          executablePath: exe, headless: s.headless, pipe: s.pipe, args: [...s.args, `--user-data-dir=${tmp}`], timeout: timeoutMs,
        });
        const version = await browser.version();
        attempts.push({ exe, strategy: s.name, ok: true, version, ms: Date.now() - t0 });
        log('info', `browser probe ok: ${path.basename(exe)} ${version} [${s.name}]`);
        return { chosen: { exe, strategy: s, version }, attempts };
      } catch (e) {
        const msg = String(e && e.message || e).split('\n')[0].slice(0, 300);
        attempts.push({ exe, strategy: s.name, ok: false, error: msg, ms: Date.now() - t0 });
        log('warn', `browser probe failed: ${path.basename(exe)} [${s.name}]: ${msg}`);
      } finally {
        try { if (browser) await browser.close(); } catch (_) { /* ignore */ }
        try { fs.rmSync(tmp, { recursive: true, force: true }); } catch (_) { /* ignore */ }
      }
    }
  }
  return { chosen: null, attempts };
}

function writeDiagnostics(dataDir, diag) {
  try { fs.writeFileSync(path.join(dataDir, 'wa-diagnostics.json'), JSON.stringify(diag, null, 2)); } catch (_) { /* ignore */ }
}

/**
 * يقتل فقط عمليات المتصفح اليتيمة التي تمسك مجلد جلسة واتساب (سطر أوامرها يحتوي مسار الجلسة بالضبط).
 * لا يمس Edge/Chrome العادي للمستخدم. سبب «The browser is already running for …».
 */
async function killOrphans(sessionDir, deps = {}) {
  const platform = deps.platform || process.platform;
  const run = deps.run || ((cmd, args, t) => new Promise((resolve) => {
    require('node:child_process').execFile(cmd, args, { timeout: t || 15000, windowsHide: true, encoding: 'utf8' }, (err, out) => resolve({ ok: !err, out: String(out || '') }));
  }));
  if (!sessionDir) return [];
  if (platform === 'win32') {
    const q = String(sessionDir).replace(/'/g, "''");
    const script = [
      `$d=[regex]::Escape([IO.Path]::Combine('${q}','session-milano'))`,
      `$profile='(?:^|\\s)(?:"--user-data-dir='+$d+'"|--user-data-dir="'+$d+'"|--user-data-dir='+$d+')(?=\\s|$)'`,
      '$k=@()',
      `Get-CimInstance Win32_Process | Where-Object {
        $_.Name -match '^(msedge|chrome)\\.exe$' -and $_.CommandLine -match $profile -and
        $_.CommandLine -notmatch '(?:^|\\s)"?--type='
      } | ForEach-Object {
        $p=$_
        if (!(Get-CimInstance Win32_Process -Filter "ProcessId=$($p.ParentProcessId)")) {
          $latest=Get-CimInstance Win32_Process -Filter "ProcessId=$($p.ProcessId)"
          if ($latest -and $latest.CreationDate -eq $p.CreationDate -and $latest.CommandLine -eq $p.CommandLine) {
            Stop-Process -Id $p.ProcessId -ErrorAction SilentlyContinue
            if ($?) { $k += $p.ProcessId }
          }
        }
      }`,
      "$k -join ','",
    ].join('\n');
    const r = await run('powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', script], 20000);
    return String(r.out || '').trim().split(',').filter((x) => /^\d+$/.test(x)).map(Number);
  }
  return [];
}

module.exports = { killOrphans, listBrowsers, STRATEGIES, classifyError, cleanStaleLocks, probeLaunch, writeDiagnostics };
