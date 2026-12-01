// تخطيط التنبيهات المالية وإعادة جدولتها بعد تغيّر الديون والوعود، وقرار نوايا التفعيل. منطق نقي.
//   flutter test test/notification_plan_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/debt_intents.dart';
import 'package:wakeel_app/services/debt_ledger.dart';
import 'package:wakeel_app/services/notification_plan.dart';

Map<String, dynamic> cust(String id, String name) => {'id': id, 'name': name};
Map<String, dynamic> tx(String id, String cid, String type, double a, DateTime at) => {
      'id': id,
      'customerId': cid,
      'type': type,
      'amount': a,
      'createdAt': at.toUtc().toIso8601String(),
    };

double Function(Map<String, dynamic>) debtFrom(List<Map<String, dynamic>> txs) =>
    (c) => DebtLedger.total(
        portal: 0,
        customer: DebtLedger.customerBalance(
          opening: 0,
          adjust: 0,
          entries: [
            for (final t in txs)
              if (t['customerId'] == c['id'])
                LedgerEntry('${t['id']}', '${t['type']}', (t['amount'] as num).toDouble())
          ],
        ));

void main() {
  final day0 = DateTime(2026, 12, 1, 15);

  group('تنبيه مرور مدة الدين', () {
    test('المدة المسموحة 7/10/15 وإلا 10', () {
      expect(NotificationPlan.overdueDays(7), 7);
      expect(NotificationPlan.overdueDays(15), 15);
      expect(NotificationPlan.overdueDays(9), 10);
      expect(NotificationPlan.overdueDays(null), 10);
      expect(NotificationPlan.overdueDays('7'), 10);
    });

    test('مدين: ينتهي موعد التنبيه بعد المدة من آخر استحقاق', () {
      final txs = [tx('1', 'a', 'charge', 35000, day0)];
      final out = NotificationPlan.debtOverdue(
          customers: [cust('a', 'علي')],
          transactions: txs,
          debtOf: debtFrom(txs),
          days: 10);
      expect(out.length, 1);
      expect(out.single.name, 'علي');
      expect(out.single.day, DateTime(2026, 12, 11));
    });

    test('بعد التسديد الكامل يُستبعد من التنبيه (إعادة الجدولة بعد التغيير)', () {
      final c = cust('a', 'علي');
      var txs = [tx('1', 'a', 'charge', 35000, day0)];
      var out = NotificationPlan.debtOverdue(
          customers: [c], transactions: txs, debtOf: debtFrom(txs), days: 10);
      expect(out.length, 1);
      txs = [...txs, tx('2', 'a', 'income', 35000, day0)];
      out = NotificationPlan.debtOverdue(
          customers: [c], transactions: txs, debtOf: debtFrom(txs), days: 10);
      expect(out, isEmpty);
    });

    test('تسديد جزئي يبقيه، واستحقاق جديد يؤجّل الموعد من آخر استحقاق', () {
      final c = cust('a', 'علي');
      final txs = [
        tx('1', 'a', 'charge', 35000, day0),
        tx('2', 'a', 'income', 10000, day0),
        tx('3', 'a', 'charge', 20000, day0.add(const Duration(days: 5))),
      ];
      final out = NotificationPlan.debtOverdue(
          customers: [c], transactions: txs, debtOf: debtFrom(txs), days: 10);
      expect(out.single.day, DateTime(2026, 12, 16));
    });

    test('ترتيب بالأقرب أولاً، وبلا استحقاق لا تنبيه', () {
      final txs = [
        tx('1', 'b', 'charge', 1000, day0.add(const Duration(days: 3))),
        tx('2', 'a', 'charge', 1000, day0),
      ];
      final out = NotificationPlan.debtOverdue(
          customers: [cust('a', 'أ'), cust('b', 'ب'), cust('c', 'ج')],
          transactions: txs,
          debtOf: debtFrom(txs),
          days: 7);
      expect(out.map((e) => e.name), ['أ', 'ب']);
    });

    test('إسقاط الدين (waiver) يزيل التنبيه', () {
      final txs = [
        tx('1', 'a', 'charge', 5000, day0),
        tx('2', 'a', 'waiver', 5000, day0),
      ];
      expect(
          NotificationPlan.debtOverdue(
              customers: [cust('a', 'علي')],
              transactions: txs,
              debtOf: debtFrom(txs),
              days: 10),
          isEmpty);
    });
  });

  group('وعود التسديد', () {
    test('تُستخرج مرتبة ويُتجاهل التالف', () {
      final out = NotificationPlan.promises({
        '1': {'d': '2026-12-20', 'n': 'ب'},
        '2': {'d': '2026-12-10', 'n': 'أ'},
        '3': {'d': 'bad', 'n': 'ج'},
        '4': 'x',
      });
      expect(out.map((e) => e.name), ['أ', 'ب']);
    });
    test('بعد حذف الوعد (تسديد) لا يبقى تنبيه', () {
      final m = <String, dynamic>{
        '1': {'d': '2026-12-10', 'n': 'أ'}
      };
      expect(NotificationPlan.promises(m).length, 1);
      m.remove('1');
      expect(NotificationPlan.promises(m), isEmpty);
    });
  });

  group('نوايا التفعيل (إغلاق التطبيق أثناء العملية)', () {
    final now = DateTime.utc(2026, 12, 2, 12);
    final created = DateTime.utc(2026, 12, 2, 10);
    final before = DateTime.utc(2026, 12, 5);

    test('انتهاء الاشتراك تقدّم = تنفيذ الدين', () {
      expect(
          decideIntent(
              now: now,
              createdAt: created,
              endBefore: before,
              portalExpires: DateTime.utc(2027, 1, 5)),
          IntentDecision.apply);
    });
    test('لم يتقدّم بعد = انتظار (قد يتأخر التفعيل 5–10 دقائق)', () {
      expect(
          decideIntent(
              now: now, createdAt: created, endBefore: before, portalExpires: before),
          IntentDecision.wait);
    });
    test('الاشتراك غير ظاهر أو بيانات ناقصة = انتظار', () {
      expect(
          decideIntent(
              now: now, createdAt: created, endBefore: before, portalExpires: null),
          IntentDecision.wait);
      expect(
          decideIntent(
              now: now,
              createdAt: created,
              endBefore: null,
              portalExpires: DateTime.utc(2027)),
          IntentDecision.wait);
    });
    test('أقدم من 48 ساعة = إسقاط حتى لو تقدّم الانتهاء (لا نسب دين لتفعيل آخر)', () {
      expect(
          decideIntent(
              now: now,
              createdAt: now.subtract(const Duration(hours: 49)),
              endBefore: before,
              portalExpires: DateTime.utc(2027)),
          IntentDecision.drop);
    });
    test('نية بلا تاريخ تالفة = إسقاط', () {
      expect(
          decideIntent(
              now: now,
              createdAt: null,
              endBefore: before,
              portalExpires: DateTime.utc(2027)),
          IntentDecision.drop);
    });
  });
}
