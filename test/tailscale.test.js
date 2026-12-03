'use strict';
const test = require('node:test');
const assert = require('node:assert');
const path = require('node:path');
const T = require('../src/core/tailscale');

const STATUS = JSON.stringify({ BackendState: 'Running', Self: { DNSName: 'pc.tail1234.ts.net.', TailscaleIPs: ['100.118.7.51'] }, CertDomains: ['pc.tail1234.ts.net'], CurrentTailnet: { Name: 'x', MagicDNSEnabled: true } });
const SERVE_OURS = JSON.stringify({ TCP: { 443: { HTTPS: true } }, Web: { 'pc.tail1234.ts.net:443': { Handlers: { '/': { Proxy: 'http://127.0.0.1:8765' } } } } });

function fakeRun(state) {
  const calls = [];
  const fn = async (exe, args) => {
    calls.push(args.join(' '));
    const a = args.join(' ');
    if (a === 'status --json') return { ok: true, out: STATUS, err: '' };
    if (a === 'serve status --json') return { ok: true, out: state.serve, err: '' };
    if (a.startsWith('serve --bg')) { if (state.fail) return { ok: false, out: '', err: state.fail }; state.serve = SERVE_OURS; return { ok: true, out: '', err: '' }; }
    if (a.startsWith('funnel')) { state.funnelOff = true; state.serve = state.serve.replace('AllowFunnel', 'x'); return { ok: true, out: '', err: '' }; }
    if (a === 'serve --https=443 off') { state.serve = '{}'; return { ok: true, out: '', err: '' }; }
    return { ok: true, out: '', err: '' };
  };
  fn.calls = calls;
  return fn;
}

test('parseServe: ours / other target / funnel', () => {
  assert.equal(T.parseServe(SERVE_OURS, 8765).ours, true);
  assert.equal(T.parseServe(SERVE_OURS, 9999).ours, false);
  const other = JSON.stringify({ TCP: { 443: { HTTPS: true } }, Web: { 'h:443': { Handlers: { '/': { Proxy: 'http://127.0.0.1:3000' } } } } });
  const o = T.parseServe(other, 8765);
  assert.equal(o.configured, true); assert.equal(o.ours, false);
  assert.equal(T.parseServe(JSON.stringify({ AllowFunnel: { 'h:443': true } }), 8765).funnel, true);
  assert.equal(T.parseServe('garbage', 8765).configured, false);
});

test('parseStatus strips trailing dot and reads cert domains', () => {
  const s = T.parseStatus(STATUS);
  assert.equal(s.dnsName, 'pc.tail1234.ts.net'); assert.equal(s.running, true); assert.equal(s.httpsCerts, true);
  assert.deepEqual(s.ips, ['100.118.7.51']);
});

test('enable: runs serve (never funnel on), verifies, returns https url', async () => {
  const st = { serve: '{}' }; const r = fakeRun(st);
  const out = await T.enable(8765, { run: r, exe: 'ts', probe: async () => ({ ok: true }) });
  assert.equal(out.ok, true); assert.equal(out.url, 'https://pc.tail1234.ts.net'); assert.equal(out.verified, true);
  assert.ok(r.calls.includes('serve --bg --https=443 http://127.0.0.1:8765'));
  assert.ok(!r.calls.some((c) => /^funnel (?!.*off)/.test(c)), 'never enables funnel');
});

test('enable: turns an active Funnel OFF and never uses it', async () => {
  const st = { serve: JSON.stringify({ AllowFunnel: { 'pc:443': true } }) }; const r = fakeRun(st);
  const out = await T.enable(8765, { run: r, exe: 'ts', probe: async () => ({ ok: true }) });
  assert.ok(st.funnelOff); assert.equal(out.ok, true);
  assert.ok(r.calls.some((c) => c === 'funnel --https=443 off'));
});

test('enable: refuses to overwrite a Serve config pointing elsewhere', async () => {
  const other = JSON.stringify({ TCP: { 443: { HTTPS: true } }, Web: { 'h:443': { Handlers: { '/': { Proxy: 'http://127.0.0.1:3000' } } } } });
  const r = fakeRun({ serve: other });
  const out = await T.enable(8765, { run: r, exe: 'ts', probe: async () => ({ ok: true }) });
  assert.equal(out.ok, false); assert.equal(out.code, 'serve_other');
  assert.ok(!r.calls.some((c) => c.startsWith('serve --bg')));
});

test('enable: https disabled error is classified with an Arabic fix', async () => {
  const r = fakeRun({ serve: '{}', fail: 'HTTPS is not enabled for your tailnet. Enable HTTPS at https://login.tailscale.com/admin/dns' });
  const out = await T.enable(8765, { run: r, exe: 'ts' });
  assert.equal(out.ok, false); assert.equal(out.code, 'https_disabled'); assert.match(out.fix, /Enable HTTPS/);
});

test('enable: verify failure is reported but not fatal', async () => {
  const out = await T.enable(8765, { run: fakeRun({ serve: '{}' }), exe: 'ts', probe: async () => ({ ok: false, error: 'ECONNREFUSED' }) });
  assert.equal(out.ok, true); assert.equal(out.verified, false); assert.equal(out.verifyError, 'ECONNREFUSED');
});

test('disable only touches our own config', async () => {
  const st = { serve: SERVE_OURS }; const r = fakeRun(st);
  assert.equal((await T.disable(8765, { run: r, exe: 'ts' })).ok, true);
  assert.equal(st.serve, '{}');
  const r2 = fakeRun({ serve: '{}' });
  const o = await T.disable(8765, { run: r2, exe: 'ts' });
  assert.ok(o.note); assert.ok(!r2.calls.includes('serve --https=443 off'));
});

test('not installed / not running', async () => {
  const none = await T.info(8765, { exe: null });
  assert.equal(none.installed, false); assert.equal(none.code, 'not_installed');
  const down = await T.info(8765, { exe: 'ts', run: async () => ({ ok: false, out: '', err: 'Logged out. NeedsLogin' }) });
  assert.equal(down.running, false); assert.equal(down.code, 'not_running');
});

test('candidates include Program Files on Windows, MILANO_TAILSCALE first', () => {
  const c = T.candidates({ MILANO_TAILSCALE: 'X', ProgramFiles: 'C:\\Program Files' }, 'win32');
  assert.equal(c[0], 'X');
  assert.ok(c.includes(path.join('C:\\Program Files', 'Tailscale', 'tailscale.exe')));
});
