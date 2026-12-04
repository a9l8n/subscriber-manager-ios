// واجهة مركز الواتساب: كل التبويبات ومحرر القوالب ولوحة المشترك تنعرض بلا أخطاء (بدون ربط وبدون شبكة).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:wakeel_app/screens/milano/whatsapp_center_screen.dart';
import 'package:wakeel_app/services/messaging/gateway_models.dart';
import 'package:wakeel_app/services/messaging/milano_connect.dart';
import 'package:wakeel_app/services/messaging/milano_store.dart';
import 'package:wakeel_app/services/messaging/rules_engine.dart';
import 'package:wakeel_app/widgets/milano_subscriber_panel.dart';

MilanoConnect controller() {
  final store = MilanoStore(MemoryMilanoPersistence(), debounce: Duration.zero);
  final now = DateTime.utc(2026, 12, 3, 7, 5);
  store.rules = {
    ...store.rules,
    'debtReminder': store.rules['debtReminder']!.copyWith(enabled: true, mode: RuleMode.review, minDebt: 0),
  };
  return MilanoConnect(
    store: store,
    vault: MemoryTokenVault(),
    now: () => now,
    facts: () => [
      SubscriberFacts(
          id: 'a', revision: 1, sourceUpdatedAt: now, portalDataAsOf: now, name: 'علي',
          phone: '9647700000000', currentDebt: 5000, identityConfirmed: true),
    ],
  );
}

void bigScreen(WidgetTester t) {
  t.view.physicalSize = const Size(1000, 2400);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
}

Widget app(Widget home) => MaterialApp(
      home: Directionality(textDirection: TextDirection.rtl, child: home),
    );

void main() {
  // نفس تهيئة التطبيق (main.dart) لبيانات تنسيق التاريخ
  setUpAll(() => initializeDateFormatting('ar'));

  testWidgets('كل تبويبات المركز تنعرض، والطابور يبيّن رسالة المراجعة اليدوية', (t) async {
    bigScreen(t);
    final m = controller();
    await t.pumpWidget(app(WhatsAppCenterScreen(controller: m)));
    await t.pumpAndSettle();
    expect(find.text('إيقاف طارئ لكل الإرسال'), findsOneWidget);
    expect(find.text('غير مربوط'), findsOneWidget);
    for (final tab in ['الطابور', 'السجل', 'القواعد', 'القوالب', 'المكتب', 'الربط', 'الحالة']) {
      await t.tap(find.text(tab));
      await t.pumpAndSettle();
    }
    await t.tap(find.text('الطابور'));
    await t.pumpAndSettle();
    expect(find.text('علي'), findsOneWidget);
    expect(find.text('يدوي فقط'), findsOneWidget, reason: 'موافقة غير محددة = يدوي فقط');
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('الرجوع من طابور مركز الواتساب 30 مرة ثم فتح الإعدادات من المركز', (t) async {
    bigScreen(t);
    final m = controller();
    await t.pumpWidget(app(Builder(builder: (context) => Scaffold(body: TextButton(
      onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => WhatsAppCenterScreen(controller: m, initialTab: CenterTab.queue))),
      child: const Text('فتح الطابور'),
    )))));
    for (var i = 0; i < 30; i++) {
      await t.tap(find.text('فتح الطابور'));
      await t.pumpAndSettle();
      expect(find.text('الطابور'), findsOneWidget);
      if (i == 0) {
        await t.tap(find.byTooltip('إعدادات الرسائل والتنبيهات'));
        await t.pumpAndSettle();
        expect(find.text('الإرسال اليدوي من الموبايل'), findsOneWidget);
        await t.pageBack();
        await t.pumpAndSettle();
      }
      await t.pageBack();
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    }
    await t.pumpWidget(const SizedBox());
    m.dispose();
  });

  testWidgets('إغلاق محرر بيانات المكتب أثناء خروج نافذة التحرير', (t) async {
    bigScreen(t);
    final m = controller();
    addTearDown(m.dispose);
    await t.pumpWidget(app(WhatsAppCenterScreen(controller: m, initialTab: CenterTab.office)));
    await t.pumpAndSettle();
    await t.tap(find.textContaining('اسم المكتب').first);
    await t.pumpAndSettle();
    await t.tap(find.text('إلغاء'));
    await t.pump(const Duration(milliseconds: 25));
    expect(t.takeException(), isNull);
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('محرر القوالب: معاينة كمحادثة واتساب وتنبيه المتغير الغلط', (t) async {
    bigScreen(t);
    final m = controller();
    await t.pumpWidget(app(WhatsAppCenterScreen(controller: m, initialTab: CenterTab.templates)));
    await t.pumpAndSettle();
    await t.tap(find.text('قبل الانتهاء بـ 3 أيام'));
    await t.pumpAndSettle();
    expect(find.text('المعاينة (مشترك تجريبي)'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'هلا {name} {wrongVar}');
    await t.pump();
    expect(find.textContaining('متغيرات غير معروفة'), findsOneWidget);
    expect(find.textContaining('هلا علي حسين'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('لوحة المشترك: الموافقة غير محددة وسجل التواصل فارغ', (t) async {
    bigScreen(t);
    final m = controller();
    await m.init();
    m.store.setConsent('a', Consent(status: 'granted', types: const {'debtReminder'},
        at: DateTime.utc(2026, 12, 1), source: 'بالمكتب'));
    await t.pumpWidget(app(Scaffold(
        body: SingleChildScrollView(child: MilanoSubscriberPanel(
            subscriberId: 'a', controller: m, lastReminderOf: (_) => null)))));
    await t.pumpAndSettle();
    expect(find.text('موافق'), findsOneWidget);
    expect(find.textContaining('بالمكتب'), findsOneWidget);
    expect(find.text('ماكو تواصل مسجّل بعد'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
  });
}
