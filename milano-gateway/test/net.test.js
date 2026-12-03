'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const N = require('../src/core/net');

test('فلتر العناوين: محلي/خاص/Tailscale فقط', () => {
  for (const a of ['127.0.0.1', '::1', '::ffff:192.168.1.5', '10.0.0.9', '172.20.1.1', '100.101.102.103', 'fe80::1', 'fd12::5']) assert.ok(N.isAllowedRemote(a), a);
  for (const a of ['8.8.8.8', '::ffff:1.1.1.1', '172.32.0.1', '100.128.0.1', '2001:db8::1', '']) assert.ok(!N.isAllowedRemote(a), a);
});

test('اكتشاف عنوان الشبكة: Wi-Fi/Ethernet قبل الافتراضية و Tailscale', () => {
  const ifaces = {
    'vEthernet (WSL)': [{ family: 'IPv4', address: '172.28.16.1', internal: false }],
    'Wi-Fi': [{ family: 'IPv4', address: '192.168.1.44', internal: false }, { family: 'IPv6', address: 'fe80::1', internal: false }],
    Tailscale: [{ family: 'IPv4', address: '100.88.1.2', internal: false }],
    'Loopback Pseudo-Interface 1': [{ family: 'IPv4', address: '127.0.0.1', internal: true }],
    Ethernet: [{ family: 'IPv4', address: '169.254.3.3', internal: false }],
  };
  const l = N.lanAddresses(ifaces);
  assert.equal(l[0].address, '192.168.1.44');
  assert.ok(l.find((x) => x.address === '100.88.1.2').tailscale);
  assert.ok(!l.find((x) => x.address === '169.254.3.3'));
  assert.equal(l[l.length - 1].address, '172.28.16.1');
});

test('PortProxy: نشيل بس قاعدة البرنامج القديم', () => {
  assert.ok(N.isOurOldProxy({ listenAddress: '0.0.0.0', listenPort: 8765, connectAddress: '127.0.0.1', connectPort: 8765 }));
  assert.ok(!N.isOurOldProxy({ listenAddress: '0.0.0.0', listenPort: 8765, connectAddress: '192.168.1.9', connectPort: 8765 }));
  assert.ok(!N.isOurOldProxy({ listenAddress: '0.0.0.0', listenPort: 3389, connectAddress: '127.0.0.1', connectPort: 3389 }));
});

test('التشخيص يذكر السبب الحقيقي', () => {
  const lan = [{ address: '192.168.1.4', name: 'Wi-Fi' }];
  const codes = (x) => N.diagnose(x).map((i) => i.code);
  assert.deepEqual(codes({ listening: true, lan, win: { platform: 'win32', firewall: { present: true, coversPort: true, profiles: 'Private' }, networks: [{ alias: 'Wi-Fi', category: 'Private' }], portProxies: [], portOwner: { name: 'MILANO Connect Gateway', pid: 5 } }, selfPids: [5] }), []);
  assert.ok(codes({ listening: true, lan, win: { platform: 'win32', firewall: { present: false }, networks: [], portProxies: [] } }).includes('firewall_missing'));
  assert.ok(codes({ listening: true, lan, win: { platform: 'win32', firewall: { present: true, coversPort: true, profiles: 'Private' }, networks: [{ alias: 'Wi-Fi', category: 'Public' }], portProxies: [] } }).includes('network_public'));
  assert.ok(codes({ listening: false, bindError: 'EADDRINUSE', lan, win: { platform: 'win32', firewall: { present: true, coversPort: true, profiles: 'Private' }, networks: [], portProxies: [{ listenAddress: '0.0.0.0', listenPort: 8765, connectAddress: '127.0.0.1', connectPort: 8765 }], portOwner: { name: 'svchost', pid: 1 } } }).includes('old_portproxy'));
  assert.ok(codes({ listening: false, bindError: 'EADDRINUSE', lan, win: null }).includes('port_in_use'));
  assert.ok(codes({ listening: true, lan: [], win: null }).includes('no_lan'));
});
