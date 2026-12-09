/// قراءة ملصق جهاز (باركود/QR/نص): الرقم التسلسلي والماك. تُراجَع النتيجة
/// يدوياً قبل أي حفظ؛ هذا الملف لا يحفظ شيئاً.
import '../core/i18n.dart';
class LabelReading {
  const LabelReading({this.serial, this.mac, required this.raw});

  final String? serial;
  final String? mac;
  final String raw;

  bool get isEmpty => (serial ?? '').isEmpty && (mac ?? '').isEmpty;

  LabelReading copyWith({String? serial, String? mac}) =>
      LabelReading(serial: serial ?? this.serial, mac: mac ?? this.mac, raw: raw);
}

class LabelParser {
  LabelParser._();

  static final RegExp _macSep =
      RegExp(r'(?<![0-9A-Fa-f])(?:[0-9A-Fa-f]{2}[:\-\.]){5}[0-9A-Fa-f]{2}(?![0-9A-Fa-f])');
  static final RegExp _macKey =
      RegExp(r'MAC(?:\s*ADDR(?:ESS)?)?\s*[:=#]?\s*([0-9A-Fa-f]{12})(?![0-9A-Fa-f])',
          caseSensitive: false);
  static final RegExp _serialKey = RegExp(
      r'(?:S\s*/\s*N|SN|SERIAL(?:\s*(?:NO|NUMBER|#))?)\s*[:=#]?\s*([A-Za-z0-9][A-Za-z0-9\-_]{4,39})',
      caseSensitive: false);

  /// ماك بصيغة AA:BB:CC:DD:EE:FF، أو null إن لم يكن صالحاً.
  static String? normalizeMac(String raw) {
    final hex = raw.replaceAll(RegExp(r'[^0-9A-Fa-f]'), '').toUpperCase();
    if (hex.length != 12) return null;
    if (hex == '000000000000' || hex == 'FFFFFFFFFFFF') return null;
    return [for (var i = 0; i < 12; i += 2) hex.substring(i, i + 2)].join(':');
  }

  static LabelReading parse(String raw) {
    final text = raw.trim();
    String? mac;
    final sep = _macSep.firstMatch(text);
    if (sep != null) mac = normalizeMac(sep.group(0)!);
    mac ??= _macKey.firstMatch(text) == null
        ? null
        : normalizeMac(_macKey.firstMatch(text)!.group(1)!);

    String? serial;
    final key = _serialKey.firstMatch(text);
    if (key != null) {
      serial = key.group(1)!.toUpperCase();
    } else if (mac == null &&
        RegExp(r'^[A-Za-z0-9][A-Za-z0-9\-_]{5,39}$').hasMatch(text)) {
      // باركود مجرد: رمز واحد يُعامل رقماً تسلسلياً مقترحاً (يُراجَع).
      serial = text.toUpperCase();
    }
    if (serial != null && mac != null &&
        serial.replaceAll(RegExp(r'[^0-9A-F]'), '') ==
            mac.replaceAll(':', '')) {
      serial = null; // الماك نفسه لا يُعدّ سيريالاً
    }
    return LabelReading(serial: serial, mac: mac, raw: raw);
  }

  /// مراجعة قائمة قبل الحفظ: مكرر داخل القائمة، ماك غير صالح، سيريال فارغ.
  static List<String> problems(List<LabelReading> items,
      {bool requireMac = false}) {
    final out = <String>[];
    final serials = <String>{};
    final macs = <String>{};
    for (var i = 0; i < items.length; i++) {
      final r = items[i];
      final serial = (r.serial ?? '').trim().toUpperCase();
      if (serial.isEmpty) {
        out.add('${Tr.t('السطر')} ${i + 1}: ${Tr.t('الرقم التسلسلي فارغ')}');
      } else if (!serials.add(serial)) {
        out.add('${Tr.t('السطر')} ${i + 1}: ${Tr.t('الرقم التسلسلي')} $serial ${Tr.t('مكرر')}');
      }
      final mac = (r.mac ?? '').trim();
      if (mac.isNotEmpty) {
        final normal = normalizeMac(mac);
        if (normal == null) {
          out.add('${Tr.t('السطر')} ${i + 1}: ${Tr.t('الماك غير صالح')}');
        } else if (!macs.add(normal)) {
          out.add('${Tr.t('السطر')} ${i + 1}: ${Tr.t('الماك')} $normal ${Tr.t('مكرر')}');
        }
      } else if (requireMac) {
        out.add('${Tr.t('السطر')} ${i + 1}: ${Tr.t('الماك مطلوب')}');
      }
    }
    return out;
  }
}
