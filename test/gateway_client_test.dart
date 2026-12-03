// GatewayClient مقابل Mock Gateway: منع التكرار، المصادقة، الانقطاع، الإيقاف، الجلسة، الإلغاء، الأداء.
// لا يُرسل أي شيء حقيقي.
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/messaging/gateway_client.dart';
import 'package:wakeel_app/services/messaging/gateway_models.dart';

import 'support/mock_gateway.dart';

OutgoingMessage msg(String key,
    {String sub = 'p1',
    String text = 'نص',
    String type = 'notice',
    Duration ttl = const Duration(hours: 24),
    bool validate = false,
    int rev = 1,
    bool dryRun = false}) {
  final now = DateTime.utc(2026, 12, 3, 6);
  return OutgoingMessage(
    idempotencyKey: key,
    subscriberId: sub,
    phone: '9647700000000',
    text: text,
    eventType: type,
    ruleId: 'r_$type',
    eventId: 'e_$key',
    scheduledAt: now,
    expiresAt: now.add(ttl),
    sourceUpdatedAt: now,
    subscriberRevision: rev,
    validationRequired: validate,
    dryRun: dryRun,
    requiresPortalData: portalDependentEventTypes.contains(type),
  );
}

SubscriberSnapshot snap(String id, int rev, {DateTime? at, bool stopped = false}) =>
    SubscriberSnapshot(
        subscriberId: id,
        revision: rev,
        sourceUpdatedAt: at ?? DateTime.utc(2026, 12, 3, 6),
        name: 'علي',
        phone: '9647700000000',
        consent: const Consent(status: 'granted', types: consentableEventTypes),
        messagingStopped: stopped);

