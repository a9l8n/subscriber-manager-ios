'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const path = require('node:path');
const { Db } = require('../src/core/db');
const { Engine } = require('../src/core/engine');
const { FakeProvider } = require('../src/providers/fake');
const { setup, sub, msg, T0, iso } = require('./helpers');

const W = { whatsappState: 'connected' };
const st = (e, id) => e.getMessage(id).status;

test('قبول الرسالة مو إرسال: queued ثم sent فقط بعد المزوّد', async () => {
  const { engine, provider } = setup();
  engine.syncSubscribers({ batchId: 'b1', changes: [sub('p_1', 1, T0 - 60000)] });
  const r = engine.enqueue({ messages: [msg('debtReminder:p_1:w1')] }, W);
  assert.equal(r.results[0].result, 'created');
  assert.equal(r.results[0].status, 'queued');
  assert.equal(provider.sent.length, 0);
  await engine.tick({ canSendReal: true });
  assert.equal(st(engine, r.results[0].id), 'sent');
  assert.equal(provider.sent.length, 1);
});

test('منع التكرار: نفس المفتاح duplicate، ونص مختلف 409، والدفعة ذرّية', () => {
  const { engine, db } = setup();
  const a = engine.enqueue({ messages: [msg('k1')] }, W).results[0];
  const b = engine.enqueue({ messages: [msg('k1')] }, W).results[0];
  assert.equal(b.result, 'duplicate'); assert.equal(b.id, a.id);
  assert.throws(() => engine.enqueue({ messages: [msg('k2'), msg('k1', { text: 'نص ثاني' })] }, W), { code: 'idempotency_conflict', http: 409 });
  assert.equal(db.get("SELECT COUNT(*) AS n FROM messages WHERE idem_key = 'k2'").n, 0, 'k2 ما انكتبت لأن الدفعة انرفضت كلها');
  assert.throws(() => engine.enqueue({ messages: [msg('k3'), msg('k3')] }, W), { code: 'invalid_request' });
  assert.throws(() => engine.enqueue({ messages: Array.from({ length: 201 }, (_, i) => msg(`x${i}`)) }, W), { code: 'invalid_request' });
});

test('رفض الرسائل غير الصالحة (422)', () => {
  const { engine } = setup();
  const bad = [
    { phone: '07712' }, { text: 'x'.repeat(4097) }, { validationRequired: false }, { subscriberRevision: '1' },
    { scheduledAt: 'bad' }, { dryRun: true }, { eventType: 'expiry1d', requiresPortalData: false }, { eventType: 'unknownType' },
  ];
  for (const b of bad) assert.throws(() => engine.enqueue({ messages: [msg('k', b)] }, W), { code: 'invalid_request' }, JSON.stringify(b));
});

test('الإرسال الحقيقي متوقف افتراضياً (423) والمحاكاة مسموحة', async () => {
  const { engine, provider } = setup({ real: false });
  assert.throws(() => engine.enqueue({ messages: [msg('k1')] }, W), { http: 423, code: 'sending_paused' });
  const r = engine.enqueue({ messages: [msg('dry:k1', { dryRun: true, validationRequired: true })] }, { whatsappState: 'qr_required' }).results[0];
  engine.syncSubscribers({ batchId: 'b', changes: [sub('p_1', 1, T0 - 1000)] });
  await engine.tick({ canSendReal: false });
  assert.equal(st(engine, r.id), 'simulated');
  assert.equal(provider.sent.length, 0);
  assert.equal(engine.status({ whatsapp: {}, version: 'x', capabilities: [] }).sending.reason, 'real_sending_disabled');
});

test('واتساب مو متصل → 503 ولا يرسل', async () => {
  const { engine } = setup();
  assert.throws(() => engine.enqueue({ messages: [msg('k1')] }, { whatsappState: 'restricted' }), { http: 503, code: 'whatsapp_unavailable' });
});

