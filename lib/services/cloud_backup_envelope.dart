import 'dart:convert';
import 'dart:isolate';

import 'package:cryptography/cryptography.dart';

class CloudBackupEnvelope {
  static const format = 'milano.encrypted-backup.v1';
  static const _maxBytes = 48 * 1024 * 1024;
  static final _cipher = AesGcm.with256bits();
  static final _kdf =
      Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: 310000, bits: 256);
  static final _secret = RegExp(
    r'password|passwd|pwd|token|secret|cvv|cvc|cardnumber|cardexpiry|cardholder|iban|otp|'
    r'^(pan|pin|payzaincashnumber|googleclientid|portalwebp)$',
    caseSensitive: false,
  );

  static Object? scrub(Object? value) => switch (value) {
        Map map => {
            for (final e in map.entries)
              if (!_secret.hasMatch(
                  e.key.toString().replaceAll(RegExp(r'[^a-zA-Z0-9]'), '')))
                e.key.toString(): scrub(e.value),
          },
        List list => [for (final entry in list) scrub(entry)],
        _ => value,
      };

  static bool isEncrypted(String json) {
    final value = jsonDecode(json);
    return value is Map && value['format'] == format;
  }

  static void _validate(Object? value) {
    if (value is! Map ||
        value['version'] != 1 ||
        value['customers'] is! List ||
        value['transactions'] is! List) {
      throw const FormatException('صيغة النسخة الاحتياطية غير صالحة');
    }
  }

  static Future<String> seal(String json, String passphrase,
          {required String version, required DateTime now}) =>
      Isolate.run(() => _seal(json, passphrase, version, now));

  static Future<String> _seal(
      String json, String passphrase, String version, DateTime now) async {
    if (passphrase.length < 12) {
      throw const FormatException('عبارة التشفير تحتاج 12 حرفاً على الأقل');
    }
    final data = jsonDecode(json);
    _validate(data);
    final input = utf8.encode(jsonEncode(scrub(data)));
    if (input.length > _maxBytes) {
      throw const FormatException('حجم النسخة أكبر من الحد المدعوم');
    }
    final salt = [..._cipher.newNonce(), ..._cipher.newNonce()];
    final metadata = {
      'format': format,
      'version': version,
      'createdAt': now.toUtc().toIso8601String(),
      'salt': base64Encode(salt),
    };
    final key = await _kdf.deriveKey(
      secretKey: SecretKey(utf8.encode(passphrase)),
      nonce: salt,
    );
    final box = await _cipher.encrypt(
      input,
      secretKey: key,
      aad: utf8.encode(jsonEncode(metadata)),
    );
    return jsonEncode({
      ...metadata,
      'nonce': base64Encode(box.nonce),
      'mac': base64Encode(box.mac.bytes),
      'data': base64Encode(box.cipherText),
    });
  }

  static Future<String> open(String json, String? passphrase) =>
      Isolate.run(() => _open(json, passphrase));

  static Future<String> _open(String json, String? passphrase) async {
    final value = jsonDecode(json);
    if (value is! Map || value['format'] != format) {
      _validate(value);
      return jsonEncode(scrub(value));
    }
    if (passphrase == null || passphrase.length < 12) {
      throw const FormatException('أدخل عبارة تشفير النسخة');
    }
    try {
      final metadata = {
        for (final key in ['format', 'version', 'createdAt', 'salt'])
          key: value[key] as String,
      };
      final salt = base64Decode(metadata['salt']!);
      final data = value['data'] as String;
      if (salt.length != 24 || data.length > _maxBytes * 4 ~/ 3 + 4) {
        throw const FormatException('بنية النسخة المشفرة غير صالحة');
      }
      final key = await _kdf.deriveKey(
        secretKey: SecretKey(utf8.encode(passphrase)),
        nonce: salt,
      );
      final bytes = await _cipher.decrypt(
        SecretBox(base64Decode(data),
            nonce: base64Decode(value['nonce'] as String),
            mac: Mac(base64Decode(value['mac'] as String))),
        secretKey: key,
        aad: utf8.encode(jsonEncode(metadata)),
      );
      final decoded = jsonDecode(utf8.decode(bytes));
      _validate(decoded);
      return jsonEncode(scrub(decoded));
    } catch (_) {
      throw const FormatException('عبارة التشفير غير صحيحة أو النسخة تالفة');
    }
  }
}
