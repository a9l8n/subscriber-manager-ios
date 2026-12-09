import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'central_api_client.dart';

/// بصمة SHA-256 لشهادة DER بصيغة `AB:CD:…` ليقارنها الإنسان بالمعروضة على
/// جهاز السيرفر.
Future<String> certificateFingerprint(List<int> der) async {
  final hash = await Sha256().hash(der);
  return [
    for (final b in hash.bytes) b.toRadixString(16).padLeft(2, '0').toUpperCase()
  ].join(':');
}

/// الشهادة التي عرضها السيرفر قبل أي ثقة.
class ServerCertificateProbe {
  const ServerCertificateProbe(this.der, this.fingerprint);

  final Uint8List der;
  final String fingerprint;
}

/// مفتاح التثبيت لعنوان: `host:port`.
String serverPinKey(Uri url) => '${url.host}:${url.hasPort ? url.port : 443}';

/// يقرأ شهادة السيرفر دون إرسال أي بيانات ثم يغلق الاتصال فوراً. لا تُعتمد
/// الشهادة هنا؛ الاعتماد قرار المستخدم بعد مطابقة البصمة (TOFU مع تأكيد بشري).
Future<ServerCertificateProbe> probeServerCertificate(Uri url,
    {Duration timeout = const Duration(seconds: 8)}) async {
  if (url.scheme != 'https') {
    throw const CentralApiConfigException('تثبيت الشهادة يخص عناوين HTTPS فقط');
  }
  X509Certificate? seen;
  SecureSocket? socket;
  try {
    socket = await SecureSocket.connect(
      url.host,
      url.hasPort ? url.port : 443,
      context: SecurityContext(withTrustedRoots: false),
      onBadCertificate: (certificate) {
        seen = certificate;
        return true; // فقط لقراءتها؛ لا يُرسل شيء عبر هذا الاتصال.
      },
      timeout: timeout,
    );
    final certificate = socket.peerCertificate ?? seen;
    if (certificate == null) {
      throw const CentralApiIdentityException('لم يعرض السيرفر شهادة');
    }
    final der = Uint8List.fromList(certificate.der);
    return ServerCertificateProbe(der, await certificateFingerprint(der));
  } on SocketException catch (e) {
    throw CentralApiUnreachable('تعذّر الوصول للسيرفر: ${e.message}');
  } on TimeoutException {
    throw const CentralApiUnreachable('لم يرد السيرفر ضمن المهلة');
  } on HandshakeException {
    throw const CentralApiIdentityException('تعذّرت مصافحة TLS مع السيرفر');
  } finally {
    socket?.destroy();
  }
}
