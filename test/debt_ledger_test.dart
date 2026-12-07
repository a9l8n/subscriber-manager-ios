// اختبارات الدين الموحد (سجل مالي واحد). منطق نقي: لا Flutter ولا قاعدة بيانات.
//   flutter test test/debt_ledger_test.dart
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/debt_ledger.dart';
import 'package:wakeel_app/services/debt_ops.dart';

LedgerEntry c(int id, double a) => LedgerEntry('$id', 'charge', a);
LedgerEntry p(int id, double a) => LedgerEntry('$id', 'income', a);
LedgerEntry w(int id, double a) => LedgerEntry('$id', 'waiver', a);

/// دفتر تجريبي يطابق منطق AppState: عميل محلي (مخزن واحد) + مخزن بوابة.
class Book {
  double opening, legacy, adjust = 0;
  final List<LedgerEntry> tx = [];
  Book({this.opening = 0, this.legacy = 0}) {
    adjust = DebtLedger.migrationAdjust(
        opening: opening, legacyDebt: legacy, entries: tx);
  }
  double get raw =>
      DebtLedger.customerBalance(opening: opening, adjust: adjust, entries: tx);
  double get shown => DebtLedger.total(portal: 0, customer: raw);
  int _t = 1000;
  void charge(double a) => tx.add(c(_t++, a));
  void pay(double a) => tx.add(p(_t++, a));
}

