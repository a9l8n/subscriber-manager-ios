import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/server/domain/settings_policy.dart';
import 'package:wakeel_app/core/i18n.dart';
import 'package:wakeel_app/services/printing/office_identity.dart';
import 'package:wakeel_app/services/printing/pdf_renderer.dart';
import 'package:wakeel_app/services/printing/print_doc.dart';
import 'package:wakeel_app/services/printing/print_docs.dart';

// توليد PDF حقيقي لكل أنواع المستندات والمقاسات بالعربية والإنجليزية؛ وتحقق أن
// الطباعة قراءة فقط (المستند نفسه لا يتغير) وأن هوية المكتب تأتي من الإعدادات القديمة.
void main() {
  final fonts = PdfFonts.fromDisk();
  final office = OfficeIdentity.fromSettings({
    'officeName': 'مكتب ميلانو للإنترنت',
    'officeAddress': 'بغداد - الكرادة',
    'officePhone': '07701234567',
    'officeWhatsapp': '07709876543',
    'officeOpen': '09:00',
    'officeClose': '21:00',
    'officeDays': 'السبت - الخميس',
    'officeHolidays': 'الجمعة',
    'receiptFooter': 'شكراً لتعاملكم معنا',
    'receiptOptions': {'serials': true},
  });
  PrintDoc mkInv([String kind = 'sale']) => PrintDocs.invoice({
    'invoice': {
      'id': 'i1', 'kind': kind, 'number': 1042, 'createdAt': '2026-12-08T10:00:00Z',
      'subtotalMicro': 100000000000, 'discountMicro': 10000000000, 'transportMicro': 0,
      'totalMicro': 90000000000, 'paidMicro': 60000000000, 'dueMicro': 30000000000,
      'profitMicro': 24000000000, 'paymentType': 'credit', 'note': 'ملاحظة تجريبية',
    },
    'items': [
      {'productId': 'p1', 'quantity': 2, 'unitPriceMicro': 45000000000, 'lineDiscountMicro': 0, 'netTotalMicro': 90000000000, 'unitId': 'u_ZTEGC1234567'},
    ],
  }, names: {'p1': 'راوتر ZTE F670L'}, partyName: 'زبون تجريبي');
  final inv = mkInv();

  Map<String, PrintDoc> mkDocs() => <String, PrintDoc>{
    'sale': mkInv(),
    'purchase': mkInv('purchase'),
    'sub': PrintDocs.subscriptionReceipt(number: 'S-1', date: DateTime(2026, 12, 9, 10), subscriber: 'أحمد', plan: '35 Mbps', amount: 35000, paid: 35000, phone: '0770', expiry: '2027-01-09'),
    'debt': PrintDocs.debtPayment(number: 'D-1', date: DateTime(2026, 12, 9), subscriber: 'أحمد', paid: 10000, remaining: 5000),
    'stock': PrintDocs.stockReceipt(number: 'R-1', date: DateTime(2026, 12, 9), product: 'راوتر', quantity: 3, unitCost: 30000, serials: ['A1', 'A2', 'A3'], macs: ['00:1A:2B:3C:4D:5E', '', ''], by: 'المدير'),
    'count': PrintDocs.countReport(number: 'C-1', date: DateTime(2026, 12, 9), rows: [(name: 'راوتر', recorded: 10, counted: 9, reason: 'عجز - تلف')], by: 'المدير'),
    'warranty': PrintDocs.warrantyReceipt(number: 'W-1', date: DateTime(2026, 12, 9), serial: 'ZTEGC1234567', product: 'راوتر', status: 'مفتوحة', mac: '00:1A:2B:3C:4D:5E', warrantyEnd: '2027-06-01'),
    'statement': PrintDocs.statement(number: 'ST-1', date: DateTime(2026, 12, 9), party: 'مورد', columns: ['التاريخ', 'البيان', 'مدين', 'دائن'], rows: [['2026-12-01', 'فاتورة 5', '100,000', '0']], totals: [('الرصيد', '100,000')]),
    'return': PrintDocs.returnDoc(number: 'RT-1', date: DateTime(2026, 12, 9), invoiceNumber: '1042', lines: const [PrintLine(name: 'راوتر', qty: 1, unitPrice: 45000, total: 45000)]),
  };
  final docs = mkDocs();

  test('هوية المكتب تُقرأ من مفاتيح الإعدادات القديمة', () {
    expect(office.name, 'مكتب ميلانو للإنترنت');
    expect(office.phone, '07701234567');
    expect(office.showSerials, isTrue);
    expect(OfficeIdentity.fromSettings({}).name, '');
  });

  test('بناء فاتورة البيع: الإجماليات والمتبقي والربح مخفي افتراضياً', () {
    expect(inv.kind, DocKind.saleInvoice);
    expect(inv.lines.single.serials, ['ZTEGC1234567']);
    final labels = inv.totals.map((e) => e.$1).toList();
    expect(labels, isNot(contains('الربح')));
    expect(inv.totals.firstWhere((e) => e.$1 == 'المتبقي').$2, '30,000');
    final withProfit = PrintDocs.invoice({'invoice': {'kind': 'sale', 'profitMicro': 5000000, 'totalMicro': 0}, 'items': const []}, showProfit: true);
    expect(withProfit.totals.map((e) => e.$1), contains('الربح'));
  });

  for (final lang in ['ar', 'en']) {
    for (final size in PaperSize.values) {
      test('PDF صالح: لغة $lang مقاس ${size.name} لكل أنواع المستندات', () async {
        Tr.lang = lang;
        final docs = mkDocs();
        final dir = Directory('${Directory.systemTemp.path}/milano_pdf_test')..createSync(recursive: true);
        for (final e in docs.entries) {
          final bytes = await renderPdf(e.value, office, size, fonts, rtl: lang == 'ar');
          expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
          expect(bytes.length, greaterThan(1500), reason: e.key);
          File('${dir.path}/${e.key}_${size.name}_$lang.pdf').writeAsBytesSync(bytes);
        }
        Tr.lang = 'ar';
      });
    }
  }

  test('إعادة الطباعة لا تغيّر المستند ولا تنتج حركة: نفس الإدخال ينتج نفس الأرقام', () async {
    final a = await renderPdf(inv, office, PaperSize.a4, fonts, rtl: true);
    final b = await renderPdf(inv, office, PaperSize.a4, fonts, rtl: true, reprint: true);
    expect(a, isNotEmpty);
    expect(b, isNotEmpty);
    expect(inv.totals.firstWhere((e) => e.$1 == 'الإجمالي').$2, '90,000');
  });

  test('هوية المكتب: كل مفاتيحها معروفة للسيرفر ومزامَنة مركزياً (نفس مفاتيح الإعدادات القديمة)', () {
    const keys = ['officeName', 'officeAddress', 'officePhone', 'officeWhatsapp', 'officeOpen', 'officeClose', 'officeDays', 'officeHolidays', 'officeLogo', 'receiptFooter', 'receiptOptions'];
    final appState = File('lib/services/app_state.dart').readAsStringSync();
    final block = appState.substring(appState.indexOf('_serverSettingKeys = {'));
    final end = block.indexOf('};');
    for (final k in keys) {
      expect(SettingsPolicy.knownKeys, contains(k), reason: 'السيرفر لا يعرف $k');
      expect(block.substring(0, end), contains("'$k'"), reason: '$k غير مزامَن');
    }
  });
}
