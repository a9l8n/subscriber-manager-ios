import 'dart:io';
import '../core/i18n.dart';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

import '../models/subscriber.dart';
import '../services/app_state.dart';
import '../services/printing/print_docs.dart';
import 'print_preview_screen.dart';

/// أرقام الهاتف: نعتبر القيمة صالحة فقط إذا فيها 7 أرقام أو أكثر.
String cleanPhone(Object? value) {
  final text = '${value ?? ''}'.trim();
  return RegExp(r'\d{7,}').hasMatch(text) ? text : '';
}

/// وصل استلام يُرسم بمحرك فلاتر (يدعم العربية بدون خط إضافي)
/// ثم يتحول لصورة داخل PDF للطباعة أو المشاركة.
class ReceiptScreen extends StatefulWidget {
  final Subscriber sub;
  const ReceiptScreen({super.key, required this.sub});
  @override
  State<ReceiptScreen> createState() => _ReceiptScreenState();
}

class _ReceiptScreenState extends State<ReceiptScreen> {
  final _key = GlobalKey();
  bool _busy = false;
  late final DateTime _now = DateTime.now();

  Subscriber get sub => widget.sub;

  String get _receiptNo {
    final seed = sub.id.codeUnits.fold<int>(0, (a, b) => (a * 31 + b) % 100000);
    return '${DateFormat('yyMMdd', 'en').format(_now)}-${seed.toString().padLeft(5, '0')}';
  }