void main() {
  ledgerPolicyTests();
  group('عميل محلي', () {
    test('تفعيل بدين جديد (35000) يظهر 35000 بالضبط', () {
      final b = Book();
      b.charge(35000);
      expect(b.shown, 35000);
    });

    test('تفعيل مع دين سابق: 20000 + 35000 = 55000', () {
      final b = Book(opening: 20000);
      b.charge(35000);
      expect(b.shown, 55000);
    });

    test('تسديد جزئي ثم كامل', () {
      final b = Book(opening: 20000);
      b.charge(35000);
      b.pay(15000);
      expect(b.shown, 40000);
      b.pay(40000);
      expect(b.shown, 0);
    });

    test('السبب الجذري: التسديد الكامل لا يُرجع حقل debt القديم', () {
      // القاعدة القديمة: إذا الناتج ≤ 0 تُرجع حقل debt (قد يكون قديماً) → يظهر دين وهمي بعد التسديد.
      final b = Book(legacy: 35000); // المعروض 35000 ثُبّت كتسوية عند الترحيل
      expect(b.shown, 35000);
      b.pay(35000);
      expect(b.shown, 0, reason: 'بعد التسديد الكامل يجب أن يصير صفراً');
      const old = 35000.0; // ما كانت تعرضه القاعدة القديمة هنا
      expect(old, isNot(b.shown));
    });

    test('ترحيل: عميل بسجل 35000−35000 وحقل debt قديم يحتفظ بالمعروض سابقاً', () {
      final entries = [c(1, 35000), p(2, 35000)];
      final adj = DebtLedger.migrationAdjust(
          opening: 0, legacyDebt: 35000, entries: entries);
      // القاعدة القديمة كانت تعرض 35000 → تُثبَّت ولا تتغير الأرصدة التاريخية بصمت
      expect(adj, 35000);
      expect(
          DebtLedger.customerBalance(opening: 0, adjust: adj, entries: entries),
          35000);
    });

    test('ترحيل: عميل رصيده موجب من السجل لا يتغير (تسوية 0)', () {
      final entries = [c(1, 50000), p(2, 20000)];
      expect(
          DebtLedger.migrationAdjust(
              opening: 10000, legacyDebt: 999, entries: entries),
          0);
    });

    test('ترحيل: عميل قديم بلا حركات يحتفظ بحقل debt', () {
      final adj = DebtLedger.migrationAdjust(
          opening: 0, legacyDebt: 12000, entries: const []);
      expect(adj, 12000);
      expect(
          DebtLedger.total(
              portal: 0,
              customer: DebtLedger.customerBalance(
                  opening: 0, adjust: adj, entries: const [])),
          12000);
    });

    test('الإسقاط يخفض الدين', () {
      final e = [c(1, 30000), w(2, 10000)];
      expect(DebtLedger.customerBalance(opening: 0, adjust: 0, entries: e), 20000);
    });

    test('دفع زائد لا يعطي دين سالب بالعرض', () {
      final b = Book();
      b.charge(10000);
      b.pay(15000);
      expect(b.shown, 0);
    });
  });

  group('مشترك بوابة (مخزن البوابة)', () {
    test('قاعدة الترحيل تحفظ الرصيد القديم وتتجاهل الحركات القديمة', () {
      final hist = [c(100, 5000), c(200, 7000)]; // قديمة، مضمّنة بالقاعدة 12000
      expect(
          DebtLedger.portalBalance(base: 12000, cutoff: 200, entries: hist),
          12000);
    });

    test('بعد الترحيل: حركات جديدة فقط تتراكم', () {
      final hist = [c(100, 5000), c(300, 35000)];
      expect(
          DebtLedger.portalBalance(base: 5000, cutoff: 100, entries: hist),
          40000);
    });

    test('قبض أكبر من الدين لا ينزل تحت صفر ثم يبدأ من صفر', () {
      final hist = [p(1, 9000), c(2, 4000)];
      expect(DebtLedger.portalBalance(base: 5000, cutoff: 0, entries: hist),
          4000);
    });

    test('ترتيب الحركات يُحترم حتى لو وصلت مبعثرة', () {
      final hist = [c(2, 1000), c(1, 500)];
      expect(DebtLedger.portalBalance(base: 0, cutoff: 0, entries: hist), 1500);
    });
  });

  group('توحيد المخزنين', () {
    test('اشتراك بوابة صار مطابقاً لعميل: المجموع لا يتضاعف ولا يخفي حركات جديدة', () {
      // قبل المطابقة: دين البوابة 20000. بعدها: عميل محلي بلا رصيد، ثم تفعيل 35000 يُسجَّل عند العميل.
      final portal = DebtLedger.portalBalance(
          base: 20000, cutoff: 5, entries: const []);
      final cust = DebtLedger.customerBalance(
          opening: 0, adjust: 0, entries: [c(10, 35000)]);
      expect(DebtLedger.total(portal: portal, customer: cust), 55000);
      // تسديد جزئي بعدها
      final cust2 = DebtLedger.customerBalance(
          opening: 0, adjust: 0, entries: [c(10, 35000), p(11, 5000)]);
      expect(DebtLedger.total(portal: portal, customer: cust2), 50000);
    });

    test('الإجمالي لا يقل عن صفر', () {
      expect(DebtLedger.total(portal: 0, customer: -500), 0);
    });
  });

  group('عدم التكرار بعد إغلاق التطبيق', () {
    test('نفس opId بعد «إعادة التشغيل» لا يضيف دين ثانية', () async {
      // الجلسة 1
      final b = Book(opening: 20000);
      var done1 = <String, Map<String, dynamic>>{};
      var runner = DebtOpRunner(done1);
      var saved = '';
      Future<void> persist() async =>
          saved = jsonEncode({'done': done1, 'tx': [for (final e in b.tx) [e.id, e.type, e.amount]]});

      final r1 = await runner.run(
        opId: 'ren|1|X',
        amount: 35000,
        currentDebt: () => b.shown,
        apply: () => b.charge(35000),
        persist: persist,
      );
      expect(r1.previous, 20000);
      expect(r1.total, 55000);

      // «إغلاق التطبيق»: نعيد البناء من النص المحفوظ
      final m = jsonDecode(saved) as Map<String, dynamic>;
      final b2 = Book(opening: 20000);
      for (final t in (m['tx'] as List)) {
        b2.tx.add(LedgerEntry(t[0] as String, t[1] as String, (t[2] as num).toDouble()));
      }
      final done2 = <String, Map<String, dynamic>>{
        for (final e in (m['done'] as Map).entries)
          e.key as String: Map<String, dynamic>.from(e.value as Map)
      };
      final r2 = await DebtOpRunner(done2).run(
        opId: 'ren|1|X',
        amount: 35000,
        currentDebt: () => b2.shown,
        apply: () => b2.charge(35000),
        persist: () async {},
      );
      expect(r2.applied, isFalse);
      expect(b2.shown, 55000, reason: 'لم يُضَف دين مكرر');
      expect(r2.previous, 20000);
      expect(r2.total, 55000);
    });

    test('انقطاع بعد نجاح التفعيل وقبل حفظ الدين: المحاولة اللاحقة تسجّل مرة واحدة', () async {
      final b = Book();
      final done = <String, Map<String, dynamic>>{};
      var fail = true;
      final runner = DebtOpRunner(done);
      Future<void> persist() async {
        if (fail) throw StateError('disk');
      }

      await expectLater(
        runner.run(
            opId: 'ren|2|Y',
            amount: 35000,
            currentDebt: () => b.shown,
            apply: () => b.charge(35000),
            persist: persist),
        throwsA(isA<DebtSaveException>()),
      );
      fail = false;
      final r = await runner.run(
          opId: 'ren|2|Y',
          amount: 35000,
          currentDebt: () => b.shown,
          apply: () => b.charge(35000),
          persist: persist);
      expect(b.shown, 35000);
      expect(r.applied, isFalse);
      expect(r.total, 35000);
    });
  });

  group('تزامن العمليات المالية مع التحديث الصامت', () {
    test('تنفيذان متزامنان لنفس opId (مثلاً التحديث الصامت مع واجهة التفعيل) = تطبيق واحد', () async {
      final b = Book();
      final done = <String, Map<String, dynamic>>{};
      final runner = DebtOpRunner(done);
      final gate = Completer<void>();
      Future<void> slowPersist() => gate.future; // الحفظ لم ينته بعد

      final f1 = runner.run(
          opId: 'ren|9|Z',
          amount: 35000,
          currentDebt: () => b.shown,
          apply: () => b.charge(35000),
          persist: slowPersist);
      final f2 = runner.run(
          opId: 'ren|9|Z',
          amount: 35000,
          currentDebt: () => b.shown,
          apply: () => b.charge(35000),
          persist: slowPersist);
      gate.complete();
      final r1 = await f1;
      final r2 = await f2;
      expect(b.shown, 35000, reason: 'لا دين مكرر');
      expect([r1.applied, r2.applied].where((x) => x).length, 1);
      expect(r1.total, 35000);
      expect(r2.total, 35000);
    });

    test('عمليتان مختلفتان بالتوازي تُجمعان بدقة', () async {
      final b = Book();
      final runner = DebtOpRunner({});
      await Future.wait([
        runner.run(
            opId: 'a',
            amount: 1000,
            currentDebt: () => b.shown,
            apply: () => b.charge(1000),
            persist: () async {}),
        runner.run(
            opId: 'b',
            amount: 2000,
            currentDebt: () => b.shown,
            apply: () => b.charge(2000),
            persist: () async {}),
      ]);
      expect(b.shown, 3000);
    });
  });
}

void ledgerPolicyTests() {
  group('سياسة الدمج ومنع الاحتساب المزدوج', () {
    test('الافتراضي يجمع المخزنين', () {
      expect(DebtLedger.totalWithPolicy(portal: 3000, customer: 2000), 5000);
    });
    test('policy=customer يتجاهل رصيد البوابة', () {
      expect(
          DebtLedger.totalWithPolicy(portal: 3000, customer: 2000, policy: 'customer'),
          2000);
    });
    test('التداخل: موجب بالمخزنين وبلا سياسة فقط', () {
      expect(DebtLedger.overlaps(portal: 1, customer: 1), isTrue);
      expect(DebtLedger.overlaps(portal: 0, customer: 5), isFalse);
      expect(DebtLedger.overlaps(portal: 5, customer: 0), isFalse);
      expect(DebtLedger.overlaps(portal: 5, customer: 5, policy: 'customer'), isFalse);
    });
  });
}
