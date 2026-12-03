// MILANO Connect — حالات الصمود: تسديد أثناء الانقطاع، إلغاء متزامن مع الإرسال، تغيّر رقم المشترك،
// استعادة الاتصال بعد أيام، أولوية الإلغاء/المزامنة، الاستمرار أثناء الإيقاف، المحاكاة، حل التعارض.
// كلها على خادم وهمي — لا رسائل حقيقية.
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/messaging/gateway_client.dart';
import 'package:wakeel_app/services/messaging/gateway_models.dart';
import 'package:wakeel_app/services/messaging/outbox.dart';

import 'support/mock_gateway.dart';

final t0 = DateTime.utc(2026, 12, 3, 6);

OutgoingMessage rem(String key,
        {int rev = 1,
        String phone = '9647700000000',
        String type = 'debtReminder',
        bool dry = false,
        int maxAge = 720,
        Duration ttl = const Duration(days: 7)}) =>
    OutgoingMessage(
      idempotencyKey: key,
      subscriberId: 'p1',
      phone: phone,
      text: 'تذكير دين',
      eventType: type,
      ruleId: 'r_$type',
      eventId: 'e_$key',
      scheduledAt: t0,
      expiresAt: t0.add(ttl),
      sourceUpdatedAt: t0,
      subscriberRevision: rev,
      dryRun: dry,
      maxDataAgeMinutes: maxAge,
      requiresPortalData: portalDependentEventTypes.contains(type),
    );

SubscriberSnapshot snap(int rev,
        {DateTime? at,
        DateTime? portalAt,
        String phone = '9647700000000',
        String consent = 'granted',
        bool stopped = false,
        double debt = 35000}) =>
    SubscriberSnapshot(
      subscriberId: 'p1',
      revision: rev,
      sourceUpdatedAt: at ?? t0,
      portalDataAsOf: portalAt ?? at ?? t0,
      name: 'علي',
      phone: phone,
      currentDebt: debt,
      consent: Consent(status: consent, types: consentableEventTypes, at: t0, source: 'المكتب'),
      messagingStopped: stopped,
    );

