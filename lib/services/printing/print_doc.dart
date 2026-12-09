/// نموذج مستند مطبوع موحّد. كل الوصولات والفواتير والتقارير تُبنى منه ثم
/// تُرسم بمحرك واحد؛ الطباعة وإعادة الطباعة قراءة فقط ولا تُنشئ أي حركة.
enum DocKind {
  subscriptionReceipt,
  debtPayment,
  saleInvoice,
  purchaseInvoice,
  stockReceipt,
  countReport,
  warrantyReceipt,
  statement,
  returnDoc,
}

enum PaperSize { a4, a5, mm80, mm58 }

class PrintLine {
  const PrintLine({
    required this.name,
    this.qty = 1,
    this.unitPrice = 0,
    this.discount = 0,
    required this.total,
    this.serials = const [],
    this.macs = const [],
    this.note = '',
  });
  final String name;
  final double qty, unitPrice, discount, total;
  final List<String> serials;
  final List<String> macs;
  final String note;
}

class PrintDoc {
  const PrintDoc({
    required this.kind,
    required this.number,
    required this.date,
    this.partyLabel = '',
    this.partyName = '',
    this.meta = const [],
    this.lines = const [],
    this.totals = const [],
    this.columns,
    this.rows = const [],
    this.notes = '',
    this.currency = 'د.ع',
  });

  final DocKind kind;
  final String number;
  final DateTime date;
  final String partyLabel, partyName;

  /// أسطر معلومات (تسمية، قيمة) أعلى المستند.
  final List<(String, String)> meta;
  final List<PrintLine> lines;

  /// ملخص مالي (تسمية، قيمة) — آخر عنصر يُبرز.
  final List<(String, String)> totals;

  /// جدول عام (كشوف الحساب وتقارير الجرد): عناوين + صفوف.
  final List<String>? columns;
  final List<List<String>> rows;
  final String notes;
  final String currency;

  bool get hasSerials => lines.any((l) => l.serials.isNotEmpty);
}
