import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/widgets/tasks_header.dart';

void main() {
  for (final c in [0, 3, 120]) {
    testWidgets('شغلك اليوم: العنوان بالمنتصف تماماً، الأيقونة يمين والعدد يسار (عدد=$c)',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 400);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Directionality(
            textDirection: TextDirection.rtl,
            child: Center(child: SizedBox(width: 300, child: TasksHeader(count: c))),
          ),
        ),
      ));
      expect(tester.takeException(), isNull);
      final box = tester.getRect(find.byType(TasksHeader));
      final title = tester.getCenter(find.text('شغلك اليوم')).dx;
      expect(title, closeTo(box.center.dx, 0.6), reason: 'العنوان بمنتصف الصف');
      final iconX = tester.getCenter(find.byType(Icon)).dx;
      expect(iconX, greaterThan(box.center.dx), reason: 'الأيقونة يمين');
      if (c > 0) {
        final cnt = tester.getCenter(find.text('$c')).dx;
        expect(cnt, lessThan(box.center.dx), reason: 'العدد يسار');
      }
    });
  }
}
