// رسائل التجديد/التفعيل من السيرفر: تقدّم فعلي لتاريخ البوابة، أرقام من العملية
// المسجلة، ولا إرسال تلقائي بأرقام ناقصة. بوابة وهمية فقط.
@Tags(['integration'])
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/operations/financial_workflow_service.dart';
import 'package:wakeel_app/data/whatsapp/whatsapp_service.dart';
import 'package:wakeel_app/server/portal_sync.dart';
import 'package:wakeel_app/server/reminder_generator.dart';
import 'package:wakeel_app/server/wa_gateway.dart';
import 'package:wakeel_app/services/messaging/gateway_models.dart';
import 'package:wakeel_app/services/messaging/rules_engine.dart';

import '../support/relational_env.dart';

class _Sync implements WaSubscriberSync {
  @override
  Future<SyncResult> syncSubscribers(
          String batchId, List<SubscriberSnapshot> changes) async =>
      SyncResult([for (final c in changes) c.subscriberId], const [], null);
}

class _Portal implements PortalReader {
  final Map<String, String?> expiry = {};

  @override
  Future<String?> accountId() async => 'P-1';

  @override
  Future<({int total, List<Map<String, dynamic>> items})> subscriptions(
          int page, int pageSize) async =>
      (
        total: expiry.length,
        items: [
          for (final e in expiry.entries)
            {
              'self': {'id': e.key},
              'expires': e.value,
              'status': 'Active',
            }
        ],
      );
}