test('التحقق قبل الإرسال بالترتيب: كل أسباب الحجز', async () => {
  const cases = [
    ['no_subscriber_data', null, {}],
    ['subscriber_changed', sub('p_1', 2, T0 - 1000), {}],
    ['stale_data', sub('p_1', 1, T0 - 800 * 60000), {}],
    ['stale_portal_data', sub('p_1', 1, T0 - 1000, { portalDataAsOf: iso(T0 - 400 * 60000) }), { eventType: 'expiry1d', requiresPortalData: true, maxDataAgeMinutes: 360 }],
    ['messaging_stopped', sub('p_1', 1, T0 - 1000, { messagingStopped: true }), {}],
    ['consent_denied', sub('p_1', 1, T0 - 1000, { consent: { status: 'denied', types: [] } }), {}],
    ['consent_required', sub('p_1', 1, T0 - 1000, { consent: { status: 'granted', types: ['renewal'] } }), {}],
    ['consent_required', sub('p_1', 1, T0 - 1000, { consent: 'unknown' }), {}],
    ['phone_mismatch', sub('p_1', 1, T0 - 1000, { phone: '9647711111111' }), {}],
  ];
  for (const [reason, s, extra] of cases) {
    const { engine, provider } = setup();
    if (s) engine.syncSubscribers({ batchId: 'b', changes: [s] });
    const id = engine.enqueue({ messages: [msg('k', extra)] }, W).results[0].id;
    await engine.tick({ canSendReal: true });
    const m = engine.getMessage(id);
    assert.equal(m.status, 'held', reason);
    assert.equal(m.holdReason, reason);
    assert.equal(provider.sent.length, 0, reason);
  }
});

test('الموافقة كنص قديم "granted" مقبولة بالمزامنة لكن بدون أنواع → consent_required (الأمان أولاً)', async () => {
  const { engine, provider } = setup();
  const r = engine.syncSubscribers({ batchId: 'b', changes: [sub('p_1', 1, T0 - 1000, { consent: 'granted' })] });
  assert.equal(r.accepted.length, 1);
  assert.equal(engine.subscriber('p_1').data.consent.status, 'granted');
  const id = engine.enqueue({ messages: [msg('k')] }, W).results[0].id;
  await engine.tick({ canSendReal: true });
  assert.equal(engine.getMessage(id).holdReason, 'consent_required');
  assert.equal(provider.sent.length, 0);
});

test('مزامنة: مراجعة أقدم تعارض، تكرار الدفعة آمن، والتغيير يوقف الرسائل الأقدم', () => {
  const { engine } = setup();
  engine.syncSubscribers({ batchId: 'b1', changes: [sub('p_1', 1, T0 - 1000)] });
  const id = engine.enqueue({ messages: [msg('k')] }, W).results[0].id;
  const r2 = engine.syncSubscribers({ batchId: 'b2', changes: [sub('p_1', 2, T0 - 500), sub('p_1', 1, T0)] });
  assert.equal(r2.accepted.length, 1);
  assert.equal(r2.conflicts[0].reason, 'stale_revision');
  assert.equal(r2.conflicts[0].serverRevision, 2);
  assert.ok(r2.conflicts[0].serverSourceUpdatedAt);
  assert.deepEqual(engine.syncSubscribers({ batchId: 'b2', changes: [] }), r2, 'تكرار batchId يرجع نفس النتيجة');
  assert.equal(engine.getMessage(id).status, 'held');
  assert.equal(engine.getMessage(id).holdReason, 'subscriber_changed');
  const del = engine.syncSubscribers({ batchId: 'b3', changes: [{ subscriberId: 'p_1', revision: 3, sourceUpdatedAt: iso(T0), deleted: true }] });
  assert.equal(del.accepted.length, 1);
  assert.equal(engine.subscriber('p_1').deleted, true);
  assert.throws(() => engine.syncSubscribers({ batchId: 'b4', changes: Array.from({ length: 201 }, (_, i) => sub(`p${i}`, 1, T0)) }), { code: 'invalid_request' });
});

