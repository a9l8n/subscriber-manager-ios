/// أنواع حركات سجل التجارة (بيع/شراء/مرتجع/تحصيل) — عقد واحد بين خدمة
/// الفواتير والمحرك المالي.
///
/// المحرك يعاملها كحركات تجارة منفصلة عن إيرادات الاشتراكات: لا تدخل
/// `accrualRevenue` ولا ربح الاشتراكات، وتؤثر في الصندوق فقط.
abstract final class TradeLedgerTypes {
  static const purchase = 'trade_purchase';
  static const sale = 'trade_sale';
  static const purchaseRefund = 'trade_purchase_refund';
  static const saleRefund = 'trade_sale_refund';
  static const receivableCollection = 'trade_receivable_collection';
  static const payablePayment = 'trade_payable_payment';

  /// نقل أو مصروف مباشر على بضاعة دُفع من صندوق العمل.
  static const charge = 'trade_charge';

  /// كل الأنواع المعروفة (لتمييزها عن الأنواع المجهولة في المحرك).
  static const all = <String>{
    purchase,
    sale,
    purchaseRefund,
    saleRefund,
    receivableCollection,
    payablePayment,
    charge,
  };

  /// الأنواع التي تزيد الصندوق النقدي.
  static const inflows = <String>{
    sale,
    purchaseRefund,
    receivableCollection,
  };

  /// الأنواع التي تنقص الصندوق النقدي.
  static const outflows = <String>{
    purchase,
    saleRefund,
    payablePayment,
    charge,
  };

  static bool isTrade(Object? type) => all.contains('$type');
}
