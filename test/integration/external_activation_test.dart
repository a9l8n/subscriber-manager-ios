@Tags(['integration'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/operations/external_activation_service.dart';

import '../support/relational_env.dart';

void main() {
  late RelationalEnv env;
  late ExternalActivationService service;
  late DateTime now;

  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
    now = DateTime.utc(2026, 3, 1, 9);
    service = ExternalActivationService(db: env.db, now: () => now);
    await env.db.insert('subscribers', {
      'id': 'C1',
      'portal_subscription_id': 'S1',
      'username': 'sub1',
      'name': 'مشترك',
      'raw_json': '{}',
    });
    await env.db.insert('portal_subscriptions', {
      'subscription_id': 'S1',
      'username': 'sub1',
      'status': 'Active',
      'expires_at': '2026-03-05T00:00:00.000Z',
      'raw_json': '{}',
      'synced_at': now.toIso8601String(),
    });
  });

  tearDown(() => env.tearDown());

  Future<int> count(String table) async {
    final rows = await env.db.rawQuery('SELECT COUNT(*) AS n FROM $table');
    return (rows.first['n'] as num).toInt();
  }

  Future<void> setExpiry(String value) => env.db.update(
      'portal_subscriptions', {'expires_at': value},
      where: 'subscription_id = ?', whereArgs: ['S1']);

  Future<List<Map<String, Object?>>> pending() async =>
      (await service.activations(status: 'pending')).items;

  test('أول فحص خط أساس فقط ثم اكتشاف واحد بلا تكرار', () async {
    expect(await service.detectFromPortal(), isEmpty,
        reason: 'أول لقطة أساس وليست تفعيلاً');
    await setExpiry('2026-03-06T00:00:00.000Z');
    final first = await service.detectFromPortal();
    expect(first.length, 1);
    expect(first.single['subscriber_id'], 'C1');
    expect(first.single['old_expires'], '2026-03-05T00:00:00.000Z');
    // نفس التاريخ مجدداً: لا تنبيه ثانٍ.
    expect(await service.detectFromPortal(), isEmpty);
    expect((await pending()).length, 1);
    expect(await count('notification_log'), 1);
  });

  test('زيادة أقل من ساعة أو نقص التاريخ لا تُعد تفعيلاً', () async {
    await service.detectFromPortal();
    await setExpiry('2026-03-05T00:30:00.000Z');
    expect(await service.detectFromPortal(), isEmpty);
    await setExpiry('2026-03-04T00:00:00.000Z');
    expect(await service.detectFromPortal(), isEmpty);
  });

  test('تأكيد الدين يسجل استحقاقاً مرة واحدة فقط', () async {
    await service.detectFromPortal();
    await setExpiry('2026-03-06T00:00:00.000Z');
    final row = (await service.detectFromPortal()).single;
    final id = '${row['id']}';
    final result = await service.confirm(
        id: id,
        opId: 'op_ext_debt',
        decision: ExternalActivationDecision.debt,
        expectedRevision: 0,
        amount: 5000,
        note: 'تفعيل من الشركة');
    expect(result.outcome.state.name, 'committed');
    expect(result.row['status'], 'recorded_debt');
    expect(await count('transactions'), 1);
    final charges = await env.db.rawQuery(
        "SELECT SUM(amount) AS s FROM transactions WHERE raw_type = 'charge'");
    expect((charges.first['s'] as num).toDouble(), 5000);

    // إعادة نفس العملية: لا دين ثانٍ.
    final replay = await service.confirm(
        id: id,
        opId: 'op_ext_debt',
        decision: ExternalActivationDecision.debt,
        expectedRevision: 0,
        amount: 5000);
    expect(replay.outcome.replayed, isTrue);
    expect(await count('transactions'), 1);
  });

  test('تأكيد المقبوض يضيف قبضاً بلا مضاعفة الدين', () async {
    await service.detectFromPortal();
    await setExpiry('2026-03-06T00:00:00.000Z');
    final row = (await service.detectFromPortal()).single;
    final result = await service.confirm(
        id: '${row['id']}',
        opId: 'op_ext_paid',
        decision: ExternalActivationDecision.paid,
        expectedRevision: 0,
        amount: 7000);
    expect(result.row['status'], 'recorded_paid');
    final types = await env.db.rawQuery(
        'SELECT raw_type, amount FROM transactions ORDER BY raw_type');
    expect(types.map((row) => row['raw_type']), ['charge', 'income']);
  });

  test('خيار «مفعّل من الشركة» بلا أثر مالي', () async {
    await service.detectFromPortal();
    await setExpiry('2026-03-06T00:00:00.000Z');
    final row = (await service.detectFromPortal()).single;
    final result = await service.confirm(
        id: '${row['id']}',
        opId: 'op_ext_company',
        decision: ExternalActivationDecision.companyEnabled,
        expectedRevision: 0);
    expect(result.row['status'], 'company_enabled');
    expect(await count('transactions'), 0);
    expect(await count('operations'), 0);
  });

  test('قفل الإصدار يمنع حسمين متعارضين', () async {
    await service.detectFromPortal();
    await setExpiry('2026-03-06T00:00:00.000Z');
    final row = (await service.detectFromPortal()).single;
    final id = '${row['id']}';
    await service.dismiss(id, expectedRevision: 0);
    await expectLater(
        service.confirm(
            id: id,
            opId: 'op_late',
            decision: ExternalActivationDecision.debt,
            expectedRevision: 1,
            amount: 10),
        throwsStateError);
    await expectLater(service.dismiss(id, expectedRevision: 0),
        throwsStateError);
  });
}
