import '../../core/i18n.dart';
import 'print_doc.dart';

/// بُناة المستندات من البيانات الفعلية (قراءة فقط). المبالغ المخزنة micro (÷1e6).
abstract final class PrintDocs {
  static double micro(Object? v) => ((v as num?) ?? 0) / 1000000.0;
  static double _n(Object? v) => ((v as num?) ?? 0).toDouble();
  static String fmt(num v) {
    final neg = v < 0;
    final s = v.abs().round().toString();
    final b = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
      b.write(s[i]);
    }
    return neg ? '-$b' : '$b';
  }

  static DateTime _date(Object? v) => DateTime.tryParse('$v')?.toLocal() ?? DateTime.now();

  /// فاتورة بيع/شراء من استجابة `/inventory/invoices/:id`.
  /// [names] يترجم productId → اسم الصنف. [showProfit] للمخولين فقط (لا يُطبع افتراضياً).
  static PrintDoc invoice(Map<String, dynamic> detail,
      {Map<String, String> names = const {}, String partyName = '', bool showProfit = false}) {
    final inv = Map<String, dynamic>.from(detail['invoice'] as Map? ?? detail);
    final sale = '${inv['kind']}' == 'sale';
    final lines = <PrintLine>[];
    for (final raw in (detail['items'] as List? ?? const [])) {
      if (raw is! Map) continue;
      final it = Map<String, dynamic>.from(raw);
      final unit = '${it['unitId'] ?? ''}';
      final serial = unit.startsWith('u_') ? unit.substring(2) : '';
      final qty = _n(it['quantity']);
      lines.add(PrintLine(
        name: names['${it['productId']}'] ?? '${it['name'] ?? it['productId'] ?? ''}',
        qty: qty,
        unitPrice: micro(it['unitPriceMicro']),
        discount: micro(it['lineDiscountMicro']),
        total: micro(it['netTotalMicro'] ?? it['totalMicro']),
        serials: serial.isEmpty ? const [] : [serial],
        macs: [if ('${it['mac'] ?? ''}'.isNotEmpty) '${it['mac']}'],
      ));
    }
    final due = micro(inv['dueMicro']);
    final paid = micro(inv['paidMicro']);
    final discount = micro(inv['discountMicro']);
    final transport = micro(inv['transportMicro']);
    return PrintDoc(
      kind: sale ? DocKind.saleInvoice : DocKind.purchaseInvoice,
      number: '${inv['number'] ?? inv['id']}',
      date: _date(inv['createdAt']),
      partyLabel: sale ? Tr.t('العميل') : Tr.t('المورّد'),
      partyName: partyName,
      meta: [
        (Tr.t('طريقة الدفع'), '${inv['paymentType']}' == 'credit' ? Tr.t('آجل') : Tr.t('نقد')),
      ],
      lines: lines,
      totals: [
        (Tr.t('المجموع الفرعي'), fmt(micro(inv['subtotalMicro']))),
        if (discount > 0) (Tr.t('الخصم'), fmt(discount)),
        if (transport > 0) (Tr.t('النقل'), fmt(transport)),
        (Tr.t('الإجمالي'), fmt(micro(inv['totalMicro']))),
        (Tr.t('المدفوع'), fmt(paid)),
        (Tr.t('المتبقي'), fmt(due)),
        if (showProfit && sale) (Tr.t('الربح'), fmt(micro(inv['profitMicro']))),
      ],
      notes: '${inv['note'] ?? ''}',
    );
  }

  /// وصل اشتراك/تجديد.
  static PrintDoc subscriptionReceipt({
    required String number,
    required DateTime date,
    required String subscriber,
    required String plan,
    required double amount,
    double paid = 0,
    double debt = 0,
    String phone = '',
    String expiry = '',
    bool renewal = true,
  }) =>
      PrintDoc(
        kind: DocKind.subscriptionReceipt,
        number: number,
        date: date,
        partyLabel: Tr.t('المشترك'),
        partyName: subscriber,
        meta: [
          if (phone.isNotEmpty) (Tr.t('الهاتف'), phone),
          (Tr.t('الباقة'), plan),
          (Tr.t('نوع العملية'), renewal ? Tr.t('تجديد') : Tr.t('اشتراك')),
          if (expiry.isNotEmpty) (Tr.t('ينتهي في'), expiry),
        ],
        totals: [
          if (amount > 0) (Tr.t('السعر'), fmt(amount)),
          if (paid > 0) (Tr.t('المدفوع'), fmt(paid)),
          (Tr.t('المتبقي'), fmt(debt)),
        ],
      );

  /// وصل تسديد دين.
  static PrintDoc debtPayment({
    required String number,
    required DateTime date,
    required String subscriber,
    required double paid,
    required double remaining,
    String phone = '',
  }) =>
      PrintDoc(
        kind: DocKind.debtPayment,
        number: number,
        date: date,
        partyLabel: Tr.t('المشترك'),
        partyName: subscriber,
        meta: [if (phone.isNotEmpty) (Tr.t('الهاتف'), phone)],
        totals: [
          (Tr.t('المبلغ المسدّد'), fmt(paid)),
          (Tr.t('المتبقي'), fmt(remaining)),
        ],
      );

  /// وصل استلام مخزون (يدوي/رصيد افتتاحي).
  static PrintDoc stockReceipt({
    required String number,
    required DateTime date,
    required String product,
    required double quantity,
    required double unitCost,
    List<String> serials = const [],
    List<String> macs = const [],
    String by = '',
    String note = '',
  }) =>
      PrintDoc(
        kind: DocKind.stockReceipt,
        number: number,
        date: date,
        meta: [if (by.isNotEmpty) (Tr.t('المسؤول'), by)],
        lines: [
          PrintLine(name: product, qty: quantity, unitPrice: unitCost, total: quantity * unitCost, serials: serials, macs: macs),
        ],
        totals: [(Tr.t('إجمالي الكلفة'), fmt(quantity * unitCost))],
        notes: note,
      );

  /// تقرير جرد: صفوف (الصنف، المسجّل، الفعلي، الفرق، السبب).
  static PrintDoc countReport({
    required String number,
    required DateTime date,
    required List<({String name, double recorded, double counted, String reason})> rows,
    String by = '',
  }) {
    final diffTotal = rows.fold<double>(0, (a, r) => a + (r.counted - r.recorded));
    return PrintDoc(
      kind: DocKind.countReport,
      number: number,
      date: date,
      meta: [if (by.isNotEmpty) (Tr.t('المسؤول'), by)],
      columns: [Tr.t('الصنف'), Tr.t('المسجّل'), Tr.t('الفعلي'), Tr.t('الفرق'), Tr.t('السبب')],
      rows: [
        for (final r in rows)
          [r.name, fmt(r.recorded), fmt(r.counted), (r.counted - r.recorded > 0 ? '+' : '') + fmt(r.counted - r.recorded), r.reason],
      ],
      totals: [(Tr.t('صافي الفروقات'), (diffTotal > 0 ? '+' : '') + fmt(diffTotal))],
    );
  }

  /// وصل ضمان/مطالبة.
  static PrintDoc warrantyReceipt({
    required String number,
    required DateTime date,
    required String serial,
    required String product,
    required String status,
    String mac = '',
    String warrantyEnd = '',
    String note = '',
    String party = '',
  }) =>
      PrintDoc(
        kind: DocKind.warrantyReceipt,
        number: number,
        date: date,
        partyLabel: Tr.t('العميل'),
        partyName: party,
        meta: [
          (Tr.t('الصنف'), product),
          (Tr.t('السيريال'), serial),
          if (mac.isNotEmpty) ('MAC', mac),
          if (warrantyEnd.isNotEmpty) (Tr.t('ينتهي الضمان'), warrantyEnd),
          (Tr.t('الحالة'), status),
        ],
        notes: note,
      );

  /// كشف حساب عام: عناوين وصفوف جاهزة + ملخص.
  static PrintDoc statement({
    required String number,
    required DateTime date,
    required String party,
    required List<String> columns,
    required List<List<String>> rows,
    required List<(String, String)> totals,
  }) =>
      PrintDoc(
        kind: DocKind.statement,
        number: number,
        date: date,
        partyLabel: Tr.t('الحساب'),
        partyName: party,
        columns: columns,
        rows: rows,
        totals: totals,
      );

  /// مستند مرتجع فاتورة.
  static PrintDoc returnDoc({
    required String number,
    required DateTime date,
    required String invoiceNumber,
    required List<PrintLine> lines,
    String note = '',
  }) =>
      PrintDoc(
        kind: DocKind.returnDoc,
        number: number,
        date: date,
        meta: [(Tr.t('فاتورة'), invoiceNumber)],
        lines: lines,
        totals: [(Tr.t('إجمالي المرتجع'), fmt(lines.fold<double>(0, (a, l) => a + l.total)))],
        notes: note,
      );

  static String title(DocKind k) => switch (k) {
        DocKind.subscriptionReceipt => Tr.t('وصل اشتراك'),
        DocKind.debtPayment => Tr.t('وصل تسديد دين'),
        DocKind.saleInvoice => Tr.t('فاتورة بيع'),
        DocKind.purchaseInvoice => Tr.t('فاتورة شراء'),
        DocKind.stockReceipt => Tr.t('وصل استلام'),
        DocKind.countReport => Tr.t('تقرير جرد'),
        DocKind.warrantyReceipt => Tr.t('وصل ضمان'),
        DocKind.statement => Tr.t('كشف حساب'),
        DocKind.returnDoc => Tr.t('مستند مرتجع'),
      };
}
