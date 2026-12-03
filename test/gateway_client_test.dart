// GatewayClient مقابل Mock Gateway: منع التكرار، المصادقة، الانقطاع، الإيقاف، الجلسة، الإلغاء، الأداء.
// لا يُرسل أي شيء حقيقي.
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/messaging/gateway_client.dart';
import 'package:wakeel_app/services/messaging/gateway_models.dart';

import 'support/mock_gateway.dart';

OutgoingMessage msg(String key, {String sub = 'p1', String text = 'نص', String type = 'debtReminder', Duration ttl = const Duration(hours: 24)}) {
  final now = DateTime.utc(2026, 12, 3, 6);
  return OutgoingMessage(
    idempotencyKey: key,
    subscriberId: sub,
    phone: '9647700000000',
    text: text,
    eventType: type,
    scheduledAt: now,
    expiresAt: now.add(ttl),
    factsAsOf: now,
  );
}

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

  test('إلغاء تذكيرات مشترك بعد التسديد، والرسالة المنتهية الصلاحية لا تُرسل', () async {
    final st = await c.status();
    await c.enqueue([
      msg('rem1', sub: 'p1', type: 'debtReminder'),
      msg('rem2', sub: 'p2', type: 'debtReminder'),
      msg('old', sub: 'p3', ttl: const Duration(minutes: 1)),
    ]);
    expect(await c.cancelBySubscriber(st, 'p1', ['debtReminder'], 'paid'), 1);
    gw.deliverPending(clock.add(const Duration(hours: 1)));
    expect(gw.sentLog, ['rem2']);
  });

  test('ميزة غير مدعومة بالسيرفر لا تُستدعى', () async {
    gw.capabilities = ['messages'];
    final st = await c.status();
    await expectLater(c.cancelBySubscriber(st, 'p1', ['x'], 'r'), throwsA(isA<GatewayUnsupported>()));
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
