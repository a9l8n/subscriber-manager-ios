import 'dart:io';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../core/i18n.dart';
import '../../services/label_parser.dart';
import '../../widgets/zeus_kit.dart';

/// التقاط الأرقام التسلسلية والماك بالكاميرا (باركود/QR) أو يدوياً، ثم **مراجعة
/// كاملة قبل الحفظ**: لا شيء يُرسل للسيرفر من هذه الشاشة، تعيد القائمة فقط.
/// على Windows (بلا كاميرا مدعومة) يبقى الإدخال اليدوي.
Future<List<LabelReading>?> captureSerials(
  BuildContext context, {
  List<LabelReading> initial = const [],
  bool requireMac = false,
  int? expected,
  ExistingCheck? existing,
}) =>
    Navigator.of(context).push<List<LabelReading>>(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => ScanCaptureScreen(
          initial: initial, requireMac: requireMac, expected: expected, existing: existing),
    ));

bool get cameraScanSupported =>
    !const bool.fromEnvironment('FLUTTER_TEST') &&
    (Platform.isAndroid || Platform.isIOS);

/// فحص مسبق مقابل السيرفر: يعيد القيم (سيريال/ماك مُطبَّعة بأحرف كبيرة) الموجودة
/// فعلاً. هذا تنبيه قبل الاعتماد فقط؛ المنع الإلزامي يبقى على السيرفر عند الحفظ.
typedef ExistingCheck = Future<Set<String>> Function(List<LabelReading> readings);

class ScanCaptureScreen extends StatefulWidget {
  const ScanCaptureScreen(
      {super.key,
      this.initial = const [],
      this.requireMac = false,
      this.expected,
      this.existing});

  final ExistingCheck? existing;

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
    _wedge.dispose();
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

  Set<String> _serverDups = {};
  String? _checkError;
  bool _checking = false;

  Future<void> _confirm() async {
    final readings = [
      for (final r in _rows)
        LabelReading(serial: r.reading.serial!.toUpperCase(), mac: LabelParser.normalizeMac(r.mac.text), raw: r.raw)
    ];
    final check = widget.existing;
    if (check != null) {
      setState(() { _checking = true; _checkError = null; });
      try {
        final found = await check(readings);
        if (!mounted) return;
        _serverDups = found;
        _checking = false;
        if (found.isNotEmpty) { setState(() {}); return; }
      } catch (e) {
        if (!mounted) return;
        // لا نعتمد بلا فحص: الخطأ يُعرض والمستخدم يعيد المحاولة.
        setState(() { _checking = false; _checkError = Tr.t('تعذّر فحص التكرار مع السيرفر. أعد المحاولة.'); });
        return;
      }
    }
    if (mounted) Navigator.pop(context, readings);
  }

  List<String> get _problems {
    final list = LabelParser.problems([for (final r in _rows) r.reading],
        requireMac: widget.requireMac);
    for (var i = 0; i < _rows.length; i++) {
      final s = _rows[i].serial.text.trim().toUpperCase();
      final m = LabelParser.normalizeMac(_rows[i].mac.text);
      if (_serverDups.contains(s) || (m != null && _serverDups.contains(m.toUpperCase()))) {
        list.add('${Tr.t('السطر')} ${i + 1}: ${Tr.t('مسجّل مسبقاً في المخزون')}');
      }
    }
    if (_checkError != null) list.add(_checkError!);
    final want = widget.expected;
    if (want != null && _rows.length != want) {
      list.add('${Tr.t('العدد المطلوب')} $want ${Tr.t('والمُدخل')} ${_rows.length}');
    }
    return list;
  }

  /// رسالة مشكلة لسطر معيّن (تبدأ بـ «السطر n:»)، أو null إن كان سليماً.
  bool _rowBad(int i, List<String> problems) {
    final tag = '${Tr.t('السطر')} ${i + 1}:';
    return problems.any((p) => p.startsWith(tag));
  }