void main() {
  late MockGateway gw;
  late GatewayClient c;
  var clock = DateTime.utc(2026, 12, 3, 6);

  setUp(() {
    gw = MockGateway();
    clock = DateTime.utc(2026, 12, 3, 6);
    c = GatewayClient(MemoryCredentials(Uri.parse('https://gw.example.ts.net'), 'secret'),
        client: gw.client, now: () => clock);
  });

  test('نفس مفتاح منع التكرار مرتين = رسالة واحدة تُرسل مرة واحدة', () async {
    final a = await c.enqueue([msg('pay:op1:debtPayment')]);
    final b = await c.enqueue([msg('pay:op1:debtPayment')]);
    expect(a.single.result, EnqueueResult.created);
    expect(b.single.result, EnqueueResult.duplicate);
    gw.deliverPending(clock);
    gw.deliverPending(clock);
    expect(gw.sentLog, ['pay:op1:debtPayment']);
  });

  test('مفتاح مكرر داخل نفس الدفعة يُرفض قبل الإرسال', () async {
    expect(() => c.enqueue([msg('k'), msg('k')]), throwsA(isA<GatewayInvalid>()));
    expect(gw.requests, 0);
  });

  test('مفتاح خاطئ = فشل مصادقة واضح', () async {
    gw.token = 'other';
    expect(() => c.status(), throwsA(isA<GatewayAuthFailed>()));
  });

  test('بلا إعداد = غير مضبوط، بلا أي طلب', () async {
    final none = GatewayClient(MemoryCredentials(), client: gw.client);
    expect(() => none.status(), throwsA(isA<GatewayNotConfigured>()));
    expect(gw.requests, 0);
  });

  test('http عبر الإنترنت مرفوض، والشبكة المحلية مسموحة', () {
    expect(GatewayClient.isAllowedUrl(Uri.parse('http://100.101.1.2:8080')), isFalse);
    expect(GatewayClient.isAllowedUrl(Uri.parse('http://example.com')), isFalse);
    expect(GatewayClient.isAllowedUrl(Uri.parse('http://192.168.1.20:8080')), isTrue);
    expect(GatewayClient.isAllowedUrl(Uri.parse('https://pc.tail1234.ts.net')), isTrue);
  });

  test('الانقطاع يوقف الطلبات مؤقتاً ثم يعود بعد المهلة', () async {
    gw.offline = true;
    await expectLater(c.status(), throwsA(isA<GatewayOffline>()));
    final before = gw.requests;
    await expectLater(c.status(), throwsA(isA<GatewayOffline>()));
    expect(gw.requests, before, reason: 'لا طلب أثناء مهلة الانتظار');
    gw.offline = false;
    clock = clock.add(const Duration(seconds: 6));
    final st = await c.status();
    expect(st.canSend, isTrue);
    expect(c.backoffUntil, isNull);
  });

  test('الإيقاف الطارئ: لا رسائل جديدة ولا إرسال حتى الاستئناف', () async {
    await c.enqueue([msg('a')]);
    await c.pause('طارئ');
    expect((await c.status()).paused, isTrue);
    await expectLater(c.enqueue([msg('b')]), throwsA(isA<GatewayPaused>()));
    gw.deliverPending(clock);
    expect(gw.sentLog, isEmpty);
    await c.resume();
    gw.deliverPending(clock);
    expect(gw.sentLog, ['a']);
  });

  test('انتهاء جلسة واتساب يوقف الإرسال بخطأ واضح', () async {
    gw.waState = 'qr_required';
    final st = await c.status();
    expect(st.whatsapp, WaSessionState.qrRequired);
    expect(st.canSend, isFalse);
    await expectLater(c.enqueue([msg('x')]), throwsA(isA<GatewayWaUnavailable>()));
  });

  test('الإلغاء للمنتظر فقط؛ المرسل لا يُلغى', () async {
    final r = await c.enqueue([msg('a'), msg('b')]);
    await c.cancel(r.first.id!);
    gw.deliverPending(clock);
    expect(gw.sentLog, ['b']);
    await expectLater(c.cancel(r.last.id!), throwsA(isA<GatewayConflict>()));
  });

  test('إلغاء رسائل مشترك بعد التسديد (أساسي بالعقد) + requestId يمنع التنفيذ مرتين', () async {
    await c.enqueue([
      msg('rem1', sub: 'p1'),
      msg('rem2', sub: 'p2'),
      msg('old', sub: 'p3', ttl: const Duration(minutes: 1)),
    ]);
    expect(
        await c.cancelFor(
            requestId: 'pay:op9', subscriberId: 'p1', eventTypes: ['notice'], reason: 'paid'),
        1);
    expect(
        await c.cancelFor(
            requestId: 'pay:op9', subscriberId: 'p1', eventTypes: ['notice'], reason: 'paid'),
        0);
    gw.deliverPending(clock.add(const Duration(hours: 1)));
    expect(gw.sentLog, ['rem2']);
  });

  group('التحقق من حداثة البيانات قبل الإرسال', () {
    test('بلا بيانات مشترك متزامنة = موقوفة، لا تُرسل', () async {
      await c.enqueue([msg('v1', validate: true)]);
      gw.deliverPending(clock);
      expect(gw.sentLog, isEmpty);
      expect(gw.byKey['v1']!['status'], 'held');
      expect(gw.byKey['v1']!['holdReason'], 'no_subscriber_data');
    });
    test('نفس المراجعة وحديثة = تُرسل', () async {
      await c.syncSubscribers('b1', [snap('p1', 1)]);
      await c.enqueue([msg('v2', validate: true, rev: 1)]);
      gw.deliverPending(clock);
      expect(gw.sentLog, ['v2']);
    });
    test('تغيّرت بيانات المشترك بعد بناء الرسالة (تسديد) = موقوفة', () async {
      await c.syncSubscribers('b1', [snap('p1', 1)]);
      await c.enqueue([msg('v3', validate: true, rev: 1)]);
      await c.syncSubscribers('b2', [snap('p1', 2)]);
      gw.deliverPending(clock);
      expect(gw.sentLog, isEmpty);
      expect(gw.byKey['v3']!['holdReason'], 'subscriber_changed');
    });
    test('بيانات أقدم من حد الحداثة = موقوفة رغم أن الرسالة ما انتهت صلاحيتها', () async {
      gw.maxStalenessMinutes = 60;
      await c.syncSubscribers('b1', [snap('p1', 1, at: clock.subtract(const Duration(hours: 5)))]);
      await c.enqueue([msg('v4', validate: true, rev: 1, ttl: const Duration(days: 2))]);
      gw.deliverPending(clock);
      expect(gw.byKey['v4']!['holdReason'], 'stale_data');
    });
    test('مشترك أوقف المراسلات = موقوفة', () async {
      await c.syncSubscribers('b1', [snap('p1', 1, stopped: true)]);
      await c.enqueue([msg('v5', validate: true, rev: 1)]);
      gw.deliverPending(clock);
      expect(gw.byKey['v5']!['holdReason'], 'messaging_stopped');
    });
  });

  test('مزامنة تفاضلية: مراجعة أقدم = تعارض، لا تُكتب', () async {
    await c.syncSubscribers('b1', [snap('p1', 3)]);
    final r = await c.syncSubscribers('b2', [snap('p1', 2), snap('p2', 1)]);
    expect(r.accepted, ['p2']);
    expect(r.conflicts.single.id, 'p1');
    expect(r.conflicts.single.serverRevision, 3);
  });

  test('القواعد/القوالب بإصدار: تعارض إذا تغيّرت على السيرفر', () async {
    expect(await c.putDocument('rules', 0, [{'id': 'r1'}]), 1);
    await expectLater(c.putDocument('rules', 0, [{'id': 'r1'}]), throwsA(isA<GatewayConflict>()));
  });

  test('Dry Run: تمر بكل المراحل ولا تُرسل أبداً', () async {
    await c.syncSubscribers('b1', [snap('p1', 1)]);
    await c.enqueue([msg('dry:d1', validate: true, rev: 1, dryRun: true)]);
    gw.deliverPending(clock);
    expect(gw.sentLog, isEmpty);
    expect(gw.byKey['dry:d1']!['status'], 'simulated');
  });

  test('الحالة unknown غير قابلة لإعادة المحاولة؛ failed فقط', () {
    expect(MessageStatus.unknown.retryable, isFalse);
    expect(MessageStatus.parse('weird'), MessageStatus.unknown);
    expect(MessageStatus.failed.retryable, isTrue);
    expect(MessageStatus.sending.cancellable, isFalse);
  });

  test('أداء: 5000 رسالة بدفعات 200 (25 طلباً فقط، لا طلب لكل مشترك)', () async {
    final sw = Stopwatch()..start();
    for (var b = 0; b < 25; b++) {
      await c.enqueue([for (var i = 0; i < 200; i++) msg('k${b * 200 + i}', sub: 'p${b * 200 + i}')]);
    }
    expect(gw.requests, 25);
    expect(gw.byKey.length, 5000);
    expect(sw.elapsedMilliseconds, lessThan(20000));
  });
}