test('إلغاء بعد تسديد/تجديد: cancel-by يلغي المعلّقة فقط ومرة وحدة', async () => {
  const { engine } = setup();
  engine.syncSubscribers({ batchId: 'b', changes: [sub('p_1', 1, T0 - 1000)] });
  const later = iso(T0 + 3600000);
  const ids = engine.enqueue({ messages: [
    msg('debtReminder:p_1:w1', { scheduledAt: later }),
    msg('expiry1d:p_1:d', { eventType: 'expiry1d', requiresPortalData: true }),
    msg('renewal:p_1:x', { eventType: 'renewal', requiresPortalData: true }),
  ] }, W).results.map((x) => x.id);
  await engine.tick({ canSendReal: true });
  const sentBefore = engine.getMessage(ids[1]).status; // expiry1d انرسلت قبل الإلغاء
  assert.equal(sentBefore, 'sent');
  const pay = { requestId: 'cancel:pay:pay-p_1-r2', subscriberId: 'p_1', eventTypes: ['debtReminder', 'promiseDue'], reason: 'paid' };
  assert.deepEqual(engine.cancelBy(pay), { requestId: pay.requestId, cancelled: 1, result: 'applied' });
  assert.equal(engine.cancelBy(pay).result, 'duplicate');
  assert.equal(engine.getMessage(ids[0]).status, 'cancelled');
  const renew = engine.cancelBy({ requestId: 'cancel:renew:x', subscriberId: 'p_1', eventTypes: ['expiry1d', 'expiry3d'] });
  assert.equal(renew.cancelled, 0, 'المرسلة ما تنلمس');
  assert.equal(engine.getMessage(ids[1]).status, 'sent');
  assert.throws(() => engine.cancel(ids[1]), { code: 'not_cancellable' });
});

test('الإيقاف الطارئ يبقى بعد إعادة التشغيل، والمزامنة والإلغاء تشتغل أثناءه', async () => {
  const { engine, db, dir } = setup();
  engine.syncSubscribers({ batchId: 'b', changes: [sub('p_1', 1, T0 - 1000)] });
  const id = engine.enqueue({ messages: [msg('k')] }, W).results[0].id;
  engine.pause('emergency_stop');
  db.close();
  const db2 = new Db(path.join(dir, 'gateway.db'));
  const p2 = new FakeProvider();
  const e2 = new Engine(db2, { now: () => T0, provider: p2 });
  assert.equal(e2.settings().paused, true);
  await e2.tick({ canSendReal: true });
  assert.equal(e2.getMessage(id).status, 'queued');
  assert.equal(p2.sent.length, 0);
  assert.throws(() => e2.enqueue({ messages: [msg('k2')] }, W), { http: 423 });
  assert.equal(e2.syncSubscribers({ batchId: 'b9', changes: [sub('p_2', 1, T0)] }).accepted.length, 1);
  assert.equal(e2.cancelBy({ requestId: 'r', subscriberId: 'p_1', eventTypes: ['debtReminder'] }).cancelled, 1);
  e2.resume();
  assert.equal(e2.settings().paused, false);
});

test('تعطل أثناء الإرسال: sending → unknown عند الإقلاع وما تنعاد أبداً (ولا بـ retry)', async () => {
  const { engine, db, dir, provider } = setup();
  engine.syncSubscribers({ batchId: 'b', changes: [sub('p_1', 1, T0 - 1000)] });
  const id = engine.enqueue({ messages: [msg('k')] }, W).results[0].id;
  provider.delayMs = 50;
  const p = engine.tick({ canSendReal: true });
  await new Promise((r) => setTimeout(r, 10));
  assert.equal(engine.getMessage(id).status, 'sending');
  // «انقطاع كهرباء»: نفتح القاعدة من جديد قبل ما يكمل الإرسال
  const db2 = new Db(path.join(dir, 'gateway.db'));
  const p2 = new FakeProvider();
  const e2 = new Engine(db2, { now: () => T0, provider: p2 });
  assert.equal(e2.getMessage(id).status, 'unknown');
  await e2.tick({ canSendReal: true });
  assert.equal(p2.sent.length, 0);
  assert.throws(() => e2.retry(id), { code: 'not_retryable' });
  await p;
  db.close();
});

test('خطأ مؤكد → failed، وإعادة المحاولة اليدوية تمر بالتحقق من جديد', async () => {
  const { engine, provider } = setup();
  engine.syncSubscribers({ batchId: 'b', changes: [sub('p_1', 1, T0 - 1000)] });
  const id = engine.enqueue({ messages: [msg('k')] }, W).results[0].id;
  provider.failNext = 'not_on_whatsapp';
  await engine.tick({ canSendReal: true });
  assert.equal(engine.getMessage(id).status, 'failed');
  assert.equal(engine.getMessage(id).error.code, 'not_on_whatsapp');
  engine.syncSubscribers({ batchId: 'b2', changes: [sub('p_1', 2, T0 - 500, { messagingStopped: true })] });
  assert.equal(engine.retry(id).status, 'queued');
  await engine.tick({ canSendReal: true });
  assert.equal(engine.getMessage(id).status, 'held', 'التحقق من جديد يوقفها لأن المراجعة تغيّرت');
  assert.throws(() => engine.retry(id), { code: 'not_retryable' });
  provider.failNext = 'uncertain';
  const id2 = engine.enqueue({ messages: [msg('k2', { subscriberRevision: 2, phone: '9647700000001' })] }, W).results[0].id;
  engine.syncSubscribers({ batchId: 'b3', changes: [sub('p_1', 3, T0 - 100)] });
  const id3 = engine.enqueue({ messages: [msg('k3', { subscriberRevision: 3 })] }, W).results[0].id;
  await engine.tick({ canSendReal: true });
  assert.equal(engine.getMessage(id3).status, 'unknown');
  assert.equal(engine.getMessage(id2).status, 'held');
});

