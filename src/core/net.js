'use strict';
const os = require('node:os');
const net = require('node:net');
const { execFile } = require('node:child_process');

const PORT = 8765;

/** عناوين مسموحة فقط: الجهاز نفسه + الشبكات الخاصة + Tailscale (CGNAT 100.64/10). كل غيرها يُرفض. */
function ipv4Of(addr) {
  if (!addr) return '';
  const a = String(addr);
  if (a.startsWith('::ffff:')) return a.slice(7);
  return a;
}

function isAllowedRemote(addr) {
  const a = ipv4Of(addr);
  if (a === '::1' || a === '127.0.0.1' || a.startsWith('127.')) return true;
  const m = /^(\d+)\.(\d+)\.(\d+)\.(\d+)$/.exec(a);
  if (!m) {
    // IPv6: نسمح فقط بـ link-local/ULA (fe80::/10, fc00::/7)
    const l = a.toLowerCase();
    return l.startsWith('fe8') || l.startsWith('fe9') || l.startsWith('fea') || l.startsWith('feb') || l.startsWith('fc') || l.startsWith('fd');
  }
  const [o1, o2] = [Number(m[1]), Number(m[2])];
  if (o1 === 10) return true;
  if (o1 === 172 && o2 >= 16 && o2 <= 31) return true;
  if (o1 === 192 && o2 === 168) return true;
  if (o1 === 169 && o2 === 254) return true;
  if (o1 === 100 && o2 >= 64 && o2 <= 127) return true; // Tailscale
  return false;
}

const VIRTUAL = /(vEthernet|Hyper-V|VirtualBox|VMware|WSL|Loopback|Docker|vboxnet|vmnet|Npcap|TAP-|Bluetooth)/i;

/** عناوين الشبكة المحلية الحقيقية (Wi-Fi/Ethernet)، الأفضل أولاً. */
function lanAddresses(ifaces = os.networkInterfaces()) {
  const out = [];
  for (const [name, list] of Object.entries(ifaces || {})) {
    for (const i of list || []) {
      if (i.family !== 'IPv4' && i.family !== 4) continue;
      if (i.internal) continue;
      const a = i.address;
      const tailscale = /^100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\./.test(a) || /tailscale/i.test(name);
      if (!isAllowedRemote(a) || a.startsWith('169.254.')) continue;
      out.push({ name, address: a, tailscale, virtual: VIRTUAL.test(name) });
    }
  }
  const score = (x) => (x.tailscale ? 2 : 0) + (x.virtual ? 4 : 0) + (/wi-?fi|wlan|wireless/i.test(x.name) ? 0 : 1) + (x.address.startsWith('192.168.') ? 0 : 1);
  return out.sort((a, b) => score(a) - score(b));
}

/** يفحص إذا المنفذ مشغول (قبل التشغيل) — يرجع null إذا متاح أو رمز الخطأ. */
function probePort(port = PORT, host = '0.0.0.0') {
  return new Promise((resolve) => {
    const s = net.createServer();
    s.once('error', (e) => resolve(e.code || 'error'));
    s.once('listening', () => s.close(() => resolve(null)));
    s.listen(port, host);
  });
}

function run(cmd, args, timeout = 8000) {
  return new Promise((resolve) => {
    execFile(cmd, args, { timeout, windowsHide: true, encoding: 'utf8' }, (err, stdout, stderr) => {
      resolve({ ok: !err, code: err ? err.code : 0, out: String(stdout || ''), err: String(stderr || '') });
    });
  });
}

function ps(script, timeout = 10000) {
  return run('powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', script], timeout);
}

const RULE_NAME = 'MILANO Connect Gateway';

