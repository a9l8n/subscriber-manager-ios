// السبب الجذري للتقطيع أثناء مزامنة الإشارة: كل دفعة قراءات (~كل 0.8 ثانية) كانت تستدعي
// notifyListeners على حالة التطبيق كلها، فيزيد revision ويُعاد بناء الفهرس الذكي لكل المشتركين
// وتُعاد حسابات الديون والإحصائيات وتُطلق مزامنة MILANO وتُعاد بناء كل التبويبات.
// بعد الإصلاح: القراءة تحدّث صف المشترك فقط وتُعلم مستمعي الإشارة فقط.
// القياسات هنا زمن معالجة على جهاز الاختبار (ليست FPS على آيفون حقيقي).
@Tags(['integration'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/smart/signal_cache.dart';
import 'package:wakeel_app/services/smart/smart_index.dart';

Map<String, dynamic> _row(int i) => {
      'self': {'id': 'p$i'},
      'customer': {'id': 'c$i', 'displayValue': 'مشترك رقم $i'},
      'username': 'user$i',
      'expires': DateTime.now().add(Duration(days: i % 40 - 5)).toIso8601String(),
      'hasActiveSession': i % 3 != 0,
      'status': 'Active',
      'bundle': {'displayValue': 'Fiber 35'},
    };

void _seed(int n) {
  SignalCache.clearForTest();
  final s = AppState.i;
  s.localState = {
    'customers': [],
    'transactions': [],
    'closedPeriods': [],
    'settings': <String, dynamic>{},
  };
  s.subs = [for (var i = 0; i < n; i++) _row(i)];
  s.markDataChanged();
}

void main() {
  test('قراءة إشارة جديدة: لا إعادة بناء للفهرس ولا إشعار لمستمعي بيانات التطبيق', () {
    _seed(5000);
    final s = AppState.i;
    final sw = Stopwatch()..start();
    final idx = SmartIndex.of(s);
    final fullBuildUs = sw.elapsedMicroseconds;
    expect(idx.rows.length, 5000);

    var appNotified = 0;
    void listener() => appNotified++;
    s.addListener(listener);
    final rev = s.revision;
    final tick = s.rxTick.value;

    // دفعة 25 قراءة (مثل دفعة المزامنة)
    final users = {for (var i = 0; i < 25; i++) 'user${i * 7}'};
    for (final u in users) {
      SignalCache.record(u, 'Up', -29, at: DateTime.now());
    }
    sw
      ..reset()
      ..start();
    s.rxApplied(users);
    final batchUs = sw.elapsedMicroseconds;
    s.removeListener(listener);

    expect(appNotified, 0, reason: 'لا إعادة بناء لكل الواجهات ولا مزامنة MILANO');
    expect(s.revision, rev, reason: 'لا إبطال لذاكرة الحسابات الثقيلة');
    expect(s.rxTick.value, tick + 1, reason: 'نبضة واحدة لواجهات الإشارة');
    final after = SmartIndex.of(s);
    expect(after.key, idx.key, reason: 'نفس المفتاح: ما انعاد البناء الكامل');
    expect(after.rows[7].rxDbm, -29);
    expect(after.rows[8].rxDbm, isNull);
    // ignore: avoid_print
    print('PERF RX n=5000 batch=25: قبل الإصلاح (بناء كامل لكل دفعة) '
        '${(fullBuildUs / 1000).toStringAsFixed(1)}ms ← بعده (تحديث الصفوف المتأثرة) '
        '${(batchUs / 1000).toStringAsFixed(1)}ms');
    expect(batchUs, lessThan(fullBuildUs));
  });

  test('قراءة لمستخدم غير موجود أو دفعة فارغة: لا نبضة ولا تغيير', () {
    _seed(200);
    final s = AppState.i;
    SmartIndex.of(s);
    final tick = s.rxTick.value;
    s.rxApplied({});
    s.rxApplied({'nobody'});
    expect(s.rxTick.value, tick);
  });
}
