import 'legacy_field_policy.dart';

/// يحذف أي مفتاح يشبه سرّاً من أي عمق قبل التخزين أو الطبع.
/// لا يُبدّل القيم، بل يحذف الحقل كاملاً.
class SecretScrubber {
  const SecretScrubber._();

  static Object? scrub(Object? value) {
    if (value is Map) {
      return {
        for (final entry in value.entries)
          if (!LegacyFieldPolicy.isSecretKey('${entry.key}'))
            '${entry.key}': scrub(entry.value)
      };
    }
    if (value is List) return [for (final item in value) scrub(item)];
    return value;
  }
}