/** فحص ويندوز: جدار الحماية، تصنيف الشبكة، PortProxy قديم، العملية الماسكة للمنفذ. */
async function windowsChecks(port = PORT) {
  if (process.platform !== 'win32') return { platform: process.platform };
  const [rule, profiles, proxy, owner] = await Promise.all([
    ps(`$r = Get-NetFirewallRule -DisplayName '${RULE_NAME}' -ErrorAction SilentlyContinue | Where-Object { $_.Enabled -eq 'True' -and $_.Direction -eq 'Inbound' -and $_.Action -eq 'Allow' }; if ($r) { ($r | Get-NetFirewallPortFilter | Select-Object -ExpandProperty LocalPort) -join ','; ' |'; ($r | Select-Object -ExpandProperty Profile) -join ',' } else { 'NONE' }`),
    ps('Get-NetConnectionProfile | ForEach-Object { "$($_.InterfaceAlias)|$($_.NetworkCategory)" }'),
    run('netsh', ['interface', 'portproxy', 'show', 'v4tov4']),
    ps(`$c = Get-NetTCPConnection -LocalPort ${port} -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1; if ($c) { (Get-Process -Id $c.OwningProcess).ProcessName + '|' + $c.OwningProcess + '|' + $c.LocalAddress } else { 'FREE' }`),
  ]);
  const ruleOut = rule.out.trim();
  const firewall = ruleOut === 'NONE' || !rule.ok
    ? { present: false }
    : (() => {
      const [ports, prof] = ruleOut.split('|').map((x) => x.trim());
      return { present: true, ports, profiles: prof, coversPort: ports.split(',').some((p) => p.trim() === String(port) || p.trim() === 'Any') };
    })();
  const nets = profiles.out.trim().split(/\r?\n/).filter(Boolean).map((l) => {
    const [alias, category] = l.split('|');
    return { alias, category };
  });
  const proxies = proxy.out.split(/\r?\n/).map((l) => l.trim().split(/\s+/)).filter((p) => p.length === 4 && /^\d+$/.test(p[1]))
    .map(([la, lp, ca, cp]) => ({ listenAddress: la, listenPort: Number(lp), connectAddress: ca, connectPort: Number(cp) }));
  const ownerOut = owner.out.trim();
  const portOwner = ownerOut && ownerOut !== 'FREE' ? (() => { const [name, pid, addr] = ownerOut.split('|'); return { name, pid: Number(pid), address: addr }; })() : null;
  return { platform: 'win32', firewall, networks: nets, portProxies: proxies, portOwner };
}

/** هل قاعدة PortProxy تخص البرنامج القديم (8765 → 127.0.0.1:8765)؟ غيرها ما نلمسه أبداً. */
function isOurOldProxy(p, port = PORT) {
  return p.listenPort === port && (p.connectAddress === '127.0.0.1' || p.connectAddress === 'localhost') && p.connectPort === port;
}

/**
 * تشخيص بالسبب الحقيقي، بالعراقي. [listening] = هل السيرفر شغّال، [selfOwner] = PID البرنامج.
 * يرجع قائمة مشاكل {code, text, fix} بالأولوية.
 */
