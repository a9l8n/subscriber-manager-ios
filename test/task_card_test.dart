import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/widgets/task_card.dart';

void main() {
  for (final w in [320.0, 390.0, 430.0]) {
    for (final count in [0, 7, 1234]) {
      testWidgets('أيقونة يمين ونص بالمنتصف وعدد كبير يسار (عرض $w، عدد $count)',
          (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = Size(w, 700);
        addTearDown(t.view.reset);
        var taps = 0;
        await t.pumpWidget(MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(14),
              child: TaskCard(
                icon: Icons.autorenew_rounded,
                tint: Colors.red,
                count: count,
                title: 'اشتراكات منتهية',
                sub: 'تحتاج تجديد',
                onTap: () => taps++,
              ),
            ),
          ),
        ));
        expect(t.takeException(), isNull);
        final card = t.getRect(find.byType(TaskCard));
        final icon = t.getCenter(find.byIcon(Icons.autorenew_rounded));
        final title = t.getCenter(find.text('اشتراكات منتهية'));
        final num = t.getCenter(find.text('$count'));
        expect(icon.dx, greaterThan(card.center.dx), reason: 'الأيقونة يمين');
        expect(num.dx, lessThan(card.center.dx), reason: 'العدد يسار');
        expect((title.dx - card.center.dx).abs(), lessThan(2),
            reason: 'النص بمنتصف البطاقة فعلياً');
        await t.tap(find.byType(TaskCard));
        expect(taps, 1);
      });
    }
  }

  testWidgets('بلا عدد: سهم، وعنوان طويل بدون overflow', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 700);
    addTearDown(t.view.reset);
    await t.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: TaskCard(
          icon: Icons.savings_rounded,
          tint: Colors.green,
          title:
              'عنوان طويل جداً جداً يتجاوز السطر الواحد بكل تأكيد حتى يتقطع بنقاط',
          sub: 'وصف طويل أيضاً لاختبار ثبات التخطيط بالعرض الضيق للشاشة الصغيرة',
        ),
      ),
    ));
    expect(t.takeException(), isNull);
    expect(find.byIcon(Icons.chevron_left_rounded), findsOneWidget);
  });
}