test('ساعات الهدوء (بغداد) والصلاحية والجدولة', async () => {
  const night = Date.parse('2026-12-03T20:00:00Z'); // 23:00 بغداد
  const { engine, c, provider } = setup({ at: night });
  engine.syncSubscribers({ batchId: 'b', changes: [sub('p_1', 1, night - 1000)] });
  const id = engine.enqueue({ messages: [msg('k', { scheduledAt: iso(night), expiresAt: iso(night + 3600000) }, night)] }, W).results[0].id;
  const id2 = engine.enqueue({ messages: [msg('k2', { scheduledAt: iso(night + 11 * 3600000), expiresAt: iso(night + 20 * 3600000) }, night)] }, W).results[0].id;
  assert.equal(engine.getMessage(id2).status, 'scheduled');
  await engine.tick({ canSendReal: true });
  assert.equal(provider.sent.length, 0, 'ما يرسل بساعات الهدوء');
  c.add(2 * 3600000); // انتهت صلاحية الأولى
  await engine.tick({ canSendReal: true });
  assert.equal(engine.getMessage(id).status, 'cancelled');
  assert.equal(engine.getMessage(id).error.code, 'expired');
  c.add(9 * 3600000); // 10:00 بغداد اليوم الثاني
  engine.syncSubscribers({ batchId: 'b2', changes: [sub('p_1', 2, c.t - 1000)] });
  // id2 انحجزت لأن المراجعة تغيّرت؛ نتحقق إنها ما انرسلت
  await engine.tick({ canSendReal: true });
  assert.notEqual(engine.getMessage(id2).status, 'sent');
});

test('حدود الإرسال بالدقيقة', async () => {
  const { engine, provider, c } = setup();
  engine.setSetting('limits', { perMinute: 3, perHour: 100 });
  engine.syncSubscribers({ batchId: 'b', changes: [sub('p_1', 1, T0 - 1000)] });
  engine.enqueue({ messages: Array.from({ length: 5 }, (_, i) => msg(`k${i}`)) }, W);
  await engine.tick({ canSendReal: true });
  assert.equal(provider.sent.length, 3);
  c.add(61000);
  await engine.tick({ canSendReal: true });
  assert.equal(provider.sent.length, 5);
});

test('الدور الاحتياطي ما يقبل ولا يرسل؛ التحويل لرئيسي ما يستأنف الطابور القديم', async () => {
  const { engine, provider } = setup();
  engine.syncSubscribers({ batchId: 'b', changes: [sub('p_1', 1, T0 - 1000)] });
  const id = engine.enqueue({ messages: [msg('k', { scheduledAt: iso(T0 + 60000) })] }, W).results[0].id;
  engine.setRole('backup');
  assert.throws(() => engine.enqueue({ messages: [msg('k2')] }, W), { http: 423 });
  await engine.tick({ canSendReal: true });
  assert.equal(provider.sent.length, 0);
  engine.setRole('primary');
  assert.equal(engine.getMessage(id).status, 'held');
  await engine.tick({ canSendReal: true });
  assert.equal(provider.sent.length, 0);
});

test('تأكيدات التسليم والقراءة بالترتيب فقط', async () => {
  const { engine, provider } = setup();
  engine.syncSubscribers({ batchId: 'b', changes: [sub('p_1', 1, T0 - 1000)] });
  const id = engine.enqueue({ messages: [msg('k')] }, W).results[0].id;
  await engine.tick({ canSendReal: true });
  const pid = provider.sent[0].id;
  engine.providerAck(pid, 'read');
  assert.equal(engine.getMessage(id).status, 'read');
  engine.providerAck(pid, 'delivered');
  assert.equal(engine.getMessage(id).status, 'read', 'ما يرجع لورا');
});

