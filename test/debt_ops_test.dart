// اختبارات عمليات الدين ورسالة واتساب: flutter test test/debt_ops_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/debt_ops.dart';
import 'package:wakeel_app/services/message_templates.dart';

/// دفتر مبسّط يحاكي مصدر الدين المحلي.
class _Ledger {
  double debt;
  int applied = 0;
  int persists = 0;
  int failPersists; // عدد مرات فشل الحفظ قبل أن ينجح
  _Ledger({this.debt = 0, this.failPersists = 0});

  Future<void> persist() async {
    persists++;
    if (failPersists > 0) {
      failPersists--;
      throw Exception('disk');
    }
  }
}

void main() {
  group('DebtOpRunner', () {
    test('تسجيل دين 35,000: السابق والمضاف والإجمالي من المصدر بعد الحفظ', () async {
      final l = _Ledger(debt: 10000);
      final r = DebtOpRunner({});
      final res = await r.run(
        opId: 'a',
        amount: 35000,
        currentDebt: () => l.debt,
        apply: () {
          l.debt += 35000;
          l.applied++;
        },
        persist: l.persist,
      );
      expect(res.previous, 10000);
      expect(res.added, 35000);
      expect(res.total, 45000);
      expect(res.applied, isTrue);
    });

    test('إعادة المحاولة بنفس المعرّف لا تكرر الدين', () async {
      final l = _Ledger(debt: 0);
      final r = DebtOpRunner({});
      Future<DebtOpResult> go() => r.run(
            opId: 'x',
            amount: 35000,
            currentDebt: () => l.debt,
            apply: () {
              l.debt += 35000;
              l.applied++;
            },
            persist: l.persist,
          );
      final a = await go();
      final b = await go();
      expect(l.applied, 1);
      expect(l.debt, 35000);
      expect(b.applied, isFalse);
      // الرسالة عند الإعادة تُظهر نفس الأرقام الأصلية والإجمالي الحالي
      expect(b.previous, a.previous);
      expect(b.added, a.added);
      expect(b.total, 35000);
    });

    test('فشل الحفظ: يُرمى DebtSaveException ثم تنجح الإعادة بلا تكرار', () async {
      final l = _Ledger(debt: 0, failPersists: 1);
      final r = DebtOpRunner({});
      Future<DebtOpResult> go() => r.run(
            opId: 'y',
            amount: 35000,
            currentDebt: () => l.debt,
            apply: () {
              l.debt += 35000;
              l.applied++;
            },
            persist: l.persist,
          );
      await expectLater(go(), throwsA(isA<DebtSaveException>()));
      final res = await go();
      expect(l.applied, 1, reason: 'الدين طُبّق مرة واحدة فقط');
      expect(l.debt, 35000);
      expect(res.total, 35000);
      expect(l.persists, 2, reason: 'أُعيد الحفظ عند الإعادة');
    });

    test('عمليتان مختلفتان تُسجَّلان كلتاهما', () async {
      final l = _Ledger();
      final r = DebtOpRunner({});
      for (final id in ['1', '2']) {
        await r.run(
            opId: id,
            amount: 100,
            currentDebt: () => l.debt,
            apply: () => l.debt += 100,
            persist: l.persist);
      }
      expect(l.debt, 200);
    });

    test('سجل العمليات محدود الحجم', () async {
      final l = _Ledger();
      final r = DebtOpRunner({}, keep: 3);
      for (var i = 0; i < 6; i++) {
        await r.run(
            opId: 'k$i',
            amount: 1,
            currentDebt: () => l.debt,
            apply: () => l.debt += 1,
            persist: l.persist);
      }
      expect(r.done.length, 3);
      expect(r.has('k5'), isTrue);
      expect(r.has('k0'), isFalse);
    });
  });

  group('ActivationDebtFlow: التفعيل لا يتكرر', () {
    test('نجاح التفعيل ثم فشل الدين ثم إعادة: تفعيل واحد ودين واحد', () async {
      final l = _Ledger(failPersists: 1);
      final runner = DebtOpRunner({});
      final flow = ActivationDebtFlow();
      var activations = 0, charges = 0;
      Future<DebtOpResult> go() => flow.run(
            opId: 'ren1',
            activate: () async => activations++,
            recordDebt: () => runner.run(
              opId: 'ren1|charge',
              amount: 35000,
              currentDebt: () => l.debt,
              apply: () {
                l.debt += 35000;
                charges++;
              },
              persist: l.persist,
            ),
          );
      await expectLater(go(), throwsA(isA<DebtSaveException>()));
      final res = await go();
      expect(activations, 1, reason: 'لا إعادة تفعيل ولا خصم ثانٍ');
      expect(charges, 1);
      expect(res.total, 35000);
    });

    test('فشل التفعيل نفسه: لا دين مسجل', () async {
      final l = _Ledger();
      final runner = DebtOpRunner({});
      final flow = ActivationDebtFlow();
      await expectLater(
          flow.run(
            opId: 'ren2',
            activate: () async => throw Exception('portal'),
            recordDebt: () => runner.run(
                opId: 'ren2|charge',
                amount: 35000,
                currentDebt: () => l.debt,
                apply: () => l.debt += 35000,
                persist: l.persist),
          ),
          throwsException);
      expect(l.debt, 0);
      expect(flow.activated, isEmpty);
    });
  });

  group('رسالة واتساب', () {
    String render({bool unpaid = true, DebtOpResult? res, double debt = 0}) =>
        MessageTemplates.render(
          MessageTemplates.subscriptionRenewal,
          name: 'مشترك',
          startDate: '2026/12/01',
          endDate: '2027/01/01',
          remaining: '30 يوم',
          days: 30,
          debt: res?.total ?? debt,
          totalDebt: res?.total,
          previousDebt: res?.previous,
          addedDebt: res?.added,
          amount: 35000,
          subscriptionAmount: 35000,
          unpaid: unpaid,
          paidAmount: unpaid ? 0 : 35000,
        );

    test('تفعيل بدين 35,000: المبلغ الواصل صفر والإجمالي وليس صفراً', () {
      final t = render(res: const DebtOpResult(0, 35000, 35000, true));
      expect(t, contains('مبلغ الاشتراك: 35,000 د.ع'));
      expect(t, contains('المبلغ الواصل: 0 د.ع'));
      expect(t, contains('المبلغ المتبقي بذمتكم: 35,000 د.ع'));
      expect(t, isNot(contains('بذمتكم: 0 ')));
    });

    test('مع دين سابق 10,000 يصبح الإجمالي 45,000', () {
      final t = render(res: const DebtOpResult(10000, 35000, 45000, true));
      expect(t, contains('المبلغ الواصل: 0 د.ع'));
      expect(t, contains('المبلغ المتبقي بذمتكم: 45,000 د.ع'));
    });

    test('{totalDebt} دين المشترك وليس مجموع ديون كل المشتركين', () {
      final t = MessageTemplates.render(MessageTemplates.debtAdded,
          name: 'م', startDate: 'a', endDate: 'b', remaining: 'c', debt: 5000, amount: 5000);
      expect(t, contains('المبلغ المضاف: 5,000 د.ع'));
      expect(t, contains('إجمالي المبلغ المستحق: 5,000 د.ع'));
    });

    test('القالب القديم المخصّص يحتفظ بمعناه (الدين السابق والإجمالي)', () {
      AppState.i.localState = {
        'customers': [],
        'transactions': [],
        'closedPeriods': [],
        'settings': <String, dynamic>{
          'messageTemplates': {
            MessageTemplates.subscriptionRenewal:
                MessageTemplates.legacyDefaults[MessageTemplates.subscriptionRenewal],
          },
        },
      };
      final t = render(res: const DebtOpResult(10000, 35000, 45000, true));
      expect(t, contains('الدين السابق: 10,000'));
      expect(t, contains('إجمالي الدين: 45,000'));
      AppState.i.localState = {
        'customers': [],
        'transactions': [],
        'closedPeriods': [],
        'settings': <String, dynamic>{},
      };
    });
  });
}
