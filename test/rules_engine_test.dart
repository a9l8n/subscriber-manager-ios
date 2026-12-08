// محرك القواعد (توقيت بغداد): الأحداث، الاستبعادات، منع التكرار، المحاكاة، السلامة المالية.
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/messaging/gateway_models.dart';
import 'package:wakeel_app/services/messaging/rules_engine.dart';

final now = DateTime.utc(2026, 12, 3, 4); // 07:00 بغداد، الخميس

RuleConfig rule(String type, {RuleMode mode = RuleMode.auto, Set<int>? days, int at = 10 * 60}) =>
    RuleConfig(
        id: 'r_$type',
        eventType: type,
        templateKey: type,
        enabled: true,
        mode: mode,
        sendAtMinutes: at,
        days: days ?? const {1, 2, 3, 4, 5, 6, 7});

SubscriberFacts sub(String id,
        {DateTime? exp,
        double debt = 0,
        bool confirmed = true,
        String consent = 'granted',
        bool stopped = false,
        String phone = '9647700000000',
        DateTime? promise}) =>
    SubscriberFacts(
        id: id,
        revision: 1,
        sourceUpdatedAt: now,
        portalDataAsOf: now,
        name: 'علي',
        phone: phone,
        expiresAt: exp,
        currentDebt: debt,
        identityConfirmed: confirmed,
        consent: Consent(status: consent, types: consentableEventTypes, at: now, source: 'المكتب'),
        messagingStopped: stopped,
        promiseAt: promise);

String r(String k, SubscriberFacts f, {required int days, double amount = 0, double remainingDebt = 0}) =>
    '$k|${f.name}|$days|$amount|$remainingDebt';

RulesEngine engine({bool auto = true, bool dry = false, Set<String> handled = const {}}) => RulesEngine(
      rules: {
        for (final t in [
          'expiry3d', 'expiry1d', 'expiryDay', 'afterExpiry', 'debtReminder', 'promiseDue',
          'debtPartial', 'debtPaid', 'archivedDebtPaid', 'renewal', 'debtAdded', 'outage', 'broadcast'
        ])
          t: rule(t)
      },
      render: r,
      autoSend: auto,
      dryRun: dry,
      handledEventIds: handled,
    );