void main() {
  late RelationalEnv env;
  late _Portal portal;
  // وقت التزام العملية يُسجَّل بساعة النظام، لذا تبدأ ساعة الاختبار منها.
  late DateTime now;
  late String oldExpiry, newExpiry, otherExpiry;

  String portalDate(int days) => DateTime.now()
      .toUtc()
      .add(Duration(days: days))
      .toIso8601String()
      .substring(0, 19);

  ReminderGenerator generator() =>
      ReminderGenerator(db: env.db, clock: () => now, sync: _Sync());

  Future<void> put(String table, Map<String, Object?> row) =>
      env.db.insert(table, row, conflictAlgorithm: ConflictAlgorithm.replace);

  Future<void> sync() async {
    final result = await PortalSync(db: env.db, clock: () => now, reader: portal)
        .run(force: true);
    expect(result, PortalSyncResult.synced);
  }

  Future<void> subscriber(String id, String portalId) async {
    await put('subscribers', {
      'id': id,
      'portal_subscription_id': portalId,
      'username': 'u-$id',
      'name': 'مشترك تجريبي',
      'phone': '07700000001',
      'opening_debt': 0,
      'ledger_adjust': 0,
      'ledger_version': 1,
      'legacy_debt': 0,
      'suspended': 0,
      'legacy_seq': 1,
      'raw_json': '{}',
      'created_at': '',
      'updated_at': '',
    });
    await put('wa_consents', {
      'subscriber_id': portalId,
      'status': 'optedIn',
      'at': now.toIso8601String(),
      'source': 'test',
    });
  }

  Future<void> activation(String opId, {required bool paid}) =>
      FinancialWorkflowService(db: env.db, now: () => now).recordActivation(
          opId: opId, subscriptionId: 'S1', amount: 35000, paid: paid);

  Future<List<Map<String, dynamic>>> sent() async => [
        for (final row in await env.db.query('wa_outbox'))
          {
            ...row,
            'payload': jsonDecode('${row['payload_json']}'),
          }
      ];

  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
    now = DateTime.now().toUtc().subtract(const Duration(minutes: 20));
    oldExpiry = portalDate(1);
    newExpiry = portalDate(32);
    otherExpiry = portalDate(30);
    portal = _Portal()..expiry['S1'] = oldExpiry;
    await put('api_identity', {
      'id': 1,
      'portal_account_id': 'P-1',
      'agent_name': 'وكيل اختبار',
      'updated_at': '',
    });
    await subscriber('C1', 'S1');
    await sync();
    await generator().setEnabled(true);
    await put('wa_state', {
      'key': WhatsappService.sendModeKey,
      'value_json': jsonEncode('auto'),
      'updated_at': '',
    });
    for (final type in ReminderGenerator.renewalTypes) {
      await generator().putRule(RuleConfig(
          id: 'r_$type',
          eventType: type,
          templateKey: type,
          enabled: true,
          mode: RuleMode.auto,
          minDebt: 0));
    }
    now = now.add(const Duration(minutes: 20));
  });

  tearDown(() => env.tearDown());

  test('أول مزامنة ولا تغيير = لا رسالة', () async {
    await sync();
    expect((await generator().run()).created, 0);
    expect(await sent(), isEmpty);
  });

  test('تجديد مدفوع: رسالة واحدة بأرقام العملية وتاريخ البوابة الجديد', () async {
    await activation('a1', paid: true);
    // قبل أن تؤكد البوابة لا رسالة.
    expect((await generator().run()).created, 0);
    portal.expiry['S1'] = newExpiry;
    await sync();
    expect((await generator().run()).created, 1);
    now = now.add(const Duration(minutes: 20));
    await sync();
    expect((await generator().run()).created, 0);

    final row = (await sent()).single;
    expect(row['event_type'], 'renewal');
    expect(row['kind'], 'operation');
    final text = '${row['payload']['text']}';
    expect(text, contains('35'));
    expect(row['payload']['requiresPortalData'], isTrue);
    expect(text, isNot(contains('{')));
  });

  test('الترتيب المعاكس: البوابة أولاً ثم العملية', () async {
    portal.expiry['S1'] = newExpiry;
    await sync();
    final without = await generator().run();
    expect(without.created, 0);
    expect(without.review, 1, reason: 'بلا مبلغ مقبوض = مراجعة لا إرسال');
    now = now.add(const Duration(minutes: 10));
    await activation('a2', paid: false);
    expect((await generator().run()).created, 1);
  });

  test('عملية بعيدة عن وقت الرصد لا تُستعمل', () async {
    await activation('a3', paid: true);
    now = now.add(const Duration(hours: 7));
    portal.expiry['S1'] = newExpiry;
    await sync();
    final run = await generator().run();
    expect(run.created, 0);
    expect(run.review, 1);
  });

  test('تغير الرصيد بعد العملية يمنع أرقاماً قديمة', () async {
    await activation('a4', paid: false);
    await FinancialWorkflowService(db: env.db, now: () => now)
        .recordPayment(opId: 'p1', subscriberId: 'S1', amount: 5000);
    portal.expiry['S1'] = newExpiry;
    await sync();
    final run = await generator().run();
    expect(run.created, 0);
    expect(run.skipped['balance_changed'], 1);
  });

  test('اشتراك جديد: تفعيل فقط إن سُجلت له عملية', () async {
    await subscriber('C2', 'S2');
    portal.expiry['S2'] = otherExpiry;
    await sync();
    final without = await generator().run();
    expect(without.created, 0);
    expect(without.review, 0);
    await FinancialWorkflowService(db: env.db, now: () => now).recordActivation(
        opId: 'a5', subscriptionId: 'S2', amount: 40000, paid: true);
    expect((await generator().run()).created, 1);
    expect((await sent()).single['event_type'], 'activation');
  });

  test('حدث سبق تفعيل التذكيرات لا يُرسل', () async {
    portal.expiry['S1'] = newExpiry;
    await sync();
    await activation('a6', paid: true);
    now = now.add(const Duration(minutes: 5));
    await generator().setEnabled(false);
    await generator().setEnabled(true);
    final run = await generator().run();
    expect(run.created, 0);
    expect(run.review, 0);
  });

  test('تحصيل دين مؤرشف: تأكيد بالمبلغ، ولا تأكيد للمعكوس', () async {
    await generator().putRule(const RuleConfig(
        id: 'r_archivedDebtPaid',
        eventType: 'archivedDebtPaid',
        templateKey: 'archivedDebtPaid',
        enabled: true,
        mode: RuleMode.auto,
        minDebt: 0));
    await put('closed_periods', {
      'id': 'cycle-1',
      'cycle_from': '2026-01-01',
      'cycle_to': '2026-01-31',
      'kind': 'cycle',
      'closed_at': '2026-02-01',
      'raw_json': '{}',
    });
    await put('closed_period_debtors',
        {'period_id': 'cycle-1', 'subscriber_id': 'S1', 'debt': 20000});
    final workflow = FinancialWorkflowService(db: env.db, now: () => now);
    await workflow.recordCharge(
        opId: 'c1', subscriberId: 'S1', amount: 20000);
    Future<void> collect(String opId) => workflow.collectArchivedDebt(
        opId: opId,
        subscriberId: 'S1',
        amount: 5000,
        archiveCycleId: 'cycle-1');

    await collect('x1');
    final rows = await env.db
        .query('transactions', where: "op_id = ?", whereArgs: ['x1']);
    await workflow.reverseOperation(
        opId: 'rev-x1',
        targetRowUid: '${rows.single['row_uid']}',
        reason: 'اختبار');
    final reversed = await generator().run();
    expect(reversed.created, 0);
    expect(reversed.skipped['reversed'], 1);

    await collect('x2');
    now = now.add(const Duration(minutes: 1));
    expect((await generator().run()).created, 1);
    final row = (await sent()).single;
    expect(row['event_type'], 'archivedDebtPaid');
    expect('${row['payload']['text']}', contains('5'));
  });
}
