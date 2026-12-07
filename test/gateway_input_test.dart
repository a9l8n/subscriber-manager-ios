import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/messaging/gateway_client.dart';

void main() {
  test('المفتاح الملصوق: مسافات ومحارف مخفية وBearer وعلامات اقتباس', () {
    expect(GatewayInput.token(' ‏abc123​\n'), 'abc123');
    expect(GatewayInput.token('Bearer "k-9f\u202C"'), 'k-9f');
    expect(GatewayInput.token('ab٣۴'), 'ab34');
  });
  test('العنوان: بلا شرطة أخيرة ولا محارف مخفية', () {
    expect(GatewayInput.url('https://pc.ts.net:8443/‎ '), 'https://pc.ts.net:8443');
  });
}