void main() {
  test('معاينة تذكير اليوم السابق حسب بغداد دون إرساله مبكراً', () {
    final expiry = DateTime.utc(2026, 12, 4, 22); // 5 كانون الأول في بغداد.
    final seen = engine().evaluate(now, [
      sub('allowed', exp: expiry),
      sub('denied', exp: expiry, consent: 'denied'),
    ], preview: true);
    expect(seen.candidates.where((c) => c.message.eventType == 'expiry1d'), isEmpty);
    final forecast = seen.forecast.singleWhere((c) => c.message.eventType == 'expiry1d');
    expect(forecast.message.subscriberId, 'allowed');
    expect(forecast.message.scheduledAt, DateTime.utc(2026, 12, 4, 7));
    expect(seen.skipped.any((s) => s.subscriberId == 'denied' &&
        s.reason == 'consent_denied'), isTrue);
    final handled = engine(handled: {forecast.message.eventId})
        .evaluate(now, [sub('allowed', exp: expiry)], preview: true);
    expect(handled.forecast.where((c) => c.message.eventType == 'expiry1d'), isEmpty);
  });

  test('ثلاثة مشتركين قريبون من الانتهاء وثلاثون منتهياً', () {
    final result = engine().evaluate(now, [
      for (var i = 0; i < 30; i++)
        sub('expired-$i', exp: now.subtract(Duration(days: i + 1))),
      for (var i = 0; i < 3; i++)
        sub('eligible-$i', exp: now.add(const Duration(days: 1))),
    ]);
    expect(result.candidates.map((item) => item.message.subscriberId),
        unorderedEquals(['eligible-0', 'eligible-1', 'eligible-2']));
  });

  test('أيام الانتهاء بتوقيت بغداد: 3 أيام، يوم، يوم الانتهاء، واستبعاد المنتهي', () {
    DateTime exp(int days) => now.add(Duration(days: days));
    final e = engine().evaluate(now, [
      sub('a', exp: exp(3)),
      sub('b', exp: exp(1)),
      sub('c', exp: now.add(const Duration(hours: 10))), // نفس يوم بغداد
      sub('d', exp: exp(-1)),
      sub('e', exp: exp(10)),
    ]);
    final types = {for (final c in e.candidates) c.message.subscriberId: c.message.eventType};
    expect(types, {'a': 'expiry3d', 'b': 'expiry1d', 'c': 'expiryDay'});
    for (final c in e.candidates) {
      expect(c.message.requiresPortalData, isTrue);
      expect(c.message.validationRequired, isTrue);
    }
  });

  test('الوقت بتوقيت بغداد: 10:00 بغداد = 07:00 UTC، وينتهي آخر اليوم', () {
    final c = engine().evaluate(now, [sub('a', exp: now.add(const Duration(days: 3)))]).candidates.single;
    expect(c.message.scheduledAt, DateTime.utc(2026, 12, 3, 7));
    expect(c.message.expiresAt, DateTime.utc(2026, 12, 3, 21));
  });

  test('لا تذكير دين لمسدِّد، ولا تذكير انتهاء لمن جدّد (المرساة تتغيّر)', () {
    final e = engine().evaluate(now, [sub('paid', debt: 0), sub('renewed', exp: now.add(const Duration(days: 30)))]);
    expect(e.candidates, isEmpty);
    final before = engine().evaluate(now, [sub('x', exp: now.add(const Duration(days: 3)))]).candidates.single;
    final after = engine().evaluate(now, [sub('x', exp: now.add(const Duration(days: 33)))]).candidates;
    expect(after, isEmpty);
    expect(before.message.eventId, contains('expiry3d:x:'));
  });

  test('الاستبعادات: هوية غير مؤكدة، رافض، موقوف، رقم غير صالح', () {
    final e = engine().evaluate(now, [
      sub('u', debt: 5000, confirmed: false),
      sub('d', debt: 5000, consent: 'denied'),
      sub('s', debt: 5000, stopped: true),
      sub('p', debt: 5000, phone: '0770'),
    ]);
    expect(e.candidates, isEmpty);
    expect({for (final s in e.skipped) s.subscriberId: s.reason}, {
      'u': 'identity_unconfirmed',
      'd': 'consent_denied',
      's': 'messaging_stopped',
      'p': 'invalid_phone',
    });
  });

  test('منع التكرار: الحدث المعالَج (ومنه المُحاكى) لا يُصدر مرة ثانية', () {
    final first = engine(dry: true).evaluate(now, [sub('a', debt: 5000)]).candidates.single;
    expect(first.message.dryRun, isTrue);
    expect(first.message.idempotencyKey, startsWith('dry:'));
    final again = engine(handled: {first.message.eventId}).evaluate(now, [sub('a', debt: 5000)]);
    expect(again.candidates, isEmpty, reason: 'بعد إيقاف المحاكاة لا يتحول نفس الحدث لرسالة حقيقية');
  });

  test('الموافقة: غير محددة أو نوع غير موافق عليه = يدوي فقط، موافقة = تلقائي', () {
    final unk = engine().evaluate(now, [sub('a', debt: 5000, consent: 'unknown')]).candidates.single;
    expect(unk.manualOnly, isTrue);
    expect(unk.needsReview, isTrue);
    final partial = RulesEngine(rules: {'debtReminder': rule('debtReminder')}, render: r, autoSend: true)
        .evaluate(now, [
      SubscriberFacts(id: 'b', revision: 1, sourceUpdatedAt: now, phone: '9647700000000',
          currentDebt: 5000, identityConfirmed: true,
          consent: Consent(status: 'granted', types: const {'expiry1d'}, at: now, source: 'اتصال'))
    ]).candidates.single;
    expect(partial.manualOnly, isTrue);
    final ok = engine().evaluate(now, [sub('c', debt: 5000)]).candidates.single;
    expect(ok.manualOnly, isFalse);
    expect(ok.needsReview, isFalse);
  });

  test('الإرسال التلقائي متوقف افتراضياً: كل الرسائل للمراجعة', () {
    final c = engine(auto: false).evaluate(now, [sub('a', debt: 5000)]).candidates.single;
    expect(c.needsReview, isTrue);
    const def = RuleConfig(id: 'x', eventType: 'debtReminder', templateKey: 'k');
    expect(def.enabled, isFalse);
  });

  test('تسديد: إلغاء التذكيرات + تأكيد جزئي/كامل/مؤرشف بمفتاح العملية', () {
    final e = engine();
    final partial = e.onPayment(sub('a', debt: 2000), opId: 'op1', amount: 3000, now: now);
    expect(partial.cancel.requestId, 'cancel:pay:op1');
    expect(partial.cancel.eventTypes, contains('debtReminder'));
    expect(partial.confirm!.message.eventType, 'debtPartial');
    expect(partial.confirm!.message.idempotencyKey, 'debtPartial:a:op1');
    expect(e.onPayment(sub('a'), opId: 'op2', amount: 2000, now: now).confirm!.message.eventType, 'debtPaid');
    expect(e.onPayment(sub('a', debt: 5000), opId: 'op3', amount: 1000, now: now, archived: true)
        .confirm!.message.eventType, 'archivedDebtPaid');
  });

  test('تسديد لهوية غير مؤكدة: يُلغى التذكير لكن لا تُرسل رسالة مالية', () {
    final p = engine().onPayment(sub('a', confirmed: false), opId: 'op1', amount: 1, now: now);
    expect(p.cancel.subscriberId, 'a');
    expect(p.confirm, isNull);
    expect(p.skipped!.reason, 'identity_unconfirmed');
  });

  test('تجديد: إلغاء تذكيرات الانتهاء + رسالة التجديد', () {
    final x = engine().onRenewal(sub('a'), opId: 'op9', now: now);
    expect(x.cancel.eventTypes, containsAll(['expiry3d', 'expiry1d', 'expiryDay', 'afterExpiry']));
    expect(x.confirm!.message.eventType, 'renewal');
    expect(x.confirm!.message.requiresPortalData, isTrue);
  });

  test('رسالة عامة للموافقين صراحةً فقط، والعطل الجماعي لا يحتاج هوية مالية', () {
    final b = engine().bulk('broadcast', 'camp1',
        [sub('g', consent: 'granted'), sub('u', consent: 'unknown')], now);
    expect(b.candidates.map((c) => c.message.subscriberId), ['g']);
    expect(b.skipped.single.reason, 'consent_required');
    final o = engine().bulk('outage', 'inc1', [sub('n', confirmed: false)], now);
    expect(o.candidates.single.message.idempotencyKey, 'outage:n:inc1');
  });

  test('موعد وعد التسديد اليوم', () {
    final e = engine().evaluate(now, [sub('a', debt: 5000, promise: now.add(const Duration(hours: 5)))]);
    expect(e.candidates.map((c) => c.message.eventType), containsAll(['debtReminder', 'promiseDue']));
  });

  test('أداء: 5000 مشترك تقييم واحد بلا أي طلب شبكة', () {
    final subs = [
      for (var i = 0; i < 5000; i++)
        sub('s$i', debt: i % 3 == 0 ? 5000 : 0, exp: now.add(Duration(days: i % 10)))
    ];
    final sw = Stopwatch()..start();
    final e = engine().evaluate(now, subs);
    expect(e.candidates, isNotEmpty);
    expect(sw.elapsedMilliseconds, lessThan(5000));
  });

  group('تذكير ما بعد الانتهاء', () {
    // now = الخميس 07:00 بغداد.
    RulesEngine after(int days, {Set<int>? sendDays, Set<String> handled = const {}}) =>
        RulesEngine(
          rules: {
            'afterExpiry': rule('afterExpiry', days: sendDays).copyWith(afterDays: days),
          },
          render: r,
          autoSend: true,
          handledEventIds: handled,
        );
    final expired = sub('x', exp: now.subtract(const Duration(days: 2)));

    test('يخص من مضى على انتهائه العدد المحدد، بلا تكرار، ولا لمن جدّد', () {
      expect(after(0).evaluate(now, [expired]).candidates, isEmpty);
      expect(after(1).evaluate(now, [expired]).candidates, isEmpty);
      final c = after(2).evaluate(now, [expired]).candidates.single;
      expect(c.message.eventType, 'afterExpiry');
      expect(c.message.text, contains('|-2|'));
      expect(
          after(2, handled: {c.message.eventId}).evaluate(now, [expired]).candidates,
          isEmpty);
      expect(
          after(2).evaluate(now, [sub('x', exp: now.add(const Duration(days: 28)))]).candidates,
          isEmpty);
    });

    test('يوم غير مختار للإرسال يؤجله لأقرب يوم مختار', () {
      final c = after(2, sendDays: const {6}).evaluate(now, [expired]).candidates.single;
      expect(c.message.scheduledAt, DateTime.utc(2026, 12, 5, 7));
    });

    test('العدد يُحفظ ويُقرأ، وغيابه لا يغيّر شكل القواعد المخزّنة', () {
      final saved = rule('afterExpiry').copyWith(afterDays: 7);
      expect(RuleConfig.fromJson(saved.toJson(), eventType: 'afterExpiry').afterDays, 7);
      expect(rule('expiry1d').toJson().containsKey('afterDays'), isFalse);
      expect(
          RuleConfig.fromJson({'afterDays': 99}, eventType: 'afterExpiry').afterDays,
          RuleConfig.maxAfterDays);
    });
  });
}
