import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/label_parser.dart';

void main() {
  test('سيريال وماك من ملصق نصي', () {
    final r = LabelParser.parse('S/N: ZTEGC1234567  MAC: 00:1A:2b:3c:4d:5e');
    expect(r.serial, 'ZTEGC1234567');
    expect(r.mac, '00:1A:2B:3C:4D:5E');
  });

  test('ماك بلا فواصل بعد كلمة MAC، وسيريال بصيغة SN', () {
    final r = LabelParser.parse('SN=ABC-12345\nMAC 001a2b3c4d5e');
    expect(r.serial, 'ABC-12345');
    expect(r.mac, '00:1A:2B:3C:4D:5E');
  });

  test('باركود مجرد يُقترح سيريالاً، وماك مجرد لا يصير سيريالاً', () {
    expect(LabelParser.parse('48575443A1B2C3D4').serial, '48575443A1B2C3D4');
    final m = LabelParser.parse('00-1A-2B-3C-4D-5E');
    expect(m.mac, '00:1A:2B:3C:4D:5E');
    expect(m.serial, isNull);
  });

  test('ماك صفري/بث مرفوض ونص قصير لا يُقترح', () {
    expect(LabelParser.normalizeMac('00:00:00:00:00:00'), isNull);
    expect(LabelParser.normalizeMac('FF:FF:FF:FF:FF:FF'), isNull);
    expect(LabelParser.parse('12').isEmpty, isTrue);
  });

  test('المراجعة: مكرر وفارغ وماك سيئ', () {
    final p = LabelParser.problems([
      const LabelReading(serial: 'A1B2C3', mac: '00:1A:2B:3C:4D:5E', raw: ''),
      const LabelReading(serial: 'a1b2c3', mac: '00:1A:2B:3C:4D:5E', raw: ''),
      const LabelReading(serial: '', mac: 'zz', raw: ''),
    ]);
    expect(p.length, 4);
    expect(LabelParser.problems([
      const LabelReading(serial: 'X1Y2Z3', mac: '00:1A:2B:3C:4D:5E', raw: '')
    ]), isEmpty);
  });
}
