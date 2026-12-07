// حساب الدين من السجل المالي فقط (مصدر واحد للحقيقة).
// دوال نقية بلا اعتماد على Flutter كي تُختبر مباشرة.
//
// نموذج الحساب:
//  • مشترك محلي (له سجل عميل): الرصيد = الافتتاحي + استحقاقات − مقبوضات − إسقاطات + تسوية الترحيل.
//  • مشترك بوابة بلا عميل محلي: الرصيد = قاعدة الترحيل + حركات سجل البوابة اللاحقة (تسلسلياً، ولا ينزل تحت صفر).
//  • الإجمالي = مجموع الاثنين (لأن كل عملية تُكتب بمخزن واحد فقط) ولا يقل عن صفر.
// «تسوية الترحيل/قاعدة الترحيل» تُثبّت الرصيد الذي كان ظاهراً قبل التحديث كما هو،
// دون تعديل الحركات القديمة ولا حقل openingDebt ولا debt الأصلي.
import 'dart:math' as math;

class LedgerEntry {
  final String id; // معرّف الحركة (رقم زمني متصاعد كنص)
  final String type; // charge | income | waiver (غيرها تُتجاهل)
  final double amount;
  const LedgerEntry(this.id, this.type, this.amount);
}

class DebtLedger {
  static double _n(Object? v) =>
      v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;

  static double num0(Object? v) => _n(v);

  /// مجموع حركات عميل محلي بلا افتتاحي: استحقاقات − مقبوضات − إسقاطات.
  static double rawEntries(Iterable<LedgerEntry> entries) {
    var s = 0.0;
    for (final e in entries) {
      if (e.type == 'charge') {
        s += e.amount;
      } else if (e.type == 'income' || e.type == 'waiver') {
        s -= e.amount;
      }
    }
    return s;
  }

  /// رصيد عميل محلي (قد يكون سالباً = رصيد دائن). [adjust] تسوية الترحيل.
  static double customerBalance({
    required double opening,
    required double adjust,
    required Iterable<LedgerEntry> entries,
  }) =>
      opening + rawEntries(entries) + adjust;

  /// القاعدة الصحيحة للدين المعروض سابقاً (قبل التوحيد) — تُستعمل لحساب تسوية الترحيل فقط.
  static double legacyDisplayed({
    required double opening,
    required double legacyDebt,
    required Iterable<LedgerEntry> entries,
  }) {
    final calc = opening + rawEntries(entries);
    return calc <= 0 ? legacyDebt : calc;
  }

  /// تسوية الترحيل لعميل: الفرق بين المعروض سابقاً والسجل الخام.
  static double migrationAdjust({
    required double opening,
    required double legacyDebt,
    required Iterable<LedgerEntry> entries,
  }) {
    final shown =
        legacyDisplayed(opening: opening, legacyDebt: legacyDebt, entries: entries);
    final raw = opening + rawEntries(entries);
    final d = shown - raw;
    return d.abs() < 0.0001 ? 0 : d;
  }

  /// رصيد مشترك بوابة بلا عميل: يبدأ من [base] (محفوظ عند الترحيل) ثم يطبّق حركات
  /// سجل البوابة التي معرّفها أكبر من [cutoff]، بالترتيب، والرصيد لا ينزل تحت صفر عند القبض.
  static double portalBalance({
    required double base,
    required int cutoff,
    required Iterable<LedgerEntry> entries,
  }) {
    final after = entries
        .where((e) => (int.tryParse(e.id) ?? 0) > cutoff)
        .toList()
      ..sort((a, b) =>
          (int.tryParse(a.id) ?? 0).compareTo(int.tryParse(b.id) ?? 0));
    var bal = base;
    for (final e in after) {
      if (e.type == 'charge') {
        bal += e.amount;
      } else if (e.type == 'income' || e.type == 'waiver') {
        bal = math.max(0, bal - e.amount);
      }
    }
    return bal;
  }

  /// الدين الإجمالي المعروض: مجموع المخزنين ولا يقل عن صفر.
  static double total({required double portal, required double customer}) =>
      math.max(0.0, portal + customer);

  /// الإجمالي مع سياسة الدمج لاشتراك له مخزنان:
  /// null/'sum' = المجموع (الافتراضي). 'customer' = يُتجاهل رصيد البوابة لأنه نفس دين العميل مكرراً.
  static double totalWithPolicy(
          {required double portal, required double customer, String? policy}) =>
      total(portal: policy == 'customer' ? 0 : portal, customer: customer);

  /// هل يوجد رصيد موجب بالمخزنين معاً (احتمال احتساب مزدوج يحتاج مراجعة)؟
  static bool overlaps(
          {required double portal, required double customer, String? policy}) =>
      policy == null && portal > 0.0001 && customer > 0.0001;

  /// أكبر معرّف حركة (للقص عند الترحيل)
  static int maxId(Iterable<LedgerEntry> entries) {
    var m = 0;
    for (final e in entries) {
      final v = int.tryParse(e.id) ?? 0;
      if (v > m) m = v;
    }
    return m;
  }
}
