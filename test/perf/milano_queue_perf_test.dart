// أداء مركز الواتساب مع 5000 مشترك على خادم وهمي: المزامنة بدفعات (ما طلب لكل مشترك)،
// وتحديث ثاني بدون تغيير ما يرسل مزامنة من جديد. الأرقام تُطبع للتقرير.
@Tags(['perf'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/messaging/gateway_models.dart';
import 'package:wakeel_app/services/messaging/milano_connect.dart';
import 'package:wakeel_app/services/messaging/milano_store.dart';
import 'package:wakeel_app/services/messaging/rules_engine.dart';

import '../support/mock_gateway.dart';

void main() {
  test('5000 مشترك: دفعات مزامنة، طابور، وتحديث ثاني رخيص', () async {
    final gw = MockGateway();
    final t0 = DateTime.utc(2026, 12, 3, 7);
    final clock = t0.add(const Duration(minutes: 5));
    final store = MilanoStore(MemoryMilanoPersistence(), debounce: const Duration(seconds: 5))
      ..serverUrl = 'https://gw.example.ts.net'
      ..quietEnabled = false;
    for (final t in ['debtReminder', 'expiry3d', 'expiry1d', 'expiryDay']) {
      store.rules = {
        ...store.rules,
        t: store.rules[t]!.copyWith(enabled: true, mode: RuleMode.auto, minDebt: 0, sendAtMinutes: 600),
      };
    }
    final subs = [
      for (var i = 0; i < 5000; i++)
        SubscriberFacts(
          id: 's$i',
          revision: 1,
          sourceUpdatedAt: t0,
          portalDataAsOf: t0,
          name: 'مشترك $i',
          phone: '9647${(700000000 + i).toString().padLeft(9, '0')}',
          expiresAt: t0.add(Duration(days: i % 10)),
          currentDebt: i % 3 == 0 ? 5000 : 0,
          identityConfirmed: true,
        )
    ];
    for (var i = 0; i < 5000; i += 2) {
      store.setConsent('s$i',
          Consent(status: 'granted', types: consentableEventTypes, at: t0, source: 'المكتب'));
    }
    final m = MilanoConnect(
        store: store,
        vault: MemoryTokenVault('secret'),
        facts: () => subs,
        now: () => clock,
        httpClient: gw.client);
    store.sendMode = SendMode.auto;

    final sw = Stopwatch()..start();
    await m.refresh();
    final first = sw.elapsedMilliseconds;
    final req1 = gw.requests;

    sw.reset();
    await m.refresh();
    final second = sw.elapsedMilliseconds;
    final req2 = gw.requests - req1;

    // ignore: avoid_print
    print('PERF-MILANO n=5000 first=${first}ms requests=$req1 second=${second}ms requests=$req2 '
        'queued=${gw.byKey.length} review=${m.review.length}');
    expect(gw.subscribers, hasLength(5000));
    expect(req1, lessThan(60), reason: 'دفعات (200 بالدفعة) مو طلب لكل مشترك');
    expect(req2, lessThan(10), reason: 'بدون تغيير ما تنعاد المزامنة');
    expect(gw.byKey, isNotEmpty);
    expect(m.review.every((c) => c.manualOnly), isTrue, reason: 'غير الموافقين يدوي فقط');
    expect(first, lessThan(20000));
    expect(second, lessThan(5000));
    store.dispose();
  });
}
