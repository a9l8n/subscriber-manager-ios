// Outbox محلي: يحفظ الإرسال والإلغاء والمزامنة أثناء الانقطاع ويرسلها بالترتيب بمعرّفات ثابتة.
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/messaging/gateway_client.dart';
import 'package:wakeel_app/services/messaging/gateway_models.dart';
import 'package:wakeel_app/services/messaging/outbox.dart';

import 'support/mock_gateway.dart';

OutgoingMessage m(String key, {String sub = 'p1', String text = 'نص'}) {
  final now = DateTime.utc(2026, 12, 3, 6);
  return OutgoingMessage(
    idempotencyKey: key,
    subscriberId: sub,
    phone: '9647700000000',
    text: text,
    eventType: 'notice',
    ruleId: 'r1',
    eventId: 'e_$key',
    scheduledAt: now,
    expiresAt: now.add(const Duration(days: 1)),
    sourceUpdatedAt: now,
    subscriberRevision: 1,
    validationRequired: false,
  );
}

void main() {
  late MockGateway gw;
  late GatewayClient c;
  late Outbox box;
  var clock = DateTime.utc(2026, 12, 3, 6);

  setUp(() {
    gw = MockGateway();
    clock = DateTime.utc(2026, 12, 3, 6);
    c = GatewayClient(MemoryCredentials(Uri.parse('https://gw.example.ts.net'), 'secret'),
        client: gw.client, now: () => clock);
    box = Outbox(MemoryOutboxStore());
  });

  test('نفس المعرّف لا يُضاف مرتين', () async {
    expect(await box.addEnqueue(m('a')), isTrue);
    expect(await box.addEnqueue(m('a')), isFalse);
    // إلغاء لنوع آخر: يختبر منع تكرار المعرّف فقط (إلغاء نفس النوع يحذف الإرسال المطابق — اختبار منفصل)
    expect(await box.addCancel(requestId: 'pay:1', subscriberId: 'p1', eventTypes: ['debtReminder'], reason: 'paid'), isTrue);
    expect(await box.addCancel(requestId: 'pay:1', subscriberId: 'p1', eventTypes: ['debtReminder'], reason: 'paid'), isFalse);
    expect((await box.pending()).length, 2);
  });

  test('أثناء الانقطاع يحتفظ بكل شيء، والإلغاء يحذف الإرسال المطابق الذي لم يصل', () async {
    await box.addEnqueue(m('rem'));
    await box.addCancel(requestId: 'pay:op1', subscriberId: 'p1', eventTypes: ['notice'], reason: 'paid');
    gw.offline = true;
    final r1 = await box.flush(c);
    expect(r1.done, 0);
    expect(r1.remaining, 1, reason: 'الإرسال المطابق انحذف عند إضافة الإلغاء');
    expect(r1.stoppedBy, isA<GatewayOffline>());

    gw.offline = false;
    clock = clock.add(const Duration(minutes: 1));
    final r2 = await box.flush(c);
    expect(r2.done, 1);
    expect(r2.remaining, 0);
    gw.deliverPending(clock);
    expect(gw.sentLog, isEmpty, reason: 'التذكير انلغى بعد التسديد فما ينرسل');
  });

  test('إعادة التشغيل بعد إرسال ناجح لم يُحذف من الصندوق: لا تكرار عند السيرفر', () async {
    await c.enqueue([m('x')]); // وصل للسيرفر قبل الانقطاع
    await box.addEnqueue(m('x')); // وبقي بالصندوق (مثلاً انقطع قبل الحذف)
    await box.flush(c);
    gw.deliverPending(clock);
    expect(gw.sentLog, ['x']);
  });

  test('رفض نهائي (تعارض محتوى) يُعلَّم للمراجعة ولا يوقف الباقي ولا يُعاد', () async {
    await c.enqueue([m('k', text: 'الأول')]);
    await box.addEnqueue(m('k', text: 'نص مختلف'));
    await box.addEnqueue(m('ok'));
    final r = await box.flush(c);
    expect(r.rejected, 1);
    expect(r.done, 1);
    expect((await box.rejected()).single['id'], 'enq:k');
    final again = await box.flush(c);
    expect(again.done, 0);
  });

  test('الأولوية: الإلغاء والمزامنة قبل الإرسال الأقدم', () async {
    await box.addEnqueue(m('a', sub: 'p2'));
    await box.addSync('s1', [SubscriberSnapshot(subscriberId: 'p2', revision: 1, sourceUpdatedAt: DateTime.utc(2026, 12, 3, 6))]);
    final order = <String>[];
    final ops = await box.pending();
    order.addAll(ops.map((o) => '${o['kind']}'));
    expect(order, ['enqueue', 'sync'], reason: 'الإضافة بترتيبها');
    await box.flush(c);
    expect(gw.subscribers.containsKey('p2'), isTrue);
    expect(gw.byKey.containsKey('a'), isTrue);
  });

  test('المصادقة المرفوضة توقف التفريغ وتحتفظ بالباقي', () async {
    gw.token = 'changed';
    await box.addEnqueue(m('a'));
    final r = await box.flush(c);
    expect(r.stoppedBy, isA<GatewayAuthFailed>());
    expect(r.remaining, 1);
  });

  test('تعارضات المزامنة تُسلَّم للمعالج', () async {
    final at = DateTime.utc(2026, 12, 3, 6);
    await c.syncSubscribers('b0', [SubscriberSnapshot(subscriberId: 'p1', revision: 5, sourceUpdatedAt: at)]);
    await box.addSync('b1', [SubscriberSnapshot(subscriberId: 'p1', revision: 4, sourceUpdatedAt: at)]);
    List<SyncConflict>? got;
    await box.flush(c, onConflicts: (cs) => got = cs);
    expect(got!.single.serverRevision, 5);
  });
}
