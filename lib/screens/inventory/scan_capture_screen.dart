import 'dart:io';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../core/i18n.dart';
import '../../services/label_parser.dart';
import '../../widgets/finance_surface.dart';

/// التقاط الأرقام التسلسلية والماك بالكاميرا (باركود/QR) أو يدوياً، ثم **مراجعة
/// كاملة قبل الحفظ**: لا شيء يُرسل للسيرفر من هذه الشاشة، تعيد القائمة فقط.
/// على Windows (بلا كاميرا مدعومة) يبقى الإدخال اليدوي.
Future<List<LabelReading>?> captureSerials(
  BuildContext context, {
  List<LabelReading> initial = const [],
  bool requireMac = false,
  int? expected,
}) =>
    Navigator.of(context).push<List<LabelReading>>(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => ScanCaptureScreen(
          initial: initial, requireMac: requireMac, expected: expected),
    ));

bool get cameraScanSupported =>
    !const bool.fromEnvironment('FLUTTER_TEST') &&
    (Platform.isAndroid || Platform.isIOS);

class ScanCaptureScreen extends StatefulWidget {
  const ScanCaptureScreen(
      {super.key,
      this.initial = const [],
      this.requireMac = false,
      this.expected});

  final List<LabelReading> initial;
  final bool requireMac;
  final int? expected;

  @override
  State<ScanCaptureScreen> createState() => _ScanCaptureScreenState();
}

class _Row {
  _Row(LabelReading r)
      : serial = TextEditingController(text: r.serial ?? ''),
        mac = TextEditingController(text: r.mac ?? ''),
        raw = r.raw;
  final TextEditingController serial;
  final TextEditingController mac;
  final String raw;
  LabelReading get reading =>
      LabelReading(serial: serial.text.trim(), mac: mac.text.trim(), raw: raw);
}

class _ScanCaptureScreenState extends State<ScanCaptureScreen> {
  final List<_Row> _rows = [];
  MobileScannerController? _camera;
  DateTime _lastScan = DateTime.fromMillisecondsSinceEpoch(0);
  String? _lastRaw;

  @override
  void initState() {
    super.initState();
    for (final r in widget.initial) {
      _rows.add(_Row(r));
    }
    if (cameraScanSupported) {
      _camera = MobileScannerController(
          formats: const [BarcodeFormat.all], detectionSpeed: DetectionSpeed.noDuplicates);
    }
  }

  @override
  void dispose() {
    _camera?.dispose();
    for (final r in _rows) {
      r.serial.dispose();
      r.mac.dispose();
    }
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    final now = DateTime.now();
    for (final b in capture.barcodes) {
      final raw = b.rawValue?.trim() ?? '';
      if (raw.isEmpty) continue;
      // نفس الرمز خلال ثانيتين لا يتكرر.
      if (raw == _lastRaw && now.difference(_lastScan).inSeconds < 2) continue;
      _lastRaw = raw;
      _lastScan = now;
      final reading = LabelParser.parse(raw);
      if (reading.isEmpty) continue;
      setState(() => _merge(reading));
    }
  }

  /// ملصق يحوي الماك فقط يُكمل سطراً بلا ماك، وإلا يُضاف سطر جديد.
  void _merge(LabelReading r) {
    if ((r.serial ?? '').isEmpty) {
      final open = _rows.where((x) => x.mac.text.trim().isEmpty).toList();
      if (open.isNotEmpty) {
        open.last.mac.text = r.mac ?? '';
        return;
      }
    }
    if ((r.mac ?? '').isEmpty) {
      final open = _rows.where((x) => x.serial.text.trim().isEmpty).toList();
      if (open.isNotEmpty) {
        open.last.serial.text = r.serial ?? '';
        return;
      }
    }
    _rows.add(_Row(r));
  }

  List<String> get _problems {
    final list = LabelParser.problems([for (final r in _rows) r.reading],
        requireMac: widget.requireMac);
    final want = widget.expected;
    if (want != null && _rows.length != want) {
      list.add('${Tr.t('العدد المطلوب')} $want ${Tr.t('والمُدخل')} ${_rows.length}');
    }
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final problems = _problems;
    return Scaffold(
      appBar: AppBar(
          title: Text(Tr.t('الأرقام التسلسلية والماك')), centerTitle: true),
      body: Theme(
        data: financeFormTheme(context),
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_camera != null)
              ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: SizedBox(
                  height: 220,
                  child: MobileScanner(controller: _camera!, onDetect: _onDetect),
                ),
              )
            else
              FinanceSurface(
                child: Text(Tr.t('الكاميرا غير متاحة على هذا الجهاز: أدخل الأرقام يدوياً.')),
              ),
            const SizedBox(height: 12),
            for (var i = 0; i < _rows.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: FinanceSurface(
                  child: Row(children: [
                    Expanded(
                      flex: 5,
                      child: TextField(
                        controller: _rows[i].serial,
                        textDirection: TextDirection.ltr,
                        textCapitalization: TextCapitalization.characters,
                        decoration:
                            InputDecoration(labelText: Tr.t('الرقم التسلسلي')),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 5,
                      child: TextField(
                        controller: _rows[i].mac,
                        textDirection: TextDirection.ltr,
                        decoration: InputDecoration(labelText: Tr.t('الماك')),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    IconButton(
                      tooltip: Tr.t('حذف'),
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => setState(() => _rows.removeAt(i)),
                    ),
                  ]),
                ),
              ),
            OutlinedButton.icon(
              onPressed: () => setState(() => _rows.add(_Row(const LabelReading(raw: '')))),
              icon: const Icon(Icons.add_rounded),
              label: Text(Tr.t('إضافة يدوية')),
            ),
            if (problems.isNotEmpty && _rows.isNotEmpty) ...[
              const SizedBox(height: 12),
              FinanceSurface(
                color: Theme.of(context).colorScheme.errorContainer,
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [for (final p in problems) Text(p)]),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _rows.isEmpty || problems.isNotEmpty
                  ? null
                  : () => Navigator.pop(context, [
                        for (final r in _rows)
                          LabelReading(
                              serial: r.reading.serial!.toUpperCase(),
                              mac: LabelParser.normalizeMac(r.mac.text),
                              raw: r.raw)
                      ]),
              icon: const Icon(Icons.check_rounded),
              label: Text('${Tr.t('اعتماد')} (${_rows.length})'),
            ),
          ],
        ),
      ),
    );
  }
}

/// قراءة باركود واحد (باركود صنف) بالكاميرا؛ null عند الإلغاء أو عدم دعم الكاميرا.
Future<String?> scanBarcodeOnce(BuildContext context) async {
  if (!cameraScanSupported) return null;
  return showDialog<String>(
    context: context,
    builder: (c) => Dialog(
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        height: 320,
        child: Stack(children: [
          MobileScanner(
            onDetect: (capture) {
              for (final b in capture.barcodes) {
                final raw = b.rawValue?.trim() ?? '';
                if (raw.isNotEmpty) {
                  Navigator.pop(c, raw);
                  return;
                }
              }
            },
          ),
          Positioned(
            top: 4,
            right: 4,
            child: IconButton(
                icon: const Icon(Icons.close_rounded, color: Colors.white),
                onPressed: () => Navigator.pop(c)),
          ),
        ]),
      ),
    ),
  );
}
