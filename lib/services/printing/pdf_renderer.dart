import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../core/i18n.dart';
import 'office_identity.dart';
import 'print_doc.dart';
import 'print_docs.dart';

/// خطوط Cairo المضمّنة (OFL) لمستندات PDF — بلا اعتماد على الإنترنت أو خط النظام.
class PdfFonts {
  PdfFonts(this.regular, this.bold);
  final pw.Font regular, bold;

  static PdfFonts? _cache;

  /// داخل التطبيق: من حزمة الأصول.
  static Future<PdfFonts> load() async => _cache ??= PdfFonts(
        pw.Font.ttf(await rootBundle.load('assets/fonts/cairo/Cairo-Regular.ttf')),
        pw.Font.ttf(await rootBundle.load('assets/fonts/cairo/Cairo-Bold.ttf')),
      );

  /// للاختبارات: من مجلد المشروع مباشرة.
  static PdfFonts fromDisk([String dir = 'assets/fonts/cairo']) => PdfFonts(
        pw.Font.ttf(ByteData.sublistView(File('$dir/Cairo-Regular.ttf').readAsBytesSync())),
        pw.Font.ttf(ByteData.sublistView(File('$dir/Cairo-Bold.ttf').readAsBytesSync())),
      );
}

PdfPageFormat pageFormatFor(PaperSize s) => switch (s) {
      PaperSize.a4 => PdfPageFormat.a4,
      PaperSize.a5 => PdfPageFormat.a5,
      PaperSize.mm80 => PdfPageFormat.roll80,
      PaperSize.mm58 => const PdfPageFormat(58 * PdfPageFormat.mm, double.infinity, marginAll: 2 * PdfPageFormat.mm),
    };