void main() {
  late MockGateway gw;
  late GatewayClient c;
  late Outbox box;
  late DateTime clock;

  setUp(() {
    gw = MockGateway();
    clock = t0;
    c = GatewayClient(MemoryCredentials(Uri.parse('https://gw.example.ts.net'), 'secret'),
        client: gw.client, now: () => clock);
    box = Outbox(MemoryOutboxStore());
  });

  test('رسالة مالية بلا تحقق تُرفض محلياً قبل أي طلب', () async {
    final m = OutgoingMessage(
        idempotencyKey: 'x', subscriberId: 'p1', phone: '1', text: 't', eventType: 'debtReminder',
        ruleId: 'r', eventId: 'e', scheduledAt: t0, expiresAt: t0, sourceUpdatedAt: t0,
        subscriberRevision: 1, validationRequired: false);
    await expectLater(c.enqueue([m]), throwsA(isA<GatewayInvalid>()));
    expect(gw.requests, 0);
  });

  test('تسديد أثناء الانقطاع: الإلغاء والمزامنة ينفّذان قبل أي إرسال، والتذكير لا يُرسل', () async {
    await c.syncSubscribers('b1', [snap(1)]);
    await c.enqueue([rem('debt:p1:d1')]); // تذكير موجود بالسيرفر قبل الانقطاع
    gw.offline = true;
    // أثناء الانقطاع: تذكير ثانٍ (قديم) ثم تسديد → إلغاء + مزامنة بمراجعة جديدة
    await box.addEnqueue(rem('debt:p1:d2'));
    await box.addCancel(requestId: 'cancel:pay:op1', subscriberId: 'p1',
        eventTypes: ['debtReminder'], reason: 'paid', sourceOpId: 'op1');
    await box.addSync('b2', [snap(2, debt: 0)]);
    expect((await box.flush(c)).stoppedBy, isA<GatewayOffline>());

    gw.offline = false;
    clock = clock.add(const Duration(minutes: 10));
    final r = await box.flush(c);
    expect(r.remaining, 0);
    gw.deliverPending(clock);
    expect(gw.sentLog, isEmpty, reason: 'لا تذكير دين لمسدِّد');
    expect(gw.byKey['debt:p1:d1']!['status'], 'cancelled');
    // التذكير الثاني (بالصندوق، ما وصل) انحذف مع الإلغاء فما وصل للسيرفر أصلاً
    expect(gw.byKey.containsKey('debt:p1:d2'), isFalse);
  });

  test('رسالة قديمة تصل بعد المزامنة الأحدث تتوقف (subscriber_changed)', () async {
    await box.addEnqueue(rem('debt:p1:d3', rev: 1));
    await box.addSync('b9', [snap(2)]);
    await box.flush(c); // المزامنة أولاً بالأولوية ثم الإرسال
    gw.deliverPending(clock);
    expect(gw.sentLog, isEmpty);
    expect(gw.byKey['debt:p1:d3']!['holdReason'], 'subscriber_changed');
  });

  test('إلغاء متزامن مع الإرسال: لا يُلغى ما بدأ إرساله، والتطبيق يعرف ذلك', () async {
    await c.syncSubscribers('b1', [snap(1)]);
    final out = await c.enqueue([rem('debt:p1:d1')]);
    gw.byKey['debt:p1:d1']!['status'] = 'sending'; // السيرفر بدأ الإرسال
    expect(
        await c.cancelFor(requestId: 'cancel:pay:op2', subscriberId: 'p1',
            eventTypes: ['debtReminder'], reason: 'paid'),
        0);
    await expectLater(c.cancel(out.single.id!), throwsA(isA<GatewayConflict>()));
  });

  test('تغيّر رقم المشترك: رسالة بالرقم القديم تتوقف حتى لو المراجعة نفسها', () async {
    await c.syncSubscribers('b1', [snap(1, phone: '9647711111111')]);
    await c.enqueue([rem('debt:p1:d1', phone: '9647700000000')]);
    gw.deliverPending(clock);
    expect(gw.sentLog, isEmpty);
    expect(gw.byKey['debt:p1:d1']!['holdReason'], 'phone_mismatch');
  });

  test('الموافقة: مرفوضة = ممنوع، غير محددة = لا إرسال آلي، موافقة لنوع آخر = لا', () async {
    await c.syncSubscribers('b1', [snap(1, consent: 'denied')]);
    await c.enqueue([rem('debt:p1:d1')]);
    gw.deliverPending(clock);
    expect(gw.byKey['debt:p1:d1']!['holdReason'], 'consent_denied');

    await c.syncSubscribers('b2', [snap(2, consent: 'unknown')]);
    await c.enqueue([rem('debt:p1:d2', rev: 2)]);
    gw.deliverPending(clock);
    expect(gw.byKey['debt:p1:d2']!['holdReason'], 'consent_required');

    await c.syncSubscribers('b3', [
      SubscriberSnapshot(subscriberId: 'p1', revision: 3, sourceUpdatedAt: t0, portalDataAsOf: t0,
          phone: '9647700000000',
          consent: Consent(status: 'granted', types: const {'debtReminder'}, at: t0, source: 'واتساب'))
    ]);
    await c.enqueue([rem('bc:1', rev: 3, type: 'broadcast'), rem('debt:p1:d3', rev: 3)]);
    gw.deliverPending(clock);
    expect(gw.byKey['bc:1']!['holdReason'], 'consent_required');
    expect(gw.sentLog, ['debt:p1:d3']);
  });

  test('استعادة الاتصال بعد عدة أيام: لا يُرسل شيء ببيانات قديمة', () async {
    await c.syncSubscribers('b1', [snap(1)]);
    await c.enqueue([rem('debt:p1:d1', maxAge: 12 * 60)]);
    gw.offline = true;
    clock = clock.add(const Duration(days: 4));
    await box.addEnqueue(rem('debt:p1:d2', maxAge: 12 * 60));
    await box.flush(c);
    gw.offline = false;
    clock = clock.add(const Duration(minutes: 10));
    await box.flush(c);
    gw.deliverPending(clock);
    expect(gw.sentLog, isEmpty);
    expect(gw.byKey['debt:p1:d1']!['holdReason'], 'stale_data');
  });

  test('الحداثة حسب نوع القاعدة: مزامنة حديثة لا تعني بيانات بوابة حديثة', () async {
    await c.syncSubscribers('b1', [snap(1, portalAt: t0.subtract(const Duration(days: 2)))]);
    await c.enqueue([rem('exp:p1:1d', type: 'expiry1d', maxAge: 6 * 60)]);
    await c.enqueue([rem('debt:p1:d1', maxAge: 6 * 60)]);
    gw.deliverPending(clock);
    expect(gw.byKey['exp:p1:1d']!['holdReason'], 'stale_portal_data');
    expect(gw.sentLog, ['debt:p1:d1'], reason: 'الدين محلي وحديث؛ الانتهاء يحتاج بوابة حديثة');
  });

  test('الإيقاف الطارئ وانقطاع الجلسة: المزامنة والإلغاء تستمر، والإرسال لا', () async {
    await box.addEnqueue(rem('debt:p1:d1'));
    await box.addSync('b1', [snap(1)]);
    await box.addCancel(requestId: 'cancel:x', subscriberId: 'p9', eventTypes: ['debtReminder'], reason: 'paid');
    gw.paused = true;
    final r = await box.flush(c);
    expect(r.stoppedBy, isA<GatewayPaused>());
    expect(gw.subscribers.containsKey('p1'), isTrue);
    expect(gw.cancelRequests, contains('cancel:x'));
    expect((await box.pending()).single['id'], 'enq:debt:p1:d1');

    gw.paused = false;
    gw.waState = 'qr_required';
    expect((await box.flush(c)).stoppedBy, isA<GatewayWaUnavailable>());
    expect(gw.byKey, isEmpty);
  });

  test('المحاكاة لا تتحول لرسالة حقيقية بعد إيقاف Dry Run', () async {
    await c.syncSubscribers('b1', [snap(1)]);
    await c.enqueue([rem('dry:debt:p1:d1', dry: true)]);
    gw.deliverPending(clock);
    expect(gw.byKey['dry:debt:p1:d1']!['status'], 'simulated');
    // إيقاف المحاكاة: نفس الرسالة لا تُعاد إرسالها، ونفس المفتاح بلا dryRun مرفوض
    gw.deliverPending(clock.add(const Duration(minutes: 5)));
    expect(gw.sentLog, isEmpty);
    expect(rem('dry:debt:p1:d1', dry: false).violation, isNotNull);
    expect(rem('debt:p1:d1', dry: true).violation, isNotNull);
  });

  group('حل تعارض المراجعة بلا رفع عشوائي', () {
    test('بيانات التطبيق أحدث → إعادة الإرسال بمراجعة السيرفر + 1', () {
      final d = resolveConflict(
          snap(3, at: t0.add(const Duration(hours: 1))), SyncConflict('p1', 5, 'stale_revision', t0));
      expect(d.action, ConflictAction.resendNewer);
      expect(d.revision, 6);
    });
    test('السيرفر مساوٍ أو أحدث أو مجهول → تحديث من المصدر أولاً', () {
      expect(resolveConflict(snap(3, at: t0), SyncConflict('p1', 5, 'stale_revision', t0)).action,
          ConflictAction.refreshFromSource);
      expect(resolveConflict(snap(3), SyncConflict('p1', 5, 'stale_revision')).action,
          ConflictAction.refreshFromSource);
    });
    test('السيرفر يرجّع وقت بياناته مع التعارض', () async {
      await c.syncSubscribers('b1', [snap(5)]);
      final r = await c.syncSubscribers('b2', [snap(4)]);
      expect(r.conflicts.single.serverSourceUpdatedAt, t0);
    });
  });
}