test('cursor تفاضلي: since يرجع بس اللي تغيّر', async () => {
  const { engine } = setup();
  engine.syncSubscribers({ batchId: 'b', changes: [sub('p_1', 1, T0 - 1000)] });
  engine.enqueue({ messages: [msg('k1'), msg('k2')] }, W);
  const first = engine.list({});
  assert.equal(first.items.length, 2);
  assert.equal(first.items[0].text, undefined, 'النص ما يرجع بالقائمة');
  const none = engine.list({ since: first.nextCursor });
  assert.equal(none.items.length, 0);
  await engine.tick({ canSendReal: true });
  const ch = engine.list({ since: first.nextCursor });
  assert.ok(ch.items.length >= 2);
  assert.ok(ch.items.every((x) => x.status === 'sent'));
  assert.equal(engine.list({ since: ch.nextCursor }).items.length, 0);
});

test('القواعد والقوالب: إصدار وتعارض', () => {
  const { engine } = setup();
  assert.deepEqual(engine.getDoc('rules'), { version: 0, items: [] });
  assert.deepEqual(engine.putDoc('rules', { baseVersion: 0, items: [{ id: 'r1' }] }), { version: 1 });
  assert.throws(() => engine.putDoc('rules', { baseVersion: 0, items: [] }), { code: 'version_conflict', http: 409 });
  assert.equal(engine.getDoc('rules').items[0].id, 'r1');
});

test('emergency stop during a provider request prevents the rest of the burst', async () => {
  const { engine, provider } = setup();
  engine.syncSubscribers({ batchId: 'stop-burst', changes: [sub('p_1', 1, T0 - 1000)] });
  const [first, second] = engine.enqueue({ messages: [msg('first'), msg('second')] }, W).results;
  provider.send = async () => {
    engine.pause('test');
    return { id: 'synthetic-provider-id' };
  };
  await engine.tick({ canSendReal: true });
  assert.equal(st(engine, first.id), 'sent');
  assert.equal(st(engine, second.id), 'queued');
});

test('leaving global simulation cannot release pending work to the provider', async () => {
  const { engine, provider } = setup();
  engine.syncSubscribers({ batchId: 'sim-sync', changes: [sub('p_1', 1, T0 - 1000)] });
  engine.setDryRun(true);
  const { id } = engine.enqueue({ messages: [msg('global-simulation')] }, W).results[0];
  engine.setDryRun(false);
  await engine.tick({ canSendReal: true });
  assert.equal(st(engine, id), 'cancelled');
  assert.equal(provider.sent.length, 0);
  assert.equal(engine.enqueue({ messages: [msg('global-simulation')] }, W).results[0].result, 'duplicate');
});

test('a provider response without a receipt ID stays unknown', async () => {
  const { engine, provider } = setup();
  engine.syncSubscribers({ batchId: 'receipt-sync', changes: [sub('p_1', 1, T0 - 1000)] });
  const { id } = engine.enqueue({ messages: [msg('no-receipt')] }, W).results[0];
  provider.send = async () => ({});
  await engine.tick({ canSendReal: true });
  assert.equal(st(engine, id), 'unknown');
});

test('sync confirms unchanged snapshots without refreshing the underlying portal timestamp', () => {
  const { engine, c } = setup();
  const original = sub('p_1', 1, T0 - 60000);
  engine.syncSubscribers({ batchId: 'initial', changes: [original] });
  const { id } = engine.enqueue({ messages: [msg('freshness')] }, W).results[0];
  c.add(1000);
  assert.equal(engine.syncSubscribers({ batchId: 'fresh', changes: [{
    ...original, revision: 2, sourceUpdatedAt: iso(c.t), data: { ...original.data, portalDataAsOf: null },
  }] }).accepted.length, 1);
  assert.equal(engine.subscriber('p_1').data.portalDataAsOf, original.data.portalDataAsOf);
  assert.equal(st(engine, id), 'queued');
  c.add(1000);
  const rejection = engine.syncSubscribers({ batchId: 'old-source', changes: [{ ...original, revision: 3 }] });
  assert.equal(rejection.conflicts[0].reason, 'stale_source');
  const status = engine.status({ whatsapp: {}, version: 'x', capabilities: [] });
  assert.equal(status.sync.lastSyncAt, iso(c.t - 1000));
  assert.deepEqual(status.sync.lastResult, { accepted: 0, rejected: 1, reasons: ['stale_source'] });
});
