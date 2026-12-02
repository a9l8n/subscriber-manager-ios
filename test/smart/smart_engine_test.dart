import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/models/subscriber.dart';
import 'package:wakeel_app/services/smart/arabic_text.dart';
import 'package:wakeel_app/services/smart/smart_engine.dart';
import 'package:wakeel_app/services/smart/smart_groups.dart';
import 'package:wakeel_app/services/smart/smart_query.dart';

final _now = DateTime(2026, 12, 2, 10);

SmartInput _in({
  String id = 'a',
  String name = 'احمد',
  SubStatus status = SubStatus.active,
  int days = 20,
  bool connected = true,
  bool suspended = false,
  double debt = 0,
  DateTime? promise,
  DateTime? reminded,
  double? rx,
  DateTime? rxAt,
  String ont = '',
}) =>
    SmartInput(
      id: id,
      name: name,
      status: status,
      daysLeft: days,
      hoursLeft: days * 24.0 + 5,
      connected: connected,
      suspended: suspended,
      debt: debt,
      promiseDay: promise,
      lastReminder: reminded,
      rxDbm: rx,
      signalAt: rxAt,
      ontStatus: ont,
      now: _now,
    );

Subscriber _sub({
  String name = 'سيف',
  int days = 20,
  double debt = 0,
  bool connected = true,
  bool suspended = false,
}) =>
    Subscriber(
      id: name,
      name: name,
      start: DateTime.now().subtract(const Duration(days: 10)),
      end: DateTime(DateTime.now().year, DateTime.now().month,
          DateTime.now().day + days, 10),
      debt: debt,
      connected: connected,
      suspended: suspended,
      panelId: 'national',
    );

