/// دفتر المالك والصندوق: حركات خارج المبيعات (رأس مال، مسحوبات، افتتاحي، تحويلات).
/// منفصل عن الأرباح وعن حركات المشتركين؛ الإلغاء void لا يحذف.
enum OwnerKind {
  openingCash,
  openingCard,
  openingWallet,
  capitalIn,
  capitalOut,
  withdrawal,
  cashToCard,
  cardToCash,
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
  final double cashDelta, cardDelta;
  final Set<OwnerKind> recordedOpenings;
  const OwnerSummary(this.capitalIn, this.capitalOut, this.withdrawals,
      this.openingCash, this.openingCard, this.openingWallet, this.cashDelta, this.cardDelta, {this.recordedOpenings = const {}});

  /// رأس المال المتبقي بذمة المكتب للمالك.
  double get capitalOutstanding => capitalIn - capitalOut;

  /// الصندوق المتوقع = افتتاحي + صافي تدفق + أثر دفتر المالك (النقد). لا يفترض أي افتتاحي غير مدخل.
  double expectedCash(double netCashFlow) => openingCash + netCashFlow + cashDelta;
  double expectedCard() => openingCard + cardDelta;
}

class OwnerLedger {
  static const openingKinds = {
    OwnerKind.openingCash, OwnerKind.openingCard, OwnerKind.openingWallet,
  };

  /// entries: {id, kind, amount, date, note, voided?, toCard?}
  /// capitalIn/capitalOut/withdrawal يؤثران على النقد؛ التحويلات تنقل بين النقد والماستر.
  static OwnerSummary summarize(Iterable<Map<String, dynamic>> entries) {
    double cin = 0, cout = 0, wd = 0, oc = 0, ocd = 0, ow = 0, cash = 0, card = 0;
    final openings = <OwnerKind>{};
    for (final e in entries) {
      if (e['voided'] == true) continue;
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
        case OwnerKind.capitalIn:
          cin += a;
          cash += a;
        case OwnerKind.capitalOut:
          cout += a;
          cash -= a;
        case OwnerKind.withdrawal:
          wd += a;
          cash -= a;
        case OwnerKind.cashToCard:
          cash -= a;
          card += a;
        case OwnerKind.cardToCash:
          card -= a;
          cash += a;
      }
    }
    return OwnerSummary(cin, cout, wd, oc, ocd, ow, cash, card, recordedOpenings: openings);
  }

  /// يتحقق من إدخال قبل الحفظ؛ يعيد رسالة خطأ أو null.
  static String? validate(String kind, double amount) {
    final k = ownerKindOf(kind);
    if (k == null) return 'نوع الحركة غير معروف';
    if (!amount.isFinite || amount < 0 ||
        (amount == 0 && !openingKinds.contains(k))) return 'المبلغ غير صالح';
    return null;
  }
}
