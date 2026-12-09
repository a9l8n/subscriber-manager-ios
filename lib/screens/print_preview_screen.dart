import 'package:flutter/material.dart';
import 'package:printing/printing.dart';

import '../core/i18n.dart';
import '../services/app_state.dart';
import '../services/printing/office_identity.dart';
import '../services/printing/pdf_renderer.dart';
import '../services/printing/print_doc.dart';
import '../services/printing/print_docs.dart';
import '../widgets/zeus_kit.dart';

/// معاينة موحّدة قبل الطباعة: PDF حقيقي بخط Cairo، مقاسات A4/A5/58mm/80mm،
/// طباعة ومشاركة وحفظ PDF. الطباعة وإعادة الطباعة قراءة فقط: لا تُنشئ أي حركة
/// مالية أو مخزنية، وتُوسَم النسخ المكرّرة "نسخة معاد طباعتها".
/// لا ندّعي دعم طابعة فعلية: الإرسال يتم عبر نظام الطباعة في المنصة.
class PrintPreviewScreen extends StatefulWidget {
  const PrintPreviewScreen({super.key, required this.doc, this.office, this.initialSize, this.reprint = false});
  final PrintDoc doc;
  final OfficeIdentity? office;
  final PaperSize? initialSize;
  final bool reprint;

  /// يفتح المعاينة من أي شاشة.
  static Future<void> open(BuildContext context, PrintDoc doc, {bool reprint = false}) =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => PrintPreviewScreen(doc: doc, reprint: reprint)));

  @override
  State<PrintPreviewScreen> createState() => _PrintPreviewScreenState();
}

class _PrintPreviewScreenState extends State<PrintPreviewScreen> {
  late PaperSize _size = widget.initialSize ?? PaperSize.a4;
  late bool _rtl = Tr.lang == 'ar';
  late OfficeIdentity _office = widget.office ?? OfficeIdentity.fromSettings(AppState.i.settings);
  late final Future<PdfFonts> _fonts = PdfFonts.load();

  String _sizeLabel(PaperSize s) => switch (s) {
        PaperSize.a4 => 'A4',
        PaperSize.a5 => 'A5',
        PaperSize.mm80 => '80mm',
        PaperSize.mm58 => '58mm',
      };

  @override
  Widget build(BuildContext context) {
    final t = ZTone(context);
    return Scaffold(
      appBar: AppBar(title: Text(PrintDocs.title(widget.doc.kind))),
      body: ZBackdrop(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              for (final s in PaperSize.values) ZFilter(label: _sizeLabel(s), selected: _size == s, onTap: () => setState(() => _size = s)),
              ZFilter(label: _rtl ? 'RTL' : 'LTR', selected: false, onTap: () => setState(() => _rtl = !_rtl)),
              ZFilter(
                  label: Tr.t('كشف السيريال وMAC'),
                  selected: _office.showSerials,
                  onTap: () => setState(() {
                        final o = _office;
                        _office = OfficeIdentity(
                          name: o.name, address: o.address, phone: o.phone, whatsapp: o.whatsapp, open: o.open, close: o.close,
                          days: o.days, holidays: o.holidays, footer: o.footer, logo: o.logo, showLogo: o.showLogo,
                          showAddress: o.showAddress, showPhone: o.showPhone, showWhatsapp: o.showWhatsapp,
                          showHours: o.showHours, showDays: o.showDays, showSerials: !o.showSerials,
                        );
                      })),
            ]),
          ),
          Expanded(
            child: FutureBuilder<PdfFonts>(
              future: _fonts,
              builder: (c, s) {
                if (!s.hasData) return const Center(child: CircularProgressIndicator());
                return PdfPreview(
                  key: ValueKey('$_size$_rtl${_office.showSerials}'),
                  build: (_) => renderPdf(widget.doc, _office, _size, s.data!, rtl: _rtl, reprint: widget.reprint),
                  pdfFileName: '${PrintDocs.title(widget.doc.kind)}-${widget.doc.number}.pdf',
                  canChangePageFormat: false,
                  canChangeOrientation: false,
                  canDebug: false,
                  allowSharing: true,
                  allowPrinting: true,
                  maxPageWidth: 700,
                  scrollViewDecoration: BoxDecoration(color: t.bg),
                );
              },
            ),
          ),
        ]),
      ),
    );
  }
}
