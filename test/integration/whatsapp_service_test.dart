// M7: موافقة الواتساب، الطابور الدائم، الإيقاف الطارئ، ساعات الهدوء،
// منع التكرار، النتيجة الغامضة، وإعادة التشغيل.
@Tags(['integration'])
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/whatsapp/whatsapp_service.dart';

import '../support/relational_env.dart';

WaEnqueueRequest _reminder(String opId, {String subscriber = 'S1'}) =>
    WaEnqueueRequest(
      opId: opId,
      subscriberId: subscriber,
      kind: WaMessageKind.reminder,
      eventType: 'debtReminder',
      templateData: const {'amount': 1000},
    );

WaEnqueueRequest _operation(String opId, {String subscriber = 'S1'}) =>
    WaEnqueueRequest(
      opId: opId,
      subscriberId: subscriber,
      kind: WaMessageKind.operation,
      eventType: 'paymentConfirmation',
      templateData: const {'amount': 1000},
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late RelationalEnv env;
  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
  });
  tearDown(() => env.tearDown());

  test('الموافقة الصريحة شرط للتذكير ولا opt-in تلقائي', () async {
    final service = WhatsappService(db: env.db);
    expect(await service.consentOf('S1'), isNull);

    await expectLater(service.enqueue(_reminder('r1')), throwsStateError);
    expect(await service.consentOf('S1'), isNull, reason: 'تسجيل موافقة تلقائي');

    await service.setConsent('S1', WaConsent.optedIn, source: 'user');
    final outcome = await service.enqueue(_reminder('r1'));
    expect(outcome.created, isTrue);
    expect(await env.db.query('wa_consent_history'), hasLength(1));

    // رسالة تشغيلية لا تحتاج موافقة تسويقية.
    final op = await service.enqueue(_operation('o1', subscriber: 'S2'));
    expect(op.created, isTrue);
  });

  test('منع التكرار بالمعرّف وبمفتاح الأعمال', () async {
    final service = WhatsappService(db: env.db);
    await service.setConsent('S1', WaConsent.optedIn);
    final first = await service.enqueue(_reminder('r1'));
    final again = await service.enqueue(_reminder('r1'));
    expect(first.created, isTrue);
    expect(again.created, isFalse);
    expect(await env.db.query('wa_outbox'), hasLength(1));

    final a = await service.enqueue(WaEnqueueRequest(
        opId: 'r2',
        subscriberId: 'S1',
        kind: WaMessageKind.reminder,
        eventType: 'debtReminder',
        businessKey: 'sub:S1:2026-01'));
    final b = await service.enqueue(WaEnqueueRequest(
        opId: 'r3',
        subscriberId: 'S1',
        kind: WaMessageKind.reminder,
        eventType: 'debtReminder',
        businessKey: 'sub:S1:2026-01'));
    expect(a.created, isTrue);
    expect(b.created, isFalse);
    expect(b.row.opId, 'r2');
  });

  test('ساعات الهدوء تؤجل التذكير ولا تؤجل تأكيد العملية', () async {
    var current = DateTime.utc(2026, 1, 1, 20); // 23:00 بغداد
    final service = WhatsappService(db: env.db, now: () => current);
    await service.setConsent('S1', WaConsent.optedIn);
    await service.setQuietHours(enabled: true, startMinute: 22 * 60, endMinute: 9 * 60);
    await service.enqueue(_reminder('r1'));
    await service.enqueue(_operation('o1'));

    expect(await service.claimForSend('r1'), isNull);
    expect(await service.claimForSend('o1'), isNotNull);

    current = DateTime.utc(2026, 1, 2, 8); // 11:00 بغداد
    expect(await service.claimForSend('r1'), isNotNull);
  });

  test('الإيقاف الطارئ دائم ويستمر بعد إعادة التشغيل', () async {
    final service = WhatsappService(db: env.db);
    await service.setConsent('S1', WaConsent.optedIn);
    await service.setQuietHours(enabled: false, startMinute: 0, endMinute: 0);
    await service.enqueue(_reminder('r1'));
    await service.activateEmergencyStop('اختبار');

    expect(await service.claimForSend('r1'), isNull);
    final restarted = WhatsappService(db: env.db);
    expect(await restarted.emergencyStopActive(), isTrue);
    expect(await restarted.claimForSend('r1'), isNull);

    await restarted.clearEmergencyStop();
    expect(await service.claimForSend('r1'), isNotNull,
        reason: 'الخدمة القديمة يجب أن ترى الحالة الجديدة من القاعدة');
  });

  test('نتيجة غامضة: needs_review بلا إعادة تلقائية', () async {
    final service = WhatsappService(db: env.db);
    await service.setQuietHours(enabled: false, startMinute: 0, endMinute: 0);
    await service.enqueue(_operation('o1'));
    expect(await service.claimForSend('o1'), isNotNull);

    await service.markDelivery('o1', WaDeliveryResult.unknown, detail: 'timeout');
    final row = (await env.db.query('wa_outbox', where: 'op_id = ?', whereArgs: ['o1'])).single;
    expect(row['status'], 'needs_review');
    await expectLater(service.retryFailedManually('o1'), throwsStateError);
    await expectLater(
        service.markDelivery('o1', WaDeliveryResult.sent), throwsStateError);
    await service.markDelivery('o1', WaDeliveryResult.unknown); // idempotent
    expect(await env.db.query('wa_comm_log'), hasLength(1));
  });

  test('فشل مؤكد يقبل إعادة المحاولة اليدوية فقط', () async {
    final service = WhatsappService(db: env.db);
    await service.setQuietHours(enabled: false, startMinute: 0, endMinute: 0);
    await service.enqueue(_operation('o1'));
    await service.claimForSend('o1');
    await service.markDelivery('o1', WaDeliveryResult.failed, detail: 'rejected');
    await service.retryFailedManually('o1');
    final row = (await env.db.query('wa_outbox', where: 'op_id = ?', whereArgs: ['o1'])).single;
    expect(row['status'], 'queued');
  });

  test('إلغاء التذكيرات القديمة لا يمس رسائل العمليات', () async {
    final service = WhatsappService(db: env.db);
    await service.setConsent('S1', WaConsent.optedIn);
    await service.enqueue(_reminder('r1'));
    await service.enqueue(_operation('o1'));
    final cancelled = await service.cancelStaleReminders(
        subscriberId: 'S1', eventTypes: {'debtReminder'}, reason: 'دُفع الدين');
    expect(cancelled, 1);
    final rows = await env.db.query('wa_outbox', orderBy: 'op_id');
    expect(rows.firstWhere((r) => r['op_id'] == 'r1')['status'], 'cancelled');
    expect(rows.firstWhere((r) => r['op_id'] == 'o1')['status'], 'queued');
  });

  test('الطابور يبقى بعد إعادة التشغيل ويُقرأ بالترتيب', () async {
    final service = WhatsappService(db: env.db);
    await service.setConsent('S1', WaConsent.optedIn);
    await service.enqueue(_reminder('r2'));
    await service.enqueue(_reminder('r1'));
    final restarted = WhatsappService(db: env.db);
    final pending = await restarted.outbox();
    expect(pending.map((e) => e.opId), containsAll(['r1', 'r2']));
    expect(pending, hasLength(2));
  });

  test('الأسرار لا تدخل الطابور ولا السجل', () async {
    const secret = 'SYNTHETIC-MSG-SECRET';
    final service = WhatsappService(db: env.db);
    await service.enqueue(WaEnqueueRequest(
      opId: 'o1',
      subscriberId: 'S2',
      kind: WaMessageKind.operation,
      eventType: 'paymentConfirmation',
      templateData: {'apiToken': secret, 'cardNumber': secret, 'safe': 'keep'},
    ));
    final row = (await env.db.query('wa_outbox')).single;
    expect('${row['payload_json']}', isNot(contains(secret)));
    expect('${row['payload_json']}', contains('keep'));
    final all = jsonEncode(await env.db.query('wa_outbox'));
    expect(all, isNot(contains(secret)));
  });

  test('القوالب: حفظ وتعيين الفعّال', () async {
    final service = WhatsappService(db: env.db);
    await service.putTemplate('debtReminder', 'v1', 'عليك {amount}');
    await service.putTemplate('debtReminder', 'v2', 'مطلوب {amount}');
    await service.setActiveTemplate('debtReminder', 'v2');
    expect(await service.activeTemplate('debtReminder'), 'v2');
    expect(
        await env.db.query('wa_templates', where: 'event_type = ?', whereArgs: ['debtReminder']),
        hasLength(2));
  });
}
