// تنقل مركز الإشعارات الفعلي: دفع الهدف فوق المركز، زر الرجوع (RTL)، إيماءة الرجوع الأصلية بآيفون،
// بقاء تمرير المركز وفلتره، وعزل نطاق الإشعار عن وضع تبويب المشتركين المحفوظ.
// ليست اختبار صحة رابط فقط: كل حالة تضغط الإشعار وترجع فعلاً وتفحص المكدس.
@Tags(['integration'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/screens/notification_center_screen.dart';
import 'package:wakeel_app/screens/subscriber_detail_screen.dart';
import 'package:wakeel_app/screens/subscribers_screen.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/notification_center.dart';

String _day(int offset) =>
    DateTime.now().add(Duration(days: offset)).toIso8601String();

Map<String, dynamic> _row(String id, String name, int days, bool online) => {
      'self': {'id': id},
      'customer': {'id': 'c$id', 'displayValue': name},
      'username': 'user$id',
      'expires': _day(days),
      'hasActiveSession': online,
      'status': days < 0 ? 'Expired' : 'Active',
      'bundle': {'displayValue': 'Fiber 35'},
    };

Map<String, dynamic> _cust(String id, String portal, String name, int debt,
        int renewIn) =>
    {
      'id': id,
      'portalSubscriptionId': portal,
      'name': name,
      'openingDebt': 0,
      'debt': debt,
      'renewalDate': _day(renewIn),
    };

/// يضبط AppState.i مباشرة (الصفحات المستهدفة تقرأ منه) بلا قاعدة بيانات ولا مزامنة.
void _seedState({String? savedMode}) {
  final s = AppState.i;
  s.notifier = (id, t, b, {String payload = ''}) async {};
  s.localState = {
    'customers': [
      _cust('a', 'p1', 'محمد', 1250000, 20),
      _cust('b', 'p2', 'علي', 0, 2),
      _cust('c', 'p3', 'سيف علي كريم', 35000, -5),
      _cust('d', 'p4', 'أحمد جاسم', 0, 30),
    ],
    'transactions': [],
    'closedPeriods': [],
    'settings': <String, dynamic>{
      if (savedMode != null)
        'subscribersUi': {'mode': savedMode, 'card': 'compact'},
    },
  };
  s.subs = [
    _row('p1', 'محمد', 20, true),
    _row('p2', 'علي', 2, false),
    _row('p3', 'سيف علي كريم', -5, false),
    _row('p4', 'أحمد جاسم', 30, true),
  ];
}

NotificationCenter _freshCenter() {
  final c = AppState.i.notifications;
  c.load(const []);
  return c;
}

Future<void> _showApp(WidgetTester t) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(390, 844);
  addTearDown(t.view.reset);
  _obs = _Obs();
  await t.pumpWidget(MaterialApp(
    navigatorObservers: [_obs],
    // منصة iOS: انتقال Cupertino وإيماءة الرجوع من الحافة
    theme: ThemeData(useMaterial3: true, platform: TargetPlatform.iOS),
    builder: (c, w) =>
        Directionality(textDirection: TextDirection.rtl, child: w!),
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: FilledButton(
            onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                    settings: const RouteSettings(
                        name: NotificationNavigator.centerRouteName),
                    builder: (_) =>
                        const NotificationCenterScreen(showReminders: false))),
            child: const Text('فتح المركز'),
          ),
        ),
      ),
    ),
  ));
  await t.tap(find.text('فتح المركز'));
  await t.pumpAndSettle();
}

Finder get _centerScrollable => find
    .descendant(
        of: find.byType(NotificationCenterScreen),
        matching: find.byType(Scrollable))
    .first;

double _centerOffset(WidgetTester t) =>
    t.state<ScrollableState>(_centerScrollable).position.pixels;

