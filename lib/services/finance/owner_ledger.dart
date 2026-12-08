import 'finance_values.dart';

/// دفتر المالك والصندوق: حركات خارج المبيعات (رأس مال، مسحوبات، افتتاحي، تحويلات).
/// منفصل عن الأرباح وعن حركات المشتركين؛ الإلغاء void لا يحذف.
enum OwnerKind {
  openingCash,
  openingCard,
  openingWallet,
  openingZainCash,
  capitalIn,
  capitalOut,
  withdrawal,
  rebateShare,
  settlement,
  cashToCard,
  cardToCash,
  cashToZainCash,
  zainCashToCash,
  cardToZainCash,
  zainCashToCard,
  cashToElectronic,
  electronicToCash,

  /// مصروف عمل دفعه المالك من ماله الخاص: يزيد مستحقه ولا يمر بالصندوق.
  paidOnBehalf,
}

OwnerKind? ownerKindOf(Object? s) {
  for (final k in OwnerKind.values) {
    if (k.name == '$s') return k;
  }
  return null;
}

class OwnerSummary {
  final double capitalIn, capitalOut, withdrawals;
  final double openingCash, openingCard, openingWallet;
  final double cashDelta, cardDelta, electronicDelta;
  final double openingZainCash, zainCashDelta;
  final double rebateShare, settlements;
  double get totalDue => capitalOutstanding + rebateShare - withdrawals - settlements;
  final Set<OwnerKind> recordedOpenings;
  const OwnerSummary(this.capitalIn, this.capitalOut, this.withdrawals,
      this.openingCash, this.openingCard, this.openingWallet, this.cashDelta,
      this.cardDelta, {
    this.electronicDelta = 0,
    this.rebateShare = 0,
    this.settlements = 0,
    this.openingZainCash = 0,
    this.zainCashDelta = 0,
    this.recordedOpenings = const {},
  });

  /// رأس المال المتبقي بذمة المكتب للمالك.
  double get capitalOutstanding => capitalIn - capitalOut;

  /// الصندوق المتوقع = افتتاحي + صافي تدفق + أثر دفتر المالك (النقد). لا يفترض أي افتتاحي غير مدخل.
  double expectedCash(double netCashFlow) => openingCash + netCashFlow + cashDelta;
  double expectedCard([double funding = 0]) => openingCard + cardDelta - funding;
  double expectedZainCash(double funding) =>
      openingZainCash + zainCashDelta - funding;
  double expectedWallet({required double funding, required double consumption}) =>
      openingWallet + funding - consumption;
}

class OwnerLedger {
  static const openingKinds = {
    OwnerKind.openingCash,
    OwnerKind.openingCard,
    OwnerKind.openingWallet,
    OwnerKind.openingZainCash,
  };

  /// entries: {id, kind, amount, date, note, voided?, toCard?}
  /// capitalIn/capitalOut/withdrawal يؤثران على النقد؛ التحويلات تنقل بين النقد والماستر وزين كاش.
  static OwnerSummary summarize(Iterable<Map<String, dynamic>> entries,
      {double carriedCapital = 0, double carriedOtherDue = 0}) {
    double cin = carriedCapital, cout = 0, wd = 0, oc = 0, ocd = 0, ow = 0, cash = 0, card = 0;
    var oz = 0.0, zainCash = 0.0, share = carriedOtherDue, settlements = 0.0;
    var electronic = 0.0;
    final openings = <OwnerKind>{};
    for (final e in entries) {
      if (e['voided'] != null && readFinanceFlag(e['voided']) != false) continue;
      final k = ownerKindOf(e['kind']);
      final a = e['amount'] is num ? (e['amount'] as num).toDouble() : double.tryParse('${e['amount']}') ?? double.nan;
      if (k == null || !a.isFinite || a < 0 ||
          (a == 0 && !openingKinds.contains(k))) continue;
      if (openingKinds.contains(k)) openings.add(k);
      switch (k) {
        case OwnerKind.openingCash:
          oc += a;
        case OwnerKind.openingCard:
          ocd += a;
        case OwnerKind.openingWallet:
          ow += a;
        case OwnerKind.openingZainCash:
          oz += a;
        case OwnerKind.capitalIn:
          cin += a;
          cash += a;
        case OwnerKind.capitalOut:
          cout += a;
          cash -= a;
        case OwnerKind.withdrawal:
          wd += a;
          cash -= a;
        case OwnerKind.rebateShare:
          share += a;
        case OwnerKind.paidOnBehalf:
          cin += a;
        case OwnerKind.settlement:
          settlements += a;
          // تسديد سابق سُجّل خروجه من الصندوق قبل ذلك: لا يُخصم مرتين.
          if (e['cashAffected'] != false) cash -= a;
        case OwnerKind.cashToCard:
          cash -= a;
          card += a;
        case OwnerKind.cardToCash:
          card -= a;
          cash += a;
        case OwnerKind.cashToZainCash:
          cash -= a;
          zainCash += a;
        case OwnerKind.zainCashToCash:
          zainCash -= a;
          cash += a;
        case OwnerKind.cardToZainCash:
          card -= a;
          zainCash += a;
        case OwnerKind.cashToElectronic:
          cash -= a;
          electronic += a;
        case OwnerKind.electronicToCash:
          cash += a;
          electronic -= a;
        case OwnerKind.zainCashToCard:
          zainCash -= a;
          card += a;
      }
    }
    return OwnerSummary(cin, cout, wd, oc, ocd, ow, cash, card,
        electronicDelta: electronic, rebateShare: share, settlements: settlements, openingZainCash: oz, zainCashDelta: zainCash, recordedOpenings: openings);
  }

  /// يتحقق من إدخال قبل الحفظ؛ يعيد رسالة خطأ أو null.
  static String? validate(String kind, double amount) {
    final k = ownerKindOf(kind);
    if (k == null) return 'نوع الحركة غير معروف';
    if (readWholeDinars(amount) == null ||
        (amount == 0 && !openingKinds.contains(k))) return 'المبلغ غير صالح';
    return null;
  }
}
