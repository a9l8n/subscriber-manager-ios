import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/server/app_server.dart';
import 'package:wakeel_app/server/tls.dart';

String _pem(String label) =>
    '-----BEGIN CERTIFICATE-----\n${base64Encode(utf8.encode(label))}\n-----END CERTIFICATE-----';

void main() {
  group('أدوات TLS', () {
    test('استخراج DER من PEM ورفض غير PEM', () {
      expect(certificateDerFromPem(_pem('abc')), utf8.encode('abc'));
      expect(() => certificateDerFromPem('not a certificate'),
          throwsA(isA<TlsConfigException>()));
      expect(
          () => certificateDerFromPem(
              '-----BEGIN CERTIFICATE-----\n!!!\n-----END CERTIFICATE-----'),
          throwsA(isA<TlsConfigException>()));
    });

    test('مجموعة التثبيت ترفض الفراغ وتقبل شهادات PEM', () {
      expect(() => CertificatePinSet(const []),
          throwsA(isA<TlsConfigException>()));
      final pins = CertificatePinSet.fromPem([_pem('one'), _pem('two')]);
      expect(pins.length, 2);
    });

    test('ملفات الشهادة أو المفتاح المفقودة فشل مغلق', () async {
      await expectLater(
          ServerTlsConfig.fromPemFiles(
              certificatePath: 'missing-cert.pem',
              privateKeyPath: 'missing-key.pem'),
          throwsA(isA<TlsConfigException>()));
    });
  });

  group('حارس الاستماع', () {
    test('loopback مسموح دائماً', () {
      ensureBindingAllowed(InternetAddress.loopbackIPv4,
          allowLan: false, tlsConfigured: false);
      ensureBindingAllowed(InternetAddress.loopbackIPv6,
          allowLan: false, tlsConfigured: false);
    });

    test('الشبكة تحتاج موافقة صريحة ثم TLS', () {
      expect(
          () => ensureBindingAllowed(InternetAddress.anyIPv4,
              allowLan: false, tlsConfigured: true),
          throwsA(isA<NetworkExposureBlockedException>()));
      expect(
          () => ensureBindingAllowed(InternetAddress.anyIPv4,
              allowLan: true, tlsConfigured: false),
          throwsA(isA<NetworkExposureBlockedException>()));
      ensureBindingAllowed(InternetAddress.anyIPv4,
          allowLan: true, tlsConfigured: true);
    });
  });
}