void main() {
  group('Smart Action', () {
    test('منتهي ← تجديد', () {
      final v = SmartEngine.evaluate(
          _in(status: SubStatus.expired, days: -3, connected: false));
      expect(v.primary, StatusKind.expired);
      expect(v.action, SmartActionKind.renew);
      expect(v.reason, contains('منتهٍ'));
    });
    test('قرب الانتهاء ولم يُذكَّر ← تذكير', () {
      final v = SmartEngine.evaluate(_in(status: SubStatus.nearEnd, days: 2));
      expect(v.action, SmartActionKind.remind);
      expect(v.needsReminder, isTrue);
    });
    test('قرب الانتهاء وتم تذكيره ← متابعة التجديد', () {
      final v = SmartEngine.evaluate(_in(
          status: SubStatus.nearEnd,
          days: 2,
          reminded: _now.subtract(const Duration(hours: 5))));
      expect(v.action, SmartActionKind.followRenewal);
      expect(v.needsReminder, isFalse);
    });
    test('بعد انقضاء مدة الفاصل يحتاج تذكيراً من جديد', () {
      final v = SmartEngine.evaluate(_in(
          status: SubStatus.nearEnd,
          days: 2,
          reminded: _now.subtract(const Duration(days: 3))));
      expect(v.needsReminder, isTrue);
    });
    test('دين مستحق ← تسديد، ووعد مستحق ← متابعة الوعد', () {
      expect(SmartEngine.evaluate(_in(debt: 5000)).action, SmartActionKind.pay);
      final p = SmartEngine.evaluate(
          _in(debt: 5000, promise: DateTime(2026, 12, 1)));
      expect(p.action, SmartActionKind.followPromise);
      expect(p.promiseDue, isTrue);
      final future = SmartEngine.evaluate(
          _in(debt: 5000, promise: DateTime(2026, 12, 9)));
      expect(future.promiseDue, isFalse);
    });
    test('إشارة ضعيفة حديثة ← فحص، وقديمة لا تُستعمل', () {
      final fresh = SmartEngine.evaluate(
          _in(rx: -26, rxAt: _now.subtract(const Duration(hours: 2))));
      expect(fresh.action, SmartActionKind.checkSignal);
      expect(fresh.primary, StatusKind.technical);
      expect(fresh.technicalNote, contains('-26.0'));
      final stale = SmartEngine.evaluate(
          _in(rx: -30, rxAt: _now.subtract(const Duration(days: 9))));
      expect(stale.weakSignal, isFalse);
      expect(stale.primary, StatusKind.active);
    });
    test('بدون قراءة فعلية لا يُخترع تنبيه فني', () {
      final v = SmartEngine.evaluate(_in());
      expect(v.weakSignal, isFalse);
      expect(v.technicalNote, isNull);
    });
    test('غير متصل ← فحص الاتصال', () {
      final v = SmartEngine.evaluate(_in(connected: false));
      expect(v.offline, isTrue);
      expect(v.action, SmartActionKind.checkConnection);
    });
    test('مقطوع إدارياً ← استئناف، ولا يُعدّ غير متصل', () {
      final v = SmartEngine.evaluate(_in(suspended: true, connected: false));
      expect(v.primary, StatusKind.suspended);
      expect(v.action, SmartActionKind.resume);
      expect(v.offline, isFalse);
    });
    test('ساري بلا مشاكل ← تفاصيل', () {
      final v = SmartEngine.evaluate(_in());
      expect(v.primary, StatusKind.active);
      expect(v.action, SmartActionKind.details);
      expect(v.inPriority, isFalse);
    });
    test('تعدد الحالات: لون الأولوية + مؤشرات ثانوية', () {
      final v = SmartEngine.evaluate(
          _in(status: SubStatus.expired, days: -2, debt: 9000, connected: false));
      expect(v.primary, StatusKind.expired);
      expect(v.secondary, contains(StatusKind.debt));
      expect(v.overdueDebt, isTrue);
    });
    test('ترتيب الألوان قابل للتعديل', () {
      final rules = SmartRules.defaults.copyWith(kindOrder: const [
        StatusKind.debt,
        StatusKind.expired,
        StatusKind.suspended,
        StatusKind.technical,
        StatusKind.nearEnd,
        StatusKind.active,
      ]);
      final v = SmartEngine.evaluate(
          _in(status: SubStatus.expired, days: -2, debt: 9000),
          rules: rules);
      expect(v.primary, StatusKind.debt);
    });
    test('الإعدادات تُحفظ وتُقرأ، والقيم التالفة ترجع للافتراضي', () {
      final r = SmartRules.defaults
          .copyWith(reminderGapDays: 5, priorityMinDebt: 25000);
      final back = SmartRules.fromJson(r.toJson());
      expect(back.reminderGapDays, 5);
      expect(back.priorityMinDebt, 25000);
      expect(back.kindOrder, SmartRules.defaults.kindOrder);
      expect(SmartRules.fromJson('x').reminderGapDays, 2);
      expect(
          SmartRules.fromJson({'order': ['debt'], 'gap': 999}).kindOrder,
          SmartRules.defaults.kindOrder);
    });
    test('أقل دين لوضع الأولوية', () {
      final rules = SmartRules.defaults.copyWith(priorityMinDebt: 50000);
      expect(SmartEngine.evaluate(_in(debt: 10000), rules: rules).inPriority,
          isFalse);
      expect(SmartEngine.evaluate(_in(debt: 60000), rules: rules).inPriority,
          isTrue);
    });
  });

  group('Smart Priority', () {
    test('المنتهي يسبق القريب والمدين يسبق الساري', () {
      final items = [
        _in(id: '1', name: 'ج', days: 20),
        _in(id: '2', name: 'ب', debt: 20000),
        _in(id: '3', name: 'أ', status: SubStatus.nearEnd, days: 1),
        _in(id: '4', name: 'د', status: SubStatus.expired, days: -4),
      ];
      final ranked = [
        for (final i in items) (v: SmartEngine.evaluate(i), i: i)
      ]..sort(SmartEngine.compare);
      expect([for (final r in ranked) r.i.id], ['4', '3', '2', '1']);
    });
    test('تعادل الدرجات يُحسم بالاسم ثم المعرّف (ترتيب ثابت)', () {
      final items = [
        _in(id: '9', name: 'سعد'),
        _in(id: '1', name: 'سعد'),
        _in(id: '5', name: 'ابراهيم'),
      ];
      final a = [for (final i in items) (v: SmartEngine.evaluate(i), i: i)]
        ..sort(SmartEngine.compare);
      final b = [for (final i in items.reversed) (v: SmartEngine.evaluate(i), i: i)]
        ..sort(SmartEngine.compare);
      expect([for (final r in a) r.i.id], [for (final r in b) r.i.id]);
      expect([for (final r in a) r.i.id], ['5', '1', '9']);
    });
  });

  group('Smart Search', () {
    test('تطبيع الحروف والأرقام', () {
      expect(ArabicText.normalize('أَحمد إبراهيم'), 'احمد ابراهيم');
      expect(ArabicText.normalize('مُنتهِيَة'), 'منتهيه');
      expect(ArabicText.normalize('٠٧٧٠١٢٣'), '0770123');
      expect(ArabicText.digitsOnly('+964 770 123 4567'), '07701234567');
    });
    test('المدينين المنتهية اشتراكاتهم', () {
      final q = SmartQuery.parse('المدينين المنتهية اشتراكاتهم');
      expect(q.debtOnly, isTrue);
      expect(q.sub, QSub.expired);
      expect(q.text, isEmpty);
    });
    test('المشتركين غير المتصلين', () {
      final q = SmartQuery.parse('المشتركين غير المتصلين');
      expect(q.conn, QConn.offline);
      expect(q.text, isEmpty);
    });
    test('المتصلين لا تلتبس بغير المتصلين', () {
      expect(SmartQuery.parse('المتصلين').conn, QConn.online);
    });
    test('المشتركين الذين تنتهي اشتراكاتهم غداً', () {
      final q = SmartQuery.parse('المشتركين الذين تنتهي اشتراكاتهم غداً');
      expect(q.exactDays, 1);
      expect(q.text, isEmpty);
    });
    test('أصحاب الإشارة الضعيفة', () {
      final q = SmartQuery.parse('المشتركين أصحاب الإشارة الضعيفة');
      expect(q.weakSignal, isTrue);
      expect(q.text, isEmpty);
    });
    test('المدينين بأكثر من 50 ألف دينار', () {
      final q = SmartQuery.parse('المدينين بأكثر من 50 ألف دينار');
      expect(q.minDebt, 50000);
      expect(q.debtOnly, isTrue);
      expect(q.text, isEmpty);
      final d = SmartQuery.parse('مدينين اكثر من ٥٠ الف');
      expect(d.minDebt, 50000);
    });
    test('اسم عادي يبقى نص بحث', () {
      final q = SmartQuery.parse('سيف علي');
      expect(q.hasStructured, isFalse);
      expect(q.text, 'سيف علي');
    });
    test('تطبيق الشروط على المشتركين', () {
      final q = SmartQuery.parse('المدينين بأكثر من 50 ألف');
      final rich = _sub(debt: 75000);
      final poor = _sub(debt: 20000);
      SmartVerdict ev(Subscriber s) =>
          SmartEngine.evaluate(SmartInput.fromSubscriber(s, now: DateTime.now()));
      expect(q.accepts(rich, ev(rich)), isTrue);
      expect(q.accepts(poor, ev(poor)), isFalse);
      final off = _sub(connected: false);
      expect(SmartQuery.parse('غير المتصلين').accepts(off, ev(off)), isTrue);
    });
    test('مطابقة النص: هاتف بصيغ مختلفة', () {
      final q = SmartQuery.parse('0770 123');
      expect(q.textMatches('سيف', '07701234567'), isTrue);
      expect(SmartQuery.parse('770123').textMatches('سيف', '07701234567'),
          isTrue);
      expect(SmartQuery.parse('999000').textMatches('سيف', '07701234567'),
          isFalse);
    });
  });

  group('Smart Groups', () {
    test('عضوية المجموعات المدمجة', () {
      final s = _sub(days: -2, debt: 1000);
      final v = SmartEngine.evaluate(SmartInput.fromSubscriber(s, now: DateTime.now()));
      bool inG(String id) =>
          SmartGroups.builtIn.firstWhere((g) => g.id == id).test(s, v, false);
      expect(inG('renew'), isTrue);
      expect(inG('overdue'), isTrue);
      expect(inG('fav'), isFalse);
      expect(SmartGroups.builtIn.firstWhere((g) => g.id == 'fav').test(s, v, true),
          isTrue);
    });
    test('مجموعة مخصصة تتحدّث تلقائياً من نص الاستعلام', () {
      final groups = SmartGroups.customFrom([
        {'id': 'c1', 'name': 'كبار المدينين', 'q': 'مدينين اكثر من 50 الف'},
        {'id': '', 'q': 'x'},
        'bad',
      ]);
      expect(groups, hasLength(1));
      final big = _sub(debt: 90000);
      final small = _sub(debt: 100);
      SmartVerdict ev(Subscriber s) =>
          SmartEngine.evaluate(SmartInput.fromSubscriber(s, now: DateTime.now()));
      expect(groups.first.test(big, ev(big), false), isTrue);
      expect(groups.first.test(small, ev(small), false), isFalse);
    });
  });

  test('نص المدة المتبقية بالأيام والساعات', () {
    expect(SmartEngine.remainingText(2, 2 * 24 + 5), 'بعد يومين و5 ساعات');
    expect(SmartEngine.remainingText(-3, -72), 'خلص قبل 3 أيام');
    expect(SmartEngine.remainingText(-145, -145 * 24), 'خلص قبل 145 يوم');
    expect(SmartEngine.remainingText(-1, -24), 'خلص قبل يوم');
    expect(SmartEngine.remainingText(0, 6), 'يخلص اليوم (بعد 6 ساعات)');
    expect(SmartEngine.remainingText(0, 2), 'يخلص اليوم (بعد ساعتين)');
    expect(SmartEngine.remainingText(1, 24), 'بعد يوم');
    expect(SmartEngine.remainingText(12, 12 * 24 + 11), 'بعد 12 يوم و11 ساعة');
  });
}
