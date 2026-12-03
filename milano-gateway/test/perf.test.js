'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { setup, sub, msg, T0, iso } = require('./helpers');

test('5000 مشترك: مزامنة كاملة بدفعات 200 + 5000 رسالة + قوائم سريعة', async () => {
  const { engine, provider } = setup();
  const t0 = process.hrtime.bigint();
  for (let b = 0; b < 25; b += 1) {
    const changes = Array.from({ length: 200 }, (_, i) => sub(`p_${b * 200 + i}`, 1, T0 - 1000, { phone: `96477${String(b * 200 + i).padStart(8, '0')}` }));
    const r = engine.syncSubscribers({ batchId: `full-${b}`, changes });
    assert.equal(r.accepted.length, 200);
  }
  const syncMs = Number(process.hrtime.bigint() - t0) / 1e6;
  const t1 = process.hrtime.bigint();
  for (let b = 0; b < 25; b += 1) {
    const messages = Array.from({ length: 200 }, (_, i) => {
      const n = b * 200 + i;
      return msg(`debtReminder:p_${n}:w1`, { subscriberId: `p_${n}`, phone: `96477${String(n).padStart(8, '0')}`, scheduledAt: iso(T0 + 3600000) });
    });
    engine.enqueue({ messages }, { whatsappState: 'connected' });
  }
  const enqMs = Number(process.hrtime.bigint() - t1) / 1e6;
  const t2 = process.hrtime.bigint();
  const l1 = engine.list({ limit: 200 });
  const l2 = engine.listSubscribers({ search: 'p_49', limit: 200 });
  const counts = engine.counts();
  const listMs = Number(process.hrtime.bigint() - t2) / 1e6;
  // دلتا: تغيير 3 مشتركين فقط
  const t3 = process.hrtime.bigint();
  engine.syncSubscribers({ batchId: 'delta-1', changes: [sub('p_1', 2, T0), sub('p_2', 2, T0), sub('p_3', 2, T0)] });
  const deltaMs = Number(process.hrtime.bigint() - t3) / 1e6;
  console.log(`perf: sync5000=${syncMs.toFixed(0)}ms enqueue5000=${enqMs.toFixed(0)}ms lists=${listMs.toFixed(1)}ms delta=${deltaMs.toFixed(1)}ms`);
  assert.equal(engine.status({ whatsapp: {}, version: 'x', capabilities: [] }).sync.subscribers, 5000);
  assert.equal(counts.scheduled, 5000);
  assert.equal(l1.items.length, 200);
  assert.ok(l2.total >= 11);
  assert.ok(syncMs < 20000, `sync too slow ${syncMs}`);
  assert.ok(enqMs < 30000, `enqueue too slow ${enqMs}`);
  assert.ok(listMs < 1000, `lists too slow ${listMs}`);
  assert.ok(deltaMs < 500);
  // تيك واحد ما يطول حتى مع 5000 مجدولة
  const t4 = process.hrtime.bigint();
  await engine.tick({ canSendReal: true });
  assert.ok(Number(process.hrtime.bigint() - t4) / 1e6 < 2000);
  assert.equal(provider.sent.length, 0);
});
