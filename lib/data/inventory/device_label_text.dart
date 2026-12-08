import 'inventory_service.dart';

/// ما قُرئ من **نص** ملصق جهاز: مرشحات يراجعها المستخدم، لا تُحفظ تلقائياً.
class DeviceLabelReading {
  const DeviceLabelReading({required this.serials, required this.macs});

  final List<String> serials;

  /// بصيغة `AA:BB:CC:DD:EE:FF`.
  final List<String> macs;

  bool get isEmpty => serials.isEmpty && macs.isEmpty;

  /// أكثر من مرشح لأيٍّ منهما: على المستخدم أن يختار.
  bool get isAmbiguous => serials.length > 1 || macs.length > 1;

  // ماك بفواصل متسقة، أو بصيغة النقاط الثلاثية.
  static final RegExp _separated = RegExp(
      r'(?<![0-9A-F:\-.])(?:[0-9A-F]{2}([:\-])(?:[0-9A-F]{2}\1){4}[0-9A-F]{2}'
      r'|[0-9A-F]{4}\.[0-9A-F]{4}\.[0-9A-F]{4})(?![0-9A-F:\-])',
      caseSensitive: false);

  // 12 خانة متصلة لا تُعد ماك إلا إذا سبقها وسمه.
  static final RegExp _labelledMac = RegExp(
      r'(?<![A-Z0-9])MAC(?:\s*(?:ADDRESS|ADDR|ID))?\s*[:#]?\s*'
      r'([0-9A-F]{12})(?![0-9A-Z])',
      caseSensitive: false);

  // لا تخمين لرقم تسلسلي بلا وسم.
  static final RegExp _serial = RegExp(
      r'(?<![A-Z0-9])(?:(?:G?PON\s*)?S\s*/?\s*N|SERIAL(?:\s*(?:NUMBER|NO\.?))?)'
      r'(?![A-Z])\s*[:#]?\s*([A-Z0-9][A-Z0-9\-]{5,31})(?![A-Z0-9\-])',
      caseSensitive: false);

  /// لا يصحّح أخطاء القراءة (مثل O/0): ما لا يطابق يُترك للإدخال اليدوي.
  static DeviceLabelReading parse(String text) {
    final macs = <String>{
      for (final m in _separated.allMatches(text)) normalizeMac(m[0])!,
      for (final m in _labelledMac.allMatches(text)) normalizeMac(m[1])!,
    };
    final serials = <String>{
      for (final m in _serial.allMatches(text))
        if (m[1]!.contains(RegExp(r'[0-9]'))) m[1]!.toUpperCase(),
    };
    return DeviceLabelReading(
        serials: List.unmodifiable(serials), macs: List.unmodifiable(macs));
  }
}
