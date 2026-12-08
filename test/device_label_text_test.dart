// قراءة نص ملصق الجهاز: مرشحات موسومة فقط بلا تخمين. أرقام وهمية.
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/inventory/device_label_text.dart';

void main() {
  test('ملصق ONT: ماك بفواصل ورقم GPON', () {
    final r = DeviceLabelReading.parse(
        'Model: X1\nMAC: aa-bb-cc-11-22-33\nGPON SN: TEST1A2B3C4D\nInput 12V');
    expect(r.macs, ['AA:BB:CC:11:22:33']);
    expect(r.serials, ['TEST1A2B3C4D']);
    expect(r.isAmbiguous, isFalse);
  });

  test('صيغ مختلفة، والقيمة على السطر التالي، بلا تكرار', () {
    final r = DeviceLabelReading.parse(
        'S/N:\n  2150087654321\nSerial No. 2150087654321\nMAC AABBCC112233\n'
        'aabb.cc11.2233');
    expect(r.serials, ['2150087654321']);
    expect(r.macs, ['AA:BB:CC:11:22:33']);
  });

  test('ماكان مختلفان = اختيار المستخدم', () {
    final r = DeviceLabelReading.parse(
        'LAN AA:BB:CC:11:22:33  WAN AA:BB:CC:11:22:34');
    expect(r.macs, hasLength(2));
    expect(r.isAmbiguous, isTrue);
  });

  test('لا تخمين: أرقام بلا وسم، فواصل مختلطة، ماك أطول، كلمات', () {
    for (final text in [
      'AABBCC112233 2150087654321',
      'AA:BB-CC:11:22:33',
      'AA:BB:CC:11:22:33:44',
      'MAC AABBCC11223344',
      'SN: PASSWORD',
      'ISN 1234567',
      'SSID: home-123456',
      '',
    ]) {
      expect(DeviceLabelReading.parse(text).isEmpty, isTrue, reason: text);
    }
  });
}
