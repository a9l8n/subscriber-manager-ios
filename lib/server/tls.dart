import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// خطأ إعداد TLS برسالة آمنة لا تحوي مساراً ولا سرّاً.
class TlsConfigException implements Exception {
  const TlsConfigException(this.message);

  final String message;

  @override
  String toString() => 'TlsConfigException($message)';
}

/// شهادة السيرفر ومفتاحه: تُحمَّل من ملفات PEM فقط، ولا يُسمح بأي مسار
/// يتجاوز التحقق أو يعطّل التحقق من الشهادة.
class ServerTlsConfig {
  ServerTlsConfig._(this.context, this.certificateDer);

  final SecurityContext context;
  final Uint8List certificateDer;

  static Future<ServerTlsConfig> fromPemFiles({
    required String certificatePath,
    required String privateKeyPath,
    String? privateKeyPassword,
  }) async {
    final certificate = File(certificatePath);
    final privateKey = File(privateKeyPath);
    if (!await certificate.exists() || await certificate.length() == 0) {
      throw const TlsConfigException('شهادة السيرفر مفقودة أو فارغة');
    }
    if (!await privateKey.exists() || await privateKey.length() == 0) {
      throw const TlsConfigException('مفتاح السيرفر الخاص مفقود أو فارغ');
    }
    final der = certificateDerFromPem(await certificate.readAsString());
    final SecurityContext context;
    try {
      context = SecurityContext(withTrustedRoots: false)
        ..useCertificateChain(certificatePath, password: privateKeyPassword)
        ..usePrivateKey(privateKeyPath, password: privateKeyPassword);
    } on TlsException {
      // لا نعيد رسالة المنصة: قد تحوي مسار الملف.
      throw const TlsConfigException('تعذّر تحميل شهادة السيرفر أو مفتاحها');
    }
    return ServerTlsConfig._(context, der);
  }
}

/// DER لشهادة PEM واحدة (أول شهادة في النص).
Uint8List certificateDerFromPem(String pem) {
  final match =
      RegExp(r'-----BEGIN CERTIFICATE-----([\s\S]*?)-----END CERTIFICATE-----')
          .firstMatch(pem);
  if (match == null) {
    throw const TlsConfigException('الشهادة ليست PEM صالحة');
  }
  final body = match.group(1)!.replaceAll(RegExp(r'\s'), '');
  if (body.isEmpty) {
    throw const TlsConfigException('الشهادة PEM فارغة');
  }
  try {
    return Uint8List.fromList(base64Decode(body));
  } on FormatException {
    throw const TlsConfigException('الشهادة PEM تالفة');
  }
}

/// مجموعة شهادات موثوقة مثبّتة بالمحتوى (Certificate Pinning).
///
/// المقارنة على DER الكامل وليست بالاسم أو بنوع الفحص: أي شهادة غير مثبتة
/// تُرفض، حتى لو أصدرتها جهة معروفة. لا توجد طريقة لتعطيل التحقق.
class CertificatePinSet {
  CertificatePinSet(Iterable<Uint8List> pinnedDer)
      : _pins = [for (final der in pinnedDer) Uint8List.fromList(der)] {
    if (_pins.isEmpty) {
      throw const TlsConfigException('مجموعة التثبيت لا تقبل أن تكون فارغة');
    }
  }

  factory CertificatePinSet.fromPem(Iterable<String> pinnedPem) {
    final pins = <Uint8List>[];
    for (final pem in pinnedPem) {
      pins.add(certificateDerFromPem(pem));
    }
    return CertificatePinSet(pins);
  }

  final List<Uint8List> _pins;

  int get length => _pins.length;

  /// هل الشهادة المعروضة مطابقة حرفياً لإحدى الشهادات المثبتة؟
  bool allows(X509Certificate certificate) {
    for (final pin in _pins) {
      final der = certificate.der;
      if (pin.length != der.length) continue;
      var same = true;
      for (var i = 0; i < pin.length; i++) {
        if (pin[i] != der[i]) {
          same = false;
          break;
        }
      }
      if (same) return true;
    }
    return false;
  }
}