  Widget _manualPane(ZTone t, String message) => DecoratedBox(
        decoration: BoxDecoration(gradient: t.hero),
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ZIconChip(Icons.keyboard_alt_outlined, size: 56, color: t.accent),
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Text(message, textAlign: TextAlign.center, style: TextStyle(color: t.muted, fontWeight: FontWeight.w600, fontSize: 13)),
            ),
          ]),
        ),
      );

  // قارئ باركود خارجي (USB على ويندوز يعمل كلوحة مفاتيح): يكتب الملصق ثم Enter.
  final _wedge = TextEditingController();
  void _wedgeSubmit(String v) {
    final raw = v.trim();
    _wedge.clear();
    if (raw.isEmpty) return;
    final reading = LabelParser.parse(raw);
    if (reading.isEmpty) return;
    setState(() => _merge(reading));
  }

  Widget _viewfinder(ZTone t) {
    final frame = SizedBox(
      height: 210,
      child: Stack(fit: StackFit.expand, children: [
        if (_camera != null)
          MobileScanner(
            controller: _camera!,
            onDetect: _onDetect,
            // رفض صلاحية الكاميرا أو تعطّلها: رسالة واضحة + الإدخال اليدوي ما زال متاحاً.
            errorBuilder: (c, e) => _manualPane(
                t,
                e.errorCode == MobileScannerErrorCode.permissionDenied
                    ? Tr.t('تم رفض صلاحية الكاميرا. فعّلها من إعدادات الجهاز، أو أدخل الأرقام يدوياً.')
                    : Tr.t('تعذّر تشغيل الكاميرا: أدخل الأرقام يدوياً.')),
          )
        else
          _manualPane(t, Tr.t('الكاميرا غير متاحة على هذا الجهاز: أدخل الأرقام يدوياً.')),
        // إطار التصويب: أربع زوايا فقط (بلا ظلال).
        IgnorePointer(child: CustomPaint(painter: _Corners(t.accent))),
      ]),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(22),
      child: DecoratedBox(
        decoration: BoxDecoration(border: Border.all(color: t.line), borderRadius: BorderRadius.circular(22)),
        child: frame,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = ZTone(context);
    final problems = _problems;
    final want = widget.expected;
    final canConfirm = _rows.isNotEmpty && problems.isEmpty;
    final progress = want == null || want == 0 ? (_rows.isEmpty ? 0.0 : 1.0) : _rows.length / want;
    return Scaffold(
      body: ZBackdrop(
        child: SafeArea(
          child: ZPage(
            maxWidth: 760,
            child: Theme(
              data: zForm(context),
              child: Column(children: [
                ZHeader(
                  title: Tr.t('الأرقام التسلسلية والماك'),
                  subtitle: Tr.t('راجع كل سطر قبل الاعتماد — لا يُحفظ شيء من هنا'),
                  leading: IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => Navigator.maybePop(context)),
                ),
                Expanded(
                  child: ListView(padding: const EdgeInsets.fromLTRB(16, 6, 16, 16), children: [
                    _viewfinder(t),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _wedge,
                      autofocus: Z.desktop,
                      textDirection: TextDirection.ltr,
                      decoration: InputDecoration(prefixIcon: const Icon(Icons.keyboard_outlined), hintText: Tr.t('قارئ باركود خارجي: امسح هنا (Enter بعد كل ملصق)')),
                      onSubmitted: (v) {
                        _wedgeSubmit(v);
                      },
                    ),
                    const SizedBox(height: 14),
                    ZCard(
                      padding: const EdgeInsets.all(14),
                      child: Row(children: [
                        Expanded(
                          child: ZStat(
                            label: want == null ? Tr.t('المقروء') : Tr.t('المقروء / المطلوب'),
                            value: want == null ? '${_rows.length}' : '${_rows.length} / $want',
                            color: problems.isEmpty && _rows.isNotEmpty ? t.ok : t.text,
                            icon: Icons.qr_code_2_rounded,
                          ),
                        ),
                        SizedBox(width: 110, child: ZBar(value: progress, color: problems.isEmpty ? t.ok : t.warn, height: 8)),
                      ]),
                    ),
                    ZSection(Tr.t('الأرقام المقروءة'), trailing: ZButton(Tr.t('إضافة يدوية'), compact: true, primary: false, icon: Icons.add_rounded, onPressed: () => setState(() => _rows.add(_Row(const LabelReading(raw: '')))))),
                    for (var i = 0; i < _rows.length; i++)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: ZCard(
                          padding: const EdgeInsets.fromLTRB(12, 12, 6, 12),
                          accentEdge: _rowBad(i, problems) ? t.warn : t.ok,
                          child: LayoutBuilder(builder: (c, box) {
                            final narrow = box.maxWidth < 520;
                            final serial = TextField(
                              controller: _rows[i].serial,
                              textDirection: TextDirection.ltr,
                              textCapitalization: TextCapitalization.characters,
                              decoration: InputDecoration(labelText: Tr.t('الرقم التسلسلي')),
                              onChanged: (_) => setState(() {}),
                            );
                            final mac = TextField(
                              controller: _rows[i].mac,
                              textDirection: TextDirection.ltr,
                              decoration: InputDecoration(labelText: Tr.t('الماك')),
                              onChanged: (_) => setState(() {}),
                            );
                            final badge = Container(
                              width: 28,
                              height: 28,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(color: t.accent.withValues(alpha: .14), shape: BoxShape.circle),
                              child: Text('${i + 1}', style: TextStyle(color: t.accent, fontWeight: FontWeight.w800, fontSize: 12.5, fontFeatures: Z.tabular)),
                            );
                            final del = IconButton(
                              tooltip: Tr.t('حذف'),
                              icon: Icon(Icons.delete_outline_rounded, color: t.bad),
                              onPressed: () => setState(() => _rows.removeAt(i)),
                            );
                            if (narrow) {
                              return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Padding(padding: const EdgeInsets.only(top: 10), child: badge),
                                const SizedBox(width: 10),
                                Expanded(child: Column(children: [serial, const SizedBox(height: 8), mac])),
                                del,
                              ]);
                            }
                            return Row(children: [
                              badge,
                              const SizedBox(width: 10),
                              Expanded(flex: 5, child: serial),
                              const SizedBox(width: 8),
                              Expanded(flex: 5, child: mac),
                              del,
                            ]);
                          }),
                        ),
                      ),
                    if (problems.isNotEmpty && _rows.isNotEmpty)
                      ZCard(
                        padding: const EdgeInsets.all(14),
                        accentEdge: t.warn,
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Row(children: [
                            Icon(Icons.rule_rounded, size: 18, color: t.warn),
                            const SizedBox(width: 8),
                            Text(Tr.t('يلزم التصحيح قبل الاعتماد'), style: TextStyle(color: t.warn, fontWeight: FontWeight.w800)),
                          ]),
                          const SizedBox(height: 8),
                          for (final p in problems) Padding(padding: const EdgeInsets.only(bottom: 3), child: Text('• $p', style: const TextStyle(fontSize: 13))),
                        ]),
                      ),
                  ]),
                ),
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                  decoration: BoxDecoration(color: Theme.of(context).colorScheme.surface, border: Border(top: BorderSide(color: t.line))),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    if (!canConfirm)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                            _rows.isEmpty ? Tr.t('الاعتماد معطّل: لم يُقرأ أي رقم بعد.') : Tr.t('الاعتماد معطّل: صحّح المشاكل المذكورة أعلاه (تكرار/ماك غير صالح/عدد غير مطابق).'),
                            style: TextStyle(color: t.warn, fontSize: 12.5)),
                      ),
                    Row(children: [Expanded(child: ZButton('${Tr.t('اعتماد')} (${_rows.length})',
                      icon: Icons.check_rounded,
                      onPressed: !canConfirm || _checking ? null : _confirm))]),
                  ]),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// زوايا إطار الماسح.
class _Corners extends CustomPainter {
  _Corners(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    final r = Rect.fromLTWH(size.width * .12, size.height * .16, size.width * .76, size.height * .68);
    const l = 26.0;
    void corner(Offset o, double dx, double dy) {
      canvas.drawLine(o, o.translate(dx * l, 0), p);
      canvas.drawLine(o, o.translate(0, dy * l), p);
    }
    corner(r.topLeft, 1, 1);
    corner(r.topRight, -1, 1);
    corner(r.bottomLeft, 1, -1);
    corner(r.bottomRight, -1, -1);
  }

  @override
  bool shouldRepaint(_Corners old) => old.color != color;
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
