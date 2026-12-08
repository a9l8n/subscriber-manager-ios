import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';

/// توليد وتجزئة رموز الـAPI.
///
/// - الرموز عشوائية آمنة (256 بت) ولا تُخزَّن نصاً أبداً؛ يُخزَّن SHA-256 فقط.
/// - SHA-256 كافٍ هنا لأن الرمز نفسه عالي العشوائية، وليس كلمة مرور بشرية.
abstract final class ApiTokens {
  static const String tokenPrefix = 'mil_';

  static String newToken([Random? random]) {
    final rng = random ?? Random.secure();
    final bytes = List<int>.generate(32, (_) => rng.nextInt(256));
    return '$tokenPrefix${base64Url.encode(bytes).replaceAll('=', '')}';
  }

  /// معرّف داخلي غير سرّي (جهاز/جلسة/طلب).
  static String newId(String prefix, [Random? random]) {
    final rng = random ?? Random.secure();
    final bytes = List<int>.generate(12, (_) => rng.nextInt(256));
    return '${prefix}_${base64Url.encode(bytes).replaceAll('=', '')}';
  }

  /// رمز اقتران قصير قابل للقراءة الهاتفية: مجموعات من 4 أحرف.
  static String newPairingCode([Random? random]) {
    final rng = random ?? Random.secure();
    const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final chars = List<String>.generate(
        16, (_) => alphabet[rng.nextInt(alphabet.length)]);
    return [
      for (var i = 0; i < 16; i += 4) chars.sublist(i, i + 4).join(),
    ].join('-');
  }

  static Future<String> hash(String value) async {
    final digest = await Sha256().hash(utf8.encode(value));
    return digest.bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  static bool looksLikeToken(String value) => value.startsWith(tokenPrefix);
}
