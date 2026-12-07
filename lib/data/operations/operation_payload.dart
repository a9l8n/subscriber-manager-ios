import 'dart:convert';

import 'package:cryptography/cryptography.dart';

/// تمثيل قانوني حتمي لحمولة العملية وبصمتها.
///
/// - ترتيب المفاتيح لا يغيّر النتيجة.
/// - null يعادل الغياب.
/// - 1000 و1000.0 نفس الرقم.
/// - القوائم تُحفظ بترتيبها (الترتيب جزء من المعنى ما لم يُحدَّد غيره).
class OperationPayload {
  const OperationPayload._();

  static Object? canonicalize(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((k) => '$k').toList()..sort();
      return {
        for (final key in keys)
          if (value[key] != null) key: canonicalize(value[key])
      };
    }
    if (value is List) return [for (final item in value) canonicalize(item)];
    if (value is num) {
      if (!value.isFinite) return '$value';
      if (value == value.roundToDouble()) return value.toInt();
      return value;
    }
    return value;
  }

  static String canonicalJson(Map<String, dynamic> payload) =>
      jsonEncode(canonicalize(payload));

  static Future<String> hash(Map<String, dynamic> payload) async {
    final digest = await Sha256().hash(utf8.encode(canonicalJson(payload)));
    return digest.bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  /// هل الحمولتان تمثلان نفس الأثر المالي (وإن اختلفت الحقول الوصفية)؟
  static bool sameFinancialEffect(
      Map<String, dynamic> a, Map<String, dynamic> b) {
    const keys = [
      'kind',
      'subjectId',
      'amount',
      'occurredAt',
      'fundingAccount',
      'archiveCycleId',
    ];
    final ca = canonicalize(a);
    final cb = canonicalize(b);
    if (ca is! Map || cb is! Map) return false;
    for (final key in keys) {
      if (ca[key] != cb[key]) return false;
    }
    return true;
  }
}