/// يرسم المستند PDF بنص حقيقي (قابل للتحديد/البحث) وبخط Cairo.
/// اقتصادي بالحبر: خلفية بيضاء، خطوط رفيعة، بلا تعبئة ألوان.
Future<Uint8List> renderPdf(
  PrintDoc d,
  OfficeIdentity o,
  PaperSize size,
  PdfFonts fonts, {
  bool? rtl,
  bool reprint = false,
}) async {
  final isRtl = rtl ?? (Tr.lang == 'ar');
  final dir = isRtl ? pw.TextDirection.rtl : pw.TextDirection.ltr;
  final roll = size == PaperSize.mm80 || size == PaperSize.mm58;
  final narrow58 = size == PaperSize.mm58;
  final base = narrow58 ? 8.0 : roll ? 9.0 : size == PaperSize.a5 ? 10.0 : 11.0;
  final doc = pw.Document(
    theme: pw.ThemeData.withFont(base: fonts.regular, bold: fonts.bold),
    title: PrintDocs.title(d.kind),
    author: o.name,
  );

  pw.TextStyle st([double k = 1, bool bold = false]) =>
      pw.TextStyle(fontSize: base * k, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal, color: PdfColors.black);
  // اتجاه النص بحسب محتواه (عربي ← RTL، وغيره ← LTR) كي لا تنعكس الأرقام (−1) ولا تتشوّه
  // أسماء عربية داخل وصل إنجليزي؛ أما المحاذاة فبحسب اتجاه المستند.
  final arabic = RegExp(r'[؀-ۿ]');
  pw.Widget txt(String s, {double k = 1, bool bold = false, pw.TextAlign? align}) => pw.Text(s,
      style: st(k, bold),
      textDirection: arabic.hasMatch(s) ? pw.TextDirection.rtl : pw.TextDirection.ltr,
      textAlign: align ?? (isRtl ? pw.TextAlign.right : pw.TextAlign.left));
  final hair = pw.Container(height: .6, color: PdfColors.grey700, margin: const pw.EdgeInsets.symmetric(vertical: 4));
  final dateText = '${d.date.year}-${d.date.month.toString().padLeft(2, '0')}-${d.date.day.toString().padLeft(2, '0')}  '
      '${d.date.hour.toString().padLeft(2, '0')}:${d.date.minute.toString().padLeft(2, '0')}';

  pw.Widget kv(String k, String v, {bool bold = false}) => pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 1.2),
        child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
          txt(k, bold: bold),
          pw.SizedBox(width: 8),
          pw.Flexible(child: txt(v, bold: bold, align: isRtl ? pw.TextAlign.left : pw.TextAlign.right)),
        ]),
      );

  // ───── الترويسة: هوية المكتب ─────
  final head = <pw.Widget>[];
  if (o.showLogo && o.logo != null) {
    head.add(pw.Center(child: pw.Image(pw.MemoryImage(o.logo!), height: roll ? 38 : 54)));
    head.add(pw.SizedBox(height: 3));
  }
  if (o.name.isNotEmpty) head.add(pw.Center(child: txt(o.name, k: 1.5, bold: true, align: pw.TextAlign.center)));
  final contact = <String>[
    if (o.showAddress && o.address.isNotEmpty) o.address,
    if (o.showPhone && o.phone.isNotEmpty) '${Tr.t('هاتف')}: ${o.phone}',
    if (o.showWhatsapp && o.whatsapp.isNotEmpty) '${Tr.t('واتساب')}: ${o.whatsapp}',
    if (o.showHours && (o.open.isNotEmpty || o.close.isNotEmpty)) '${Tr.t('الدوام')}: ${o.open} - ${o.close}',
    if (o.showDays && o.days.isNotEmpty) '${Tr.t('أيام العمل')}: ${o.days}',
    if (o.showDays && o.holidays.isNotEmpty) '${Tr.t('العطل')}: ${o.holidays}',
  ];
  for (final c in contact) {
    head.add(pw.Center(child: txt(c, k: .9, align: pw.TextAlign.center)));
  }
  head.add(hair);

  // ───── عنوان المستند ─────
  final title = <pw.Widget>[
    pw.Center(child: txt(PrintDocs.title(d.kind), k: 1.25, bold: true, align: pw.TextAlign.center)),
    if (reprint) pw.Center(child: txt(Tr.t('نسخة معاد طباعتها'), k: .85, align: pw.TextAlign.center)),
    pw.SizedBox(height: 3),
    kv(Tr.t('الرقم'), d.number),
    kv(Tr.t('التاريخ'), dateText),
    if (d.partyName.isNotEmpty) kv(d.partyLabel.isEmpty ? Tr.t('الاسم') : d.partyLabel, d.partyName),
    for (final m in d.meta) kv(m.$1, m.$2),
    hair,
  ];

  // ───── الأصناف ─────
  pw.Widget row(List<String> cells, List<int> flex, {bool bold = false}) => pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 1.4),
        child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          for (var i = 0; i < cells.length; i++)
            pw.Expanded(
                flex: flex[i],
                child: txt(cells[i], k: .95, bold: bold, align: i == 0 ? (isRtl ? pw.TextAlign.right : pw.TextAlign.left) : pw.TextAlign.center)),
        ]),
      );

  final body = <pw.Widget>[];
  if (d.lines.isNotEmpty) {
    if (roll) {
      for (final l in d.lines) {
        body.add(txt(l.name, bold: true));
        body.add(kv('${PrintDocs.fmt(l.qty)} × ${PrintDocs.fmt(l.unitPrice)}${l.discount > 0 ? ' − ${PrintDocs.fmt(l.discount)}' : ''}', PrintDocs.fmt(l.total)));
        if (o.showSerials) {
          for (var i = 0; i < l.serials.length; i++) {
            body.add(pw.Directionality(
                textDirection: pw.TextDirection.ltr,
                child: pw.Text('S/N ${l.serials[i]}${i < l.macs.length ? '  ${l.macs[i]}' : ''}', style: st(.85))));
          }
        }
      }
    } else {
      const flex = [1, 5, 2, 3, 2, 3];
      body.add(row(['#', Tr.t('الصنف'), Tr.t('الكمية'), Tr.t('السعر'), Tr.t('الخصم'), Tr.t('المجموع')], flex, bold: true));
      body.add(hair);
      var n = 0;
      for (final l in d.lines) {
        body.add(row(['${++n}', l.name, PrintDocs.fmt(l.qty), PrintDocs.fmt(l.unitPrice), l.discount > 0 ? PrintDocs.fmt(l.discount) : '-', PrintDocs.fmt(l.total)], flex));
        if (o.showSerials) {
          for (var i = 0; i < l.serials.length; i++) {
            body.add(pw.Directionality(
                textDirection: pw.TextDirection.ltr,
                child: pw.Padding(
                    padding: const pw.EdgeInsets.only(left: 14, right: 14, bottom: 1),
                    child: pw.Text('S/N ${l.serials[i]}${i < l.macs.length ? '   MAC ${l.macs[i]}' : ''}', style: st(.85)))));
          }
        }
      }
    }
    body.add(hair);
  }
  if (d.columns != null) {
    final n = d.columns!.length;
    final flex = [for (var i = 0; i < n; i++) i == 0 ? 4 : (i == n - 1 && n >= 5 ? 3 : 2)];
    body.add(row(d.columns!, flex, bold: true));
    body.add(hair);
    for (final r in d.rows) {
      body.add(row(r, flex));
    }
    body.add(hair);
  }

  // ───── الملخص والتذييل ─────
  final foot = <pw.Widget>[
    for (var i = 0; i < d.totals.length; i++) kv('${d.totals[i].$1}${i == d.totals.length - 1 || d.totals[i].$2.contains(RegExp(r'[0-9]')) ? ' (${Tr.t(d.currency)})' : ''}', d.totals[i].$2, bold: i == d.totals.length - 1 || d.totals[i].$1 == Tr.t('الإجمالي')),
    if (d.notes.isNotEmpty) ...[hair, txt('${Tr.t('ملاحظة')}: ${d.notes}', k: .95)],
    if (o.footer.isNotEmpty) ...[pw.SizedBox(height: 6), pw.Center(child: txt(o.footer, k: .95, align: pw.TextAlign.center))],
  ];

  final fmt = pageFormatFor(size);
  final content = <pw.Widget>[...head, ...title, ...body, ...foot];
  if (roll) {
    doc.addPage(pw.Page(
      pageFormat: fmt.copyWith(marginLeft: narrow58 ? 3 * PdfPageFormat.mm : 4 * PdfPageFormat.mm, marginRight: narrow58 ? 3 * PdfPageFormat.mm : 4 * PdfPageFormat.mm, marginTop: 4 * PdfPageFormat.mm, marginBottom: 6 * PdfPageFormat.mm),
      build: (_) => pw.Directionality(textDirection: dir, child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: content)),
    ));
  } else {
    doc.addPage(pw.MultiPage(
      pageFormat: fmt,
      margin: pw.EdgeInsets.all(size == PaperSize.a4 ? 36 : 24),
      build: (_) => [pw.Directionality(textDirection: dir, child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: content))],
    ));
  }
  return doc.save();
}
