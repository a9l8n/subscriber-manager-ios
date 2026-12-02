// الشاشة الحقيقية لتفاصيل المشترك (ZEUS MONOLITH BLADE) بكل الثيمات ومقاسات الآيفون
// وحالات الاشتراك والأسماء الطويلة وغياب البيانات الفنية. بلا شبكة (panelId=null).
@Tags(['integration'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:wakeel_app/core/theme.dart';
import 'package:wakeel_app/models/subscriber.dart';
import 'package:wakeel_app/screens/subscriber_detail_screen.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/widgets/glass_nav.dart';
import 'package:wakeel_app/widgets/optical_radar.dart';
import 'package:wakeel_app/widgets/service_control.dart';

Subscriber _sub({
  String name = 'علي',
  String phone = '07701234567',
  String plan = 'FTTH BASIC',
  int days = 20,
  double debt = 0,
  bool suspended = false,
  bool online = true,
}) =>
    Subscriber(
      id: 'p1',
      name: name,
      phone: phone,
      username: 'user1',
      planType: plan,
      price: 35000,
      debt: debt,
      start: DateTime.now().subtract(const Duration(days: 10)),
      end: DateTime.now().add(Duration(days: days)),
      connected: online,
      suspended: suspended,
      apiStatus: days < 0 ? 'Expired' : 'Active',
    );

/// نفس التحقق السابق (بلا استثناء)، مع طباعة نص الخطأ الكامل (مثل Overflow ومكانه) بسبب الفشل.
void _expectNoError(WidgetTester t) {
  final ex = t.takeException();
  expect(ex, isNull,
      reason: ex is FlutterError ? ex.toStringDeep() : '$ex');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await initializeDateFormatting('en');
    AppState.i.localState = {
      'customers': [],
      'transactions': [],
      'closedPeriods': [],
      'settings': <String, dynamic>{},
    };
  });

  final themes = <String, ThemeData>{
    for (final p in AppTheme.palettes)
      p.id: ThemeData(
          useMaterial3: true,
          brightness: Brightness.dark,
          scaffoldBackgroundColor: p.bg,
          colorScheme: ColorScheme.fromSeed(
                  seedColor: p.primary, brightness: Brightness.dark)
              .copyWith(
                  primary: p.primary,
                  onPrimary: p.onPrimary,
                  surface: p.surface,
                  onSurface: p.text,
                  onSurfaceVariant: p.muted)),
    'light': ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2F6BE8))),
  };

  final sizes = <String, Size>{
    'SE': const Size(320, 568),
    '13mini': const Size(375, 812),
    '15': const Size(390, 844),
    'ProMax': const Size(430, 932),
  };

  final cases = <String, Subscriber>{
    'فعّال': _sub(),
    'قريب ينتهي + دين': _sub(days: 2, debt: 1250000),
    'منتهي': _sub(days: -40, debt: 35000, online: false),
    'مقطوع إدارياً': _sub(suspended: true, online: false),
    'اسم طويل جداً': _sub(
        name:
            'محمد عبد الرحمن عبد الله الحسيني البغدادي الكعبي الموسوي الطويل جداً جداً'),
    'بلا هاتف ولا نوع اشتراك': _sub(phone: '', plan: ''),
  };

  Future<void> pump(
      WidgetTester t, ThemeData theme, Size logical, Subscriber s) async {
    t.view.devicePixelRatio = 2;
    t.view.physicalSize = logical * 2;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      theme: theme,
      debugShowCheckedModeBanner: false,
      builder: (c, w) =>
          Directionality(textDirection: TextDirection.rtl, child: w!),
      home: SubscriberDetailScreen(sub: s),
    ));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
  }

  for (final c in cases.entries) {
    for (final sz in sizes.entries) {
      testWidgets('${c.key} على ${sz.key}: بلا overflow وبلا شريط سفلي',
          (t) async {
        await pump(t, themes['light']!, sz.value, c.value);
        _expectNoError(t);
        expect(find.byType(GlassNavBar), findsNothing,
            reason: 'لا شريط تنقل بتفاصيل المشترك');
        // القائمة كسولة: نمرّر حتى يُبنى القسمان قبل التأكد من وجودهما
        await t.dragUntilVisible(find.byType(ServiceControl),
            find.byType(ListView), const Offset(0, -120));
        expect(find.byType(ServiceControl), findsOneWidget);
        await t.dragUntilVisible(find.byType(OpticalRadar),
            find.byType(ListView), const Offset(0, -120));
        expect(find.byType(OpticalRadar), findsOneWidget);
        // تمرير حتى الأقسام القابلة للتوسيع وفتحها، ثم لآخر الصفحة
        for (final title in ['المعلومات الشخصية', 'معلومات فنية إضافية']) {
          await t.dragUntilVisible(find.text(title), find.byType(ListView),
              const Offset(0, -120));
          await t.tap(find.text(title));
          await t.pump(const Duration(milliseconds: 300));
        }
        await t.drag(find.byType(ListView), const Offset(0, -4000));
        await t.pump();
        _expectNoError(t);
      });
    }
  }

  for (final e in themes.entries) {
    testWidgets('كل الثيمات: ${e.key}', (t) async {
      await pump(t, e.value, sizes['15']!, cases['قريب ينتهي + دين']!);
      _expectNoError(t);
      expect(find.text('FTTH BASIC'), findsOneWidget);
      expect(find.text('التحكم بالخدمة'), findsOneWidget);
      expect(find.text('OPTICAL RADAR'), findsOneWidget);
    });
  }
}