  Future<Uint8List> _pdf() async {
    final boundary =
        _key.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 3);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final png = data!.buffer.asUint8List();
    final doc = pw.Document();
    final img = pw.MemoryImage(png);
    doc.addPage(pw.Page(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(28),
      build: (_) => pw.Align(
        alignment: pw.Alignment.topCenter,
        child: pw.Image(img, width: 380),
      ),
    ));
    return doc.save();
  }

  Future<void> _run(Future<void> Function() job) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await job();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(Tr.p('ما نجحت العملية: {0}', [e]))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _print() => _run(() async {
        final bytes = await _pdf();
        await Printing.layoutPdf(onLayout: (_) async => bytes);
      });

  Future<void> _shareImage() => _run(() async {
        final boundary =
            _key.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 3);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        final dir = await getTemporaryDirectory();
        final id = sub.username.isEmpty ? sub.id : sub.username;
        final file = File('${dir.path}/receipt_$id.png');
        await file.writeAsBytes(data!.buffer.asUint8List(), flush: true);
        final size = MediaQuery.of(context).size;
        await Share.shareXFiles([XFile(file.path, mimeType: 'image/png')],
            text: Tr.p('وصل {0}', [sub.name]),
            sharePositionOrigin: Rect.fromLTWH(
                size.width / 2 - 1, size.height * .8, 2, 2));
      });

  Future<void> _share() => _run(() async {
        final bytes = await _pdf();
        final id = sub.username.isEmpty ? sub.id : sub.username;
        final size = MediaQuery.of(context).size;
        await Printing.sharePdf(
            bytes: bytes,
            filename: 'receipt_$id.pdf',
            bounds: Rect.fromLTWH(size.width / 2 - 1, size.height * .8, 2, 2));
      });

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: Text(Tr.t('معاينة الطباعة')),
          centerTitle: true,
          actions: [
            IconButton(
                tooltip: Tr.t('وصل PDF موحّد (A4/A5/حراري)'),
                onPressed: () => PrintPreviewScreen.open(
                    context,
                    PrintDocs.subscriptionReceipt(
                        number: _receiptNo,
                        date: _now,
                        subscriber: sub.name,
                        plan: sub.planType,
                        amount: sub.price,
                        debt: sub.debt,
                        phone: cleanPhone(sub.phone),
                        expiry: DateFormat('yyyy-MM-dd', 'en').format(sub.periodEnd))),
                icon: const Icon(Icons.receipt_long_outlined)),
            IconButton(
                tooltip: Tr.t('مشاركة كصورة'),
                onPressed: _busy ? null : _shareImage,
                icon: const Icon(Icons.image_outlined)),
            IconButton(
                tooltip: Tr.t('مشاركة PDF'),
                onPressed: _busy ? null : _share,
                icon: const Icon(Icons.share_outlined)),
            IconButton(
                tooltip: Tr.t('طباعة'),
                onPressed: _busy ? null : _print,
                icon: const Icon(Icons.print_outlined)),
          ],
        ),
        body: Container(
          color: const Color(0xFFD9D9DC),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Center(
                child: RepaintBoundary(key: _key, child: _receipt()),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _busy ? null : _shareImage,
                icon: const Icon(Icons.image_outlined),
                label: Text(Tr.t('مشاركة كصورة')),
              ),
              const SizedBox(height: 8),
              FilledButton.tonalIcon(
                onPressed: _busy ? null : _print,
                icon: const Icon(Icons.print_outlined),
                label: Text(Tr.t('طباعة')),
              ),
            ],
          ),
        ),
      );

  Widget _receipt() {
    final s = AppState.i.settings;
    final office = '${s['officeName'] ?? ''}'.trim();
    final addr = '${s['officeAddress'] ?? ''}'.trim();
    final officePhone = '${s['officePhone'] ?? ''}'.trim();
    final phone = cleanPhone(sub.phone);
    final fmt = DateFormat('yyyy/MM/dd', 'en');
    final days = sub.daysLeft;
    final statusText = sub.status == SubStatus.expired ? 'منتهي' : 'فعّال';
    final statusColor =
        sub.status == SubStatus.expired ? Colors.red : Colors.green.shade700;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Container(
        width: 380,
        padding: const EdgeInsets.all(14),
        color: Colors.white,
        child: DefaultTextStyle(
          style: const TextStyle(color: Color(0xFF1B2433), fontSize: 13),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                  color: const Color(0xFF16305E),
                  borderRadius: BorderRadius.circular(12)),
              child: Row(children: [
                Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(office.isEmpty ? 'وصل استلام' : office,
                            style: const TextStyle(
                                color: Colors.white,
                                fontSize: 17,
                                fontWeight: FontWeight.w800)),
                        if (addr.isNotEmpty)
                          Text(addr,
                              style: const TextStyle(
                                  color: Colors.white70, fontSize: 11)),
                        if (officePhone.isNotEmpty)
                          Text(officePhone,
                              style: const TextStyle(
                                  color: Colors.white70, fontSize: 11)),
                      ]),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(8)),
                  child: Text(Tr.t('وصل استلام'),
                      style: TextStyle(
                          color: Color(0xFF16305E),
                          fontWeight: FontWeight.w800)),
                ),
              ]),
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(
                  color: const Color(0xFFF3F4F7),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFFDDDFE5))),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                Text(Tr.p('رقم الوصل: {0}', [_receiptNo]),
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                Text(DateFormat('yyyy/MM/dd · h:mm a', 'en').format(_now),
                    style: const TextStyle(fontSize: 11)),
              ]),
            ),
            const SizedBox(height: 10),
            _section('بيانات المشترك', [
              ('الاسم', sub.name, null),
              ('رقم الهاتف', phone.isEmpty ? 'غير مسجل' : phone, null),
              if (sub.username.isNotEmpty) ('اسم المستخدم', sub.username, null),
            ]),
            const SizedBox(height: 10),
            _section('تفاصيل الاشتراك', [
              if (sub.planType.isNotEmpty) ('نوع الاشتراك', sub.planType, null),
              ('الحالة', statusText, statusColor),
              ('تاريخ التفعيل', fmt.format(sub.periodBegin), null),
              ('تاريخ الانتهاء', fmt.format(sub.periodEnd), null),
              ('المتبقي', days < 0 ? Tr.p('منتهي منذ {0} يوم', [-days]) : Tr.p('{0} يوم', [days]), null),
              ('الدين الحالي',
                  Tr.p('{0} د.ع', [NumberFormat('#,##0', 'en').format(sub.debt)]), null),
            ]),
          ]),
        ),
      ),
    );
  }

  Widget _section(String title, List<(String, String, Color?)> rows) => Container(
        decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: const Color(0xFFDDDFE5))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            color: const Color(0xFFE3E6EE),
            child: Text('▌ $title',
                style: const TextStyle(
                    fontWeight: FontWeight.w800, color: Color(0xFF16305E))),
          ),
          for (final r in rows)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(children: [
                Text(r.$1,
                    style: const TextStyle(
                        color: Color(0xFF7A8294), fontSize: 11)),
                const Spacer(),
                Flexible(
                  child: Text(r.$2,
                      textAlign: TextAlign.left,
                      style: TextStyle(
                          fontWeight: FontWeight.w700, color: r.$3)),
                ),
              ]),
            ),
        ]),
      );
}
