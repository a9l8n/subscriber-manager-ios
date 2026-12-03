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
  const OwnerSummary(this.capitalIn, this.capitalOut, this.withdrawals,
      this.openingCash, this.openingCard, this.openingWallet, this.cashDelta, this.cardDelta);

  /// رأس المال المتبقي بذمة المكتب للمالك.
  double get capitalOutstanding => capitalIn - capitalOut;

  /// الصندوق المتوقع = افتتاحي + صافي تدفق + أثر دفتر المالك (النقد). لا يفترض أي افتتاحي غير مدخل.
  double expectedCash(double netCashFlow) => openingCash + netCashFlow + cashDelta;
  double expectedCard() => openingCard + cardDelta;
}

class OwnerLedger {
  /// entries: {id, kind, amount, date, note, voided?, toCard?}
  /// capitalIn/capitalOut/withdrawal يؤثران على النقد؛ التحويلات تنقل بين النقد والماستر.
  static OwnerSummary summarize(Iterable<Map<String, dynamic>> entries) {
    double cin = 0, cout = 0, wd = 0, oc = 0, ocd = 0, ow = 0, cash = 0, card = 0;
    for (final e in entries) {
      if (e['voided'] == true) continue;
      final k = ownerKindOf(e['kind']);
      final a = e['amount'] is num ? (e['amount'] as num).toDouble() : double.tryParse('${e['amount']}') ?? 0;
      if (k == null || !a.isFinite || a <= 0) continue;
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
    return OwnerSummary(cin, cout, wd, oc, ocd, ow, cash, card);
  }

  /// يتحقق من إدخال قبل الحفظ؛ يعيد رسالة خطأ أو null.
  static String? validate(String kind, double amount) {
    if (ownerKindOf(kind) == null) return 'نوع الحركة غير معروف';
    if (!amount.isFinite || !(amount > 0)) return 'المبلغ يجب أن يكون أكبر من صفر';
    return null;
  }
}
