import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/widgets/fx.dart';

/// انحدار: «علامة الصح» بعد الواصل/الدين/التجديد/الاستئناف كانت تشيل الشاشات اللي تحتها
/// (شاشة سوداء بعد الرجوع من واتساب). لازم تشيل نافذتها هي فقط.
void main() {
  Widget app(GlobalKey<NavigatorState> nav, ValueNotifier<bool> dark) => ValueListenableBuilder<bool>(
        valueListenable: dark,
        builder: (_, d, __) => MaterialApp(
          navigatorKey: nav,
          theme: d ? ThemeData.dark() : ThemeData.light(),
          home: const Scaffold(body: Text('الجذر')),
        ),
      );

  testWidgets('تُعاد بناء النافذة عدة مرات ← تنشال هي فقط والشاشات تحتها تبقى', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    final dark = ValueNotifier(false);
    await tester.pumpWidget(app(nav, dark));
    nav.currentState!.push(MaterialPageRoute(builder: (_) => const Scaffold(body: Text('تفاصيل المشترك'))));
    await tester.pumpAndSettle();
    final ctx = tester.element(find.text('تفاصيل المشترك'));
    showSuccessCheck(ctx, 'تم استئناف المشترك');
    await tester.pump(const Duration(milliseconds: 50));
    // إعادة بناء متكررة (تغيّر الثيم/المقاسات مثل ما يصير عند الخروج لواتساب والرجوع)
    for (var i = 0; i < 4; i++) {
      dark.value = !dark.value;
      await tester.pump(const Duration(milliseconds: 40));
    }
    await tester.pump(const Duration(milliseconds: 1700));
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('تم استئناف المشترك'), findsNothing);
    expect(find.text('تفاصيل المشترك'), findsOneWidget);
    expect(nav.currentState!.canPop(), isTrue, reason: 'شاشة التفاصيل ما زالت فوق الجذر');
  });

  testWidgets('انفتح شي فوقها (مثل نافذة ثانية) ← تنشال هي بس وتبقى النافذة الثانية', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    final dark = ValueNotifier(false);
    await tester.pumpWidget(app(nav, dark));
    nav.currentState!.push(MaterialPageRoute(builder: (_) => const Scaffold(body: Text('تفاصيل المشترك'))));
    await tester.pumpAndSettle();
    final ctx = tester.element(find.text('تفاصيل المشترك'));
    showSuccessCheck(ctx, 'تم إيقاف المشترك مؤقتاً');
    await tester.pump(const Duration(milliseconds: 300));
    showDialog<void>(context: ctx, builder: (_) => const AlertDialog(content: Text('نافذة ثانية')));
    await tester.pump(const Duration(milliseconds: 1500));
    await tester.pumpAndSettle();
    expect(find.text('تم إيقاف المشترك مؤقتاً'), findsNothing);
    expect(find.text('نافذة ثانية'), findsOneWidget);
    expect(find.text('تفاصيل المشترك', skipOffstage: false), findsOneWidget);
  });

  testWidgets('المستخدم سكّرها بنفسه قبل الوقت ← ما ينشال أي شي ثاني', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    final dark = ValueNotifier(false);
    await tester.pumpWidget(app(nav, dark));
    nav.currentState!.push(MaterialPageRoute(builder: (_) => const Scaffold(body: Text('تفاصيل المشترك'))));
    await tester.pumpAndSettle();
    final ctx = tester.element(find.text('تفاصيل المشترك'));
    showSuccessCheck(ctx, 'تمت العملية');
    await tester.pump(const Duration(milliseconds: 400));
    nav.currentState!.pop(); // لمسة خارج النافذة
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('تفاصيل المشترك'), findsOneWidget);
    expect(nav.currentState!.canPop(), isTrue);
  });
}
