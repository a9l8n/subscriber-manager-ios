import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/central/central_api_client.dart';

void main() {
  group('إعداد عنوان السيرفر المركزي', () {
    test('HTTPS أو شبكة محلية خاصة فقط، وبلا بيانات دخول بالرابط', () {
      for (final allowed in [
        'https://server.example',
        'https://127.0.0.1:4848',
        'http://127.0.0.1:4848',
        'http://localhost:4848',
        'http://192.168.1.5:4848',
        'http://10.0.0.2:4848',
        'http://172.20.0.1:4848',
      ]) {
        expect(CentralApiConfig.isAllowedUrl(Uri.parse(allowed)), isTrue,
            reason: allowed);
      }
      for (final rejected in [
        'http://8.8.8.8:4848',
        'http://server.example',
        'ftp://127.0.0.1',
        'https://user:pass@server.example',
        'https://',
      ]) {
        expect(CentralApiConfig.isAllowedUrl(Uri.parse(rejected)), isFalse,
            reason: rejected);
      }
    });

    test('الإعداد يرفض القائمة الفارغة والعنوان غير الآمن', () {
      expect(() => CentralApiConfig(const []),
          throwsA(isA<CentralApiConfigException>()));
      expect(() => CentralApiConfig([Uri.parse('http://8.8.8.8')]),
          throwsA(isA<CentralApiConfigException>()));
    });
  });
}
