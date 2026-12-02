import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/smart/smart_engine.dart';
import 'package:wakeel_app/widgets/blade_detail.dart';
import 'package:wakeel_app/widgets/optical_radar.dart';
import 'package:wakeel_app/widgets/service_control.dart';

/// يركّب نفس ترتيب تفاصيل المشترك (ZEUS MONOLITH BLADE) بمكوّناته الحقيقية،
/// ويجرّبه بمقاسات آيفون مختلفة وأسماء طويلة وغياب البيانات الفنية.
Widget _page({
  required String name,
  required String phone,
  double? rx,
  bool adminCut = false,
  bool ontKnown = true,
  StatusKind kind = StatusKind.active,
  String plan = 'FTTH BASIC',
  String tech = 'FAT-12',
  String debt = '1,250,000',
  Brightness brightness = Brightness.light,
}) {
  return MaterialApp(
    theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF1B9C85),
        brightness: brightness),
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        body: SafeArea(
          child: ListView(padding: const EdgeInsets.all(14), children: [
            BladeIdentityCard(
                name: name,
                phone: phone,
                accent: Colors.green,
                onCopyPhone: () {}),
            const SizedBox(height: 10),
            BladeStatusTrio(
                subscription: kind == StatusKind.expired ? 'منتهي' : 'فعّال',
                subscriptionKind: kind,
                ont: ontKnown ? 'متصل' : 'ماكو جلسة',
                ontOnline: ontKnown,
                ontKnown: ontKnown,
                adminCut: adminCut),
            const SizedBox(height: 10),
            BladePlanCard(plan: plan),
            const SizedBox(height: 10),
            Row(children: [
              BladeStat(label: 'الدين', value: debt),
              const SizedBox(width: 8),
              const BladeStat(label: 'مبلغ التجديد', value: '35,000'),
              const SizedBox(width: 8),
              const BladeStat(label: 'المتبقي', value: 'منذ 120 يوم'),
            ]),
            const SizedBox(height: 10),
            ServiceControl(suspended: adminCut, busy: false, onToggle: () {}),
            const SizedBox(height: 10),
            Row(children: [
              BladeIconAction(
                  icon: Icons.notifications_active_outlined,
                  label: 'تذكير',
                  onTap: () {}),
              const SizedBox(width: 8),
              BladeIconAction(
                  icon: Icons.share_outlined, label: 'مشاركة', onTap: () {}),
              const SizedBox(width: 8),
              BladeIconAction(
                  icon: Icons.chat_rounded, label: 'واتساب', onTap: () {}),
              const SizedBox(width: 8),
              BladeIconAction(
                  icon: Icons.call_rounded, label: 'اتصال', onTap: () {}),
            ]),
            const SizedBox(height: 10),
            BladePanel(child: Center(child: OpticalRadar(rxDbm: rx))),
            const SizedBox(height: 10),
            BladePanel(
              child: BladeTechGrid(cells: [
                BladeTechCell(label: 'FAT', value: tech),
                BladeTechCell(label: 'FDT', value: tech),
                BladeTechCell(label: 'VENDOR', value: tech),
                BladeTechCell(label: 'SERIAL', value: tech),
              ]),
            ),
            const SizedBox(height: 10),
            BladeExpandable(
              title: 'المعلومات الشخصية',
              icon: Icons.person_outline_rounded,
              initiallyExpanded: true,
              children: [
                BladeInfoRow('اليوزر', 'user_with_a_very_long_name_$name',
                    onCopy: () {}),
                BladeInfoRow('آيبي المشترك (IP)', '10.20.30.40', onLink: () {}),
              ],
            ),
            const SizedBox(height: 10),
            BladeAdminGrid(tiles: [
              for (final l in const [
                'إضافة دين',
                'وعد تسديد',
                'السجل',
                'الإدارة',
                'الطباعة',
                'التعديل'
              ])
                BladeAdminTile(icon: Icons.history, label: l, onTap: () {}),
            ]),
          ]),
        ),
      ),
    ),
  );
}

/// نفس التحقق السابق (بلا استثناء)، مع طباعة نص الخطأ الكامل (مثل Overflow ومكانه) بسبب الفشل.
void _expectNoError(WidgetTester t) {
  final ex = t.takeException();
  expect(ex, isNull,
      reason: ex is FlutterError ? ex.toStringDeep() : '$ex');
}

void main() {
  const longName =
      'عبد الرحمن محمد حسين علي الموسوي الكعبي البغدادي أبو جاسم الطويل جداً';
  final sizes = <String, Size>{
    'iPhone SE 320': const Size(320, 568),
    'iPhone 13 mini 375': const Size(375, 812),
    'iPhone 15 390': const Size(390, 844),
    'iPhone Pro Max 430': const Size(430, 932),
  };
  for (final e in sizes.entries) {
    for (final b in Brightness.values) {
      for (final scale in [1.0, 1.4]) {
        testWidgets('بلا Overflow: ${e.key} ${b.name} خط×$scale', (t) async {
          t.view.devicePixelRatio = 1;
          t.view.physicalSize = e.value;
          addTearDown(t.view.reset);
          await t.pumpWidget(MediaQuery(
            data: MediaQueryData(
                size: e.value, textScaler: TextScaler.linear(scale)),
            child: _page(
                name: longName,
                phone: '07701234567',
                rx: -23.4,
                adminCut: true,
                kind: StatusKind.expired,
                brightness: b),
          ));
          _expectNoError(t);
          // تمرير للأسفل يتأكد من رسم كل الأقسام
          await t.drag(find.byType(ListView), const Offset(0, -3000));
          await t.pump();
          _expectNoError(t);
        });
      }
    }
  }

  testWidgets('غياب البيانات: بلا هاتف ولا RX ولا بيانات فنية ولا نوع اشتراك',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 568);
    addTearDown(t.view.reset);
    await t.pumpWidget(_page(
        name: '',
        phone: '',
        rx: null,
        ontKnown: false,
        plan: '',
        tech: '',
        debt: '0'));
    _expectNoError(t);
    expect(find.text('مشترك بلا اسم'), findsOneWidget);
    expect(find.text('ماكو رقم هاتف'), findsOneWidget);
    expect(find.text('FTTH'), findsOneWidget);
    expect(find.text('ماكو جلسة'), findsOneWidget);
    expect(find.text('—'), findsWidgets);
  });

  testWidgets('الحالات الثلاث منفصلة والإجراءات قابلة للضغط', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 844);
    addTearDown(t.view.reset);
    await t.pumpWidget(_page(name: 'علي', phone: '0770', adminCut: true));
    expect(find.text('فعّال'), findsOneWidget);
    expect(find.text('متصل'), findsOneWidget);
    expect(find.text('مقطوعة'), findsOneWidget);
    expect(find.text('FTTH BASIC'), findsOneWidget);
    expect(find.text('التحكم بالخدمة'), findsOneWidget);
    for (final l in ['تذكير', 'مشاركة', 'واتساب', 'اتصال']) {
      expect(find.text(l), findsOneWidget);
    }
  });
}