function diagnose({ listening, bindError, lan, win, selfPids = [] }) {
  const issues = [];
  if (bindError === 'EADDRINUSE') {
    const o = win && win.portOwner;
    issues.push({ code: 'port_in_use', text: o ? `المنفذ ${PORT} ماسكه برنامج ثاني (${o.name}، رقم ${o.pid}).` : `المنفذ ${PORT} مشغول ببرنامج ثاني.`, fix: o && /milano|gateway|node|electron/i.test(o.name) ? 'سكّر النسخة القديمة من MILANO Gateway من مدير المهام، أو اضغط «إصلاح»' : 'سكّر البرنامج الماسك للمنفذ أو غيّر المنفذ من الإعدادات' });
  } else if (bindError) {
    issues.push({ code: 'bind_failed', text: `السيرفر ما كدر يشتغل (${bindError}).`, fix: 'أعد تشغيل البرنامج' });
  }
  if (!lan.length) issues.push({ code: 'no_lan', text: 'الحاسبة مو مربوطة بأي شبكة محلية (Wi-Fi أو كيبل).', fix: 'اربط الحاسبة بنفس شبكة الآيفون' });
  if (win && win.platform === 'win32') {
    if (!win.firewall.present) issues.push({ code: 'firewall_missing', text: 'جدار حماية ويندوز يمنع الآيفون يوصل للبرنامج (ماكو قاعدة سماح).', fix: 'اضغط «إصلاح الشبكة» (يطلب موافقة المسؤول مرة وحدة، للشبكات الخاصة فقط)' });
    else if (!win.firewall.coversPort) issues.push({ code: 'firewall_port', text: `قاعدة جدار الحماية موجودة بس مو على المنفذ ${PORT}.`, fix: 'اضغط «إصلاح الشبكة»' });
    else if (!/Private|Any/i.test(win.firewall.profiles || '')) issues.push({ code: 'firewall_profile', text: 'قاعدة جدار الحماية مو مفعّلة للشبكة الخاصة.', fix: 'اضغط «إصلاح الشبكة»' });
    const pub = (win.networks || []).filter((n) => /Public/i.test(n.category));
    if (pub.length) issues.push({ code: 'network_public', text: `ويندوز معتبر الشبكة «${pub.map((n) => n.alias).join('، ')}» عامة (Public)، فيمنع الأجهزة الثانية.`, fix: 'إذا هاي شبكة البيت/الشغل: اضغط «اعتبرها شبكة خاصة» (يطلب موافقة)' });
    const old = (win.portProxies || []).filter((p) => isOurOldProxy(p));
    if (old.length) issues.push({ code: 'old_portproxy', text: 'أكو تحويل منافذ (PortProxy) قديم من النسخة السابقة يتعارض ويه البرنامج.', fix: 'اضغط «إصلاح الشبكة» حتى ينشال' });
    const owner = win.portOwner;
    if (owner && listening && !selfPids.includes(owner.pid) && !/svchost|iphlpsvc/i.test(owner.name)) {
      issues.push({ code: 'port_other_owner', text: `المنفذ ${PORT} ماسكه ${owner.name}.`, fix: 'سكّره من مدير المهام' });
    }
    if (owner && /svchost|iphlpsvc/i.test(owner.name)) issues.push({ code: 'port_proxy_owner', text: `خدمة تحويل المنافذ بويندوز ماسكة المنفذ ${PORT} (من النسخة القديمة).`, fix: 'اضغط «إصلاح الشبكة»' });
  }
  return issues;
}

/** Tailscale: مثبت؟ مربوط؟ الاسم والـ HTTPS (serve). */
async function tailscaleInfo() {
  const exe = process.platform === 'win32' ? 'C:\\Program Files\\Tailscale\\tailscale.exe' : 'tailscale';
  const st = await run(exe, ['status', '--json'], 6000);
  if (!st.ok) return { installed: st.code !== 'ENOENT', running: false };
  try {
    const j = JSON.parse(st.out);
    const self = j.Self || {};
    const dns = String(self.DNSName || '').replace(/\.$/, '');
    const serve = await run(exe, ['serve', 'status', '--json'], 6000);
    let https = false;
    try { const sj = JSON.parse(serve.out || '{}'); https = !!(sj.TCP && (sj.TCP['443'] || sj.TCP[443]) && sj.TCP['443'].HTTPS); } catch (_) { https = /https:\/\//.test(serve.out); }
    return { installed: true, running: j.BackendState === 'Running', dnsName: dns, ips: self.TailscaleIPs || [], https, url: dns ? `https://${dns}` : null };
  } catch (_) {
    return { installed: true, running: false };
  }
}

async function tailscaleServe(port = PORT) {
  const exe = process.platform === 'win32' ? 'C:\\Program Files\\Tailscale\\tailscale.exe' : 'tailscale';
  return run(exe, ['serve', '--bg', '--https=443', `http://127.0.0.1:${port}`], 15000);
}

module.exports = { PORT, RULE_NAME, isAllowedRemote, lanAddresses, probePort, windowsChecks, isOurOldProxy, diagnose, tailscaleInfo, tailscaleServe, ps, run };