/// يتتبع مكدس المسارات المسمّاة فعلياً (يكشف التكديس أو الفقد) دون تعديل المكدس.
class _Obs extends NavigatorObserver {
  final List<Route<dynamic>> routes = [];
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      routes.add(route);
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      routes.remove(route);
  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      routes.remove(route);
  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    routes.remove(oldRoute);
    if (newRoute != null) routes.add(newRoute);
  }

  /// الأسماء من الأعلى إلى الأسفل (بلا المسار الجذر).
  List<String> get names => [
        for (final r in routes.reversed)
          if (r.settings.name != null && r.settings.name != '/') r.settings.name!
      ];
}

late _Obs _obs;

List<String> _stackNames(WidgetTester t) => _obs.names;

NotifRecord _group(NotificationCenter c, List<String> refs,
        {String title = 'انقطع مشتركان'}) =>
    c.record(
        link: NotifLink(NotifKind.group, 'offline:2026-12-02', refs: refs),
        title: title,
        body: 'مشتركون انقطعوا',
        type: NotifType.finance);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await initializeDateFormatting('en');
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  tearDown(() {
    NotificationNavigator.debugPageBuilder = null;
  });

  testWidgets('إشعار مجمّع: يفتح القائمة المفلترة بزر رجوع RTL ويرجع للمركز نفسه',
      (t) async {
    _seedState();
    final c = _freshCenter();
    final rec = _group(c, ['p2', 'p3']);
    await _showApp(t);
    expect(find.byType(NotificationCenterScreen), findsOneWidget);

    await t.tap(find.byKey(ValueKey('notif-${rec.id}')));
    await t.pumpAndSettle();

    expect(find.byType(SubscribersScreen), findsOneWidget);
    final back = find.byKey(const ValueKey('notif-target-back'));
    expect(back, findsOneWidget, reason: 'زر رجوع صريح بالقائمة المفلترة');
    // RTL: أول عنصر بالصف = اليمين، فزر الرجوع بالنصف الأيمن من الشاشة
    expect(t.getCenter(back).dx, greaterThan(390 / 2));
    expect(_stackNames(t), [
      NotificationNavigator.targetRouteName,
      NotificationNavigator.centerRouteName
    ]);

    await t.tap(back);
    await t.pumpAndSettle();
    expect(find.byType(SubscribersScreen), findsNothing);
    expect(find.byType(NotificationCenterScreen), findsOneWidget);
    expect(_stackNames(t), [NotificationNavigator.centerRouteName]);
    expect(t.takeException(), isNull);
  });

  testWidgets('الرجوع من الهدف يحفظ تمرير المركز وفلتر النوع', (t) async {
    _seedState();
    final c = _freshCenter();
    // 25 إشعار مالي (يملؤون الشاشة) + إشعار «انقطاع» لن يظهر بفلتر «العمليات المالية»
    final target = _group(c, ['p2', 'p3'], title: 'مجموعة بآخر القائمة');
    for (var i = 0; i < 25; i++) {
      c.record(
          link: NotifLink(NotifKind.ticket, 't$i'),
          title: 'إشعار مالي $i',
          body: 'نص $i',
          type: NotifType.finance,
          at: DateTime.now().add(Duration(minutes: i + 1)));
    }
    c.record(
        link: const NotifLink(NotifKind.ticket, 'off'),
        title: 'إشعار انقطاع',
        body: 'نص',
        type: NotifType.offline);
    await _showApp(t);

    await t.tap(find.byKey(const ValueKey('inbox-categories')));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(ChoiceChip, NotifType.finance.label));
    await t.pumpAndSettle();
    expect(find.text('إشعار انقطاع'), findsNothing);

    final targetCard = find.byKey(ValueKey('notif-${target.id}'));
    await t.dragUntilVisible(targetCard, _centerScrollable, const Offset(0, -200));
    await t.pumpAndSettle();
    final before = _centerOffset(t);
    expect(before, greaterThan(100), reason: 'المركز ممرَّر فعلاً قبل الضغط');

    await t.tap(targetCard);
    await t.pumpAndSettle();
    expect(find.byType(SubscribersScreen), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('notif-target-back')));
    await t.pumpAndSettle();

    expect(_centerOffset(t), before, reason: 'نفس موضع التمرير بعد الرجوع');
    // شريط الفلاتر أعلى القائمة وبعيد عن الجزء الظاهر (ListView كسول)، فنمرّر لأعلى لنراه
    // بعد أن تأكدنا من بقاء موضع التمرير.
    final chipFinder = find.widgetWithText(ChoiceChip, NotifType.finance.label);
    await t.dragUntilVisible(
        chipFinder, _centerScrollable, const Offset(0, 300));
    final chip = t.widget<ChoiceChip>(chipFinder);
    expect(chip.selected, isTrue, reason: 'الفلتر محفوظ بعد الرجوع');
    expect(find.text('إشعار انقطاع'), findsNothing);
  });

  testWidgets('إيماءة الرجوع الأصلية بآيفون (سحب من الحافة بـRTL) تعيد للمركز',
      (t) async {
    _seedState();
    final c = _freshCenter();
    final rec = _group(c, ['p2', 'p3']);
    await _showApp(t);
    await t.tap(find.byKey(ValueKey('notif-${rec.id}')));
    await t.pumpAndSettle();
    expect(find.byType(SubscribersScreen), findsOneWidget);

    // بـRTL تبدأ الإيماءة من الحافة اليمنى وتسحب لليسار
    await t.dragFrom(const Offset(388, 400), const Offset(-300, 0));
    await t.pumpAndSettle();

    expect(find.byType(SubscribersScreen), findsNothing);
    expect(find.byType(NotificationCenterScreen), findsOneWidget);
    expect(_stackNames(t), [NotificationNavigator.centerRouteName]);
  });

  testWidgets(
      'نطاق الإشعار: لا يقرأ وضع التبويب المحفوظ ولا يكتب فوقه، والعدّادات داخل النطاق',
      (t) async {
    // الوضع المحفوظ «المالية» كان يخفي مشتركي الإشعار الذين بلا دين فيظهر عدد أقل من العدّادات
    _seedState(savedMode: 'finance');
    final c = _freshCenter();
    final rec = _group(c, ['p1', 'p2', 'p3']);
    await _showApp(t);
    await t.tap(find.byKey(ValueKey('notif-${rec.id}')));
    await t.pumpAndSettle();

    expect(find.textContaining('من الإشعار: 3 من 3 مشترك'), findsOneWidget,
        reason: 'كل مشتركي الإشعار ظاهرون (الوضع «الكل») رغم الوضع المحفوظ');
    await t.tap(find.byTooltip('فلاتر متقدمة'));
    await t.pumpAndSettle();
    // كل أعداد أوضاع العرض ضمن نطاق الإشعار (≤ 3) لا ضمن كل المشتركين
    final chips = find.byType(ChoiceChip);
    for (final w in t.widgetList<ChoiceChip>(chips)) {
      final label = w.label;
      if (label is! Text) continue;
      final m = RegExp(r'\s(\d+)$').firstMatch(label.data ?? '');
      if (m != null) {
        expect(int.parse(m.group(1)!), lessThanOrEqualTo(3),
            reason: '${label.data}');
      }
    }

    // تغيير الوضع داخل القائمة المفلترة لا يغيّر الوضع المحفوظ للتبويب الرئيسي
    await t.tap(find
        .descendant(
            of: find.byType(ChoiceChip),
            matching: find.textContaining(RegExp(r'^الاشتراكات \d+$')))
        .first);
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await t.pump();
    final ui = AppState.i.settings['subscribersUi'] as Map;
    expect(ui['mode'], 'finance');
  });

  testWidgets('كل أنواع الأهداف: الضغط ثم الرجوع الفعلي يعيد للمركز بلا تكديس',
      (t) async {
    _seedState();
    final c = _freshCenter();
    // مشترك وقائمة مجمّعة: صفحات حقيقية. تذكرة وعملية: صفحاتهما الحقيقية تحتاج الشبكة،
    // فتُستبدل هنا بصفحة بسيطة ذات AppBar (مثلها) لاختبار المكدس والرجوع فقط.
    // الهدف يجب أن يكون «موجوداً» محلياً وإلا يُعرض «ما عاد متوفر» ولا تُدفع صفحة (وهذا سلوك صحيح):
    // نزرع تذكرة وعملية معروفتين ليصل الضغط للصفحة البديلة.
    (AppState.i.localState['settings'] as Map<String, dynamic>)['ticketSnapshot'] = {
      'T1': {'s': 'open'}
    };
    AppState.i.localState['transactions'] = [
      {'id': 'op1'}
    ];
    final sub = c.record(
        link: const NotifLink(NotifKind.subscriber, 'p1'),
        title: 'مشترك',
        body: 'تفاصيل',
        type: NotifType.nearEnd);
    final grp = _group(c, ['p2', 'p3']);
    final ticket = c.record(
        link: const NotifLink(NotifKind.ticket, 'T1'),
        title: 'تذكرة',
        body: 'صيانة',
        type: NotifType.ticket);
    final op = c.record(
        link: const NotifLink(NotifKind.operation, 'op1'),
        title: 'عملية',
        body: 'مالية',
        type: NotifType.finance);
    NotificationNavigator.debugPageBuilder = (state, r, lookup) {
      if (r.link.kind == NotifKind.ticket || r.link.kind == NotifKind.operation) {
        return Scaffold(appBar: AppBar(title: Text('صفحة ${r.title}')));
      }
      return null;
    };
    await _showApp(t);

    for (final r in [sub, grp, ticket, op]) {
      await t.tap(find.byKey(ValueKey('notif-${r.id}')));
      await t.pumpAndSettle();
      expect(find.byType(NotificationCenterScreen), findsNothing,
          reason: 'الهدف فوق المركز (${r.title})');
      expect(_stackNames(t), [
        NotificationNavigator.targetRouteName,
        NotificationNavigator.centerRouteName
      ], reason: r.title);
      if (r.link.kind == NotifKind.subscriber) {
        expect(find.byType(SubscriberDetailScreen), findsOneWidget);
      }
      await t.pageBack();
      await t.pumpAndSettle();
      expect(find.byType(NotificationCenterScreen), findsOneWidget,
          reason: 'رجع للمركز بعد ${r.title}');
      expect(_stackNames(t), [NotificationNavigator.centerRouteName]);
    }
    expect(t.takeException(), isNull);
  });

  testWidgets(
      'ضغط إشعار جديد والتطبيق مفتوح على إشعار (تشغيل بارد/قفل): يرجع للمركز بدل تكديس نسخة ثانية',
      (t) async {
    _seedState();
    final c = _freshCenter();
    final a = _group(c, ['p2', 'p3'], title: 'الأول');
    final b = c.record(
        link: const NotifLink(NotifKind.subscriber, 'p1'),
        title: 'الثاني',
        body: 'ب',
        type: NotifType.nearEnd);
    await _showApp(t);
    await t.tap(find.byKey(ValueKey('notif-${a.id}')));
    await t.pumpAndSettle();
    expect(find.byType(SubscribersScreen), findsOneWidget);

    // نفس تسلسل Shell._openPendingNotification: ensureCenter ثم فتح الهدف
    final nav = t.state<NavigatorState>(find.byType(Navigator).first);
    expect(NotificationNavigator.ensureCenter(nav), isTrue,
        reason: 'المركز موجود أصلاً فلا يُدفع ثانية');
    await t.pumpAndSettle();
    final ctx = t.element(find.byType(NotificationCenterScreen));
    NotificationNavigator.open(ctx, AppState.i, b);
    await t.pumpAndSettle();
    expect(_stackNames(t), [
      NotificationNavigator.targetRouteName,
      NotificationNavigator.centerRouteName
    ], reason: 'مركز واحد + هدف واحد');

    // بلا مركز بالمكدس (تشغيل بارد): يُدفع المركز ثم الهدف فوقه
    await t.pageBack();
    await t.pumpAndSettle();
    nav.popUntil((r) => r.isFirst);
    await t.pumpAndSettle();
    expect(NotificationNavigator.ensureCenter(nav), isFalse);
    await t.pumpAndSettle();
    expect(_stackNames(t), [NotificationNavigator.centerRouteName]);
  });
}
