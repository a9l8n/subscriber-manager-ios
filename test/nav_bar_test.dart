import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/widgets/glass_nav.dart';
import 'package:wakeel_app/widgets/nav_hub.dart';

void main() {
  for (final w in [360.0, 390.0, 430.0]) {
    testWidgets('الشريط السفلي: 4 تبويبات + زر الإضافة المركزي بعرض $w بلا تداخل',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(w, 800);
      addTearDown(tester.view.reset);
      var picked = -1;
      await tester.pumpWidget(MaterialApp(
        builder: (c, child) =>
            Directionality(textDirection: TextDirection.rtl, child: child!),
        home: Scaffold(
          bottomNavigationBar: GlassNavBar(
            order: const [0, 1, 2, 3],
            selected: 0,
            onSelect: (i) => picked = i,
            onAdd: () {},
          ),
        ),
      ));
      expect(tester.takeException(), isNull);
      for (final l in ['الرئيسية', 'المشتركون', 'المالية', 'الشبكة']) {
        expect(find.text(l), findsOneWidget, reason: l);
      }
      await tester.tap(find.text('الشبكة'));
      expect(picked, 3);
      await tester.tap(find.text('المالية'));
      expect(picked, 2);
      expect(find.text('المزيد'), findsNothing);
      expect(find.byIcon(Icons.add_rounded), findsOneWidget,
          reason: 'زر الإضافة المركزي باقٍ');
      // الإضافة بالمنتصف بين المشتركين والمالية
      final addX = tester.getCenter(find.byIcon(Icons.add_rounded)).dx;
      final subsX = tester.getCenter(find.text('المشتركون')).dx;
      final finX = tester.getCenter(find.text('المالية')).dx;
      expect(addX, inInclusiveRange(subsX < finX ? subsX : finX, subsX < finX ? finX : subsX));
    });
  }

  testWidgets('صفحة المالية/الشبكة التجميعية: كل البطاقات ظاهرة وقابلة للضغط',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 900);
    addTearDown(tester.view.reset);
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      builder: (c, child) =>
          Directionality(textDirection: TextDirection.rtl, child: child!),
      home: Scaffold(
        body: NavHubPage(
          stats: const [
            HubStat('إجمالي الديون', '1,250,000 د.ع', Icons.savings_outlined),
            HubStat('المدينون', '12', Icons.people_alt_outlined),
          ],
          tiles: [
            HubTile(
                icon: Icons.speed_rounded,
                title: 'فحص السرعة',
                subtitle: 'قياس التحميل والرفع والاستجابة',
                primary: true,
                onTap: () => taps++),
            HubTile(
                icon: Icons.wifi_off_rounded,
                title: 'غير المتصلين',
                subtitle: 'مشتركون بلا اتصال الآن',
                badge: 7,
                onTap: () => taps++),
          ],
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
    expect(find.text('7'), findsOneWidget);
    await tester.tap(find.text('فحص السرعة'));
    await tester.tap(find.text('غير المتصلين'));
    expect(taps, 2);
  });
}
