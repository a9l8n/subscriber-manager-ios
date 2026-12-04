import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/screens/windows_webview_screen.dart';

void main() {
  bool allowed(String value, {bool payment = false}) =>
      allowsWindowsWebUri(Uri.tryParse(value), payment: payment);

  test('portal requires HTTPS and an official FTTH domain', () {
    expect(allowed('https://admin.ftth.iq/login'), isTrue);
    expect(allowed('https://ftth.iq/'), isTrue);
    expect(allowed('https://notftth.iq/'), isFalse);
    expect(allowed('https://ftth.iq.attacker.invalid/'), isFalse);
    expect(allowed('http://admin.ftth.iq/'), isFalse);
    expect(allowed('https://admin.ftth.iq:8080/'), isFalse);
  });

  test('payment permits HTTPS issuer redirects and rejects unsafe schemes', () {
    expect(allowed('https://issuer.invalid/challenge', payment: true), isTrue);
    expect(allowed('https://user@issuer.invalid/pay', payment: true), isFalse);
    expect(allowed('http://issuer.invalid/pay', payment: true), isFalse);
    expect(allowed('file:///c:/local', payment: true), isFalse);
    expect(allowed('javascript:void(0)', payment: true), isFalse);
    expect(allowed('https://', payment: true), isFalse);
  });
}
