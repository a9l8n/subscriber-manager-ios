import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/models/subscriber.dart';
import 'package:wakeel_app/services/reminder_flow.dart';
import 'package:wakeel_app/widgets/reminder_sheet.dart';

void main() {
  group('ReminderFlow', () {
    test('تطبيع الهاتف العراقي', () {
      expect(ReminderFlow.normalizePhone('07701234567'), '9647701234567');
      expect(ReminderFlow.normalizePhone('+964 770 123 4567'), '9647701234567');
      expect(ReminderFlow.normalizePhone('009647701234567'), '9647701234567');
      expect(ReminderFlow.normalizePhone('7701234567'), '9647701234567');
    });
    test('رقم مفقود أو قصير = null (لا فشل صامت)', () {
      expect(ReminderFlow.normalizePhone(''), isNull);
      expect(ReminderFlow.normalizePhone('abc'), isNull);
      expect(ReminderFlow.normalizePhone('123'), isNull);
    });
    test('نص الحالة', () {
      final now = DateTime(2026, 12, 2, 16, 40);
      expect(ReminderFlow.statusLabel(null, now), 'لم يُذكَّر بعد');
      expect(ReminderFlow.statusLabel(DateTime(2026, 12, 2, 15, 20), now),
          'تم التذكير اليوم 3:20 م');
      expect(ReminderFlow.statusLabel(DateTime(2026, 12, 2, 0, 5), now),
          'تم التذكير اليوم 12:05 ص');
      expect(ReminderFlow.statusLabel(DateTime(2026, 12, 1, 9), now),
          'آخر تذكير: أمس');
      expect(ReminderFlow.statusLabel(DateTime(2026, 11, 28, 9), now),
          'آخر تذكير: قبل 4 يوم');
    });
    test('منع التكرار اليومي', () {
      final now = DateTime(2026, 12, 2, 16);
      expect(ReminderFlow.sentToday(DateTime(2026, 12, 2, 1), now), isTrue);
      expect(ReminderFlow.sentToday(DateTime(2026, 12, 1, 23, 59), now), isFalse);
      expect(ReminderFlow.sentToday(null, now), isFalse);
    });
  });

  testWidgets('مشترك بلا هاتف: رسالة واضحة وليس فشلاً صامتاً', (tester) async {
    final sub = Subscriber(
        id: 'x', name: 'علي', phone: '', start: DateTime(2026, 11, 1),
        end: DateTime(2026, 12, 20), planType: 'Fiber', price: 35000, debt: 0);
    late BuildContext ctx;
    await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (c) {
      ctx = c;
      return const SizedBox();
    })));
    final f = showReminderSheet(ctx, sub: sub);
    await tester.pumpAndSettle();
    expect(find.text('ماكو رقم هاتف'), findsOneWidget);
    await tester.tap(find.text('تمام'));
    await tester.pumpAndSettle();
    expect(await f, isFalse);
  });
}
