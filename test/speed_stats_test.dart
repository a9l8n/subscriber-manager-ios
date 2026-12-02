import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/speed_stats.dart';

void main() {
  test('الذروة اللحظية تبقى كما هي (لا تُحذف)', () {
    expect(SpeedStats.peakInstant([40, 60, 147.78, 55]), 147.78);
    expect(SpeedStats.peakInstant([]), isNull);
  });
  test('الذروة المستدامة = أفضل نافذة 2 ثانية (8 عينات)', () {
    // قفزة واحدة 150 وسط 50: المستدامة أقل بكثير من اللحظية
    final s = [for (var i = 0; i < 40; i++) i == 20 ? 150.0 : 50.0];
    final sus = SpeedStats.sustainedPeak(s)!;
    expect(sus, closeTo((150 + 7 * 50) / 8, 1e-9));
    expect(sus, lessThan(SpeedStats.peakInstant(s)!));
  });
  test('سرعة ثابتة: المستدامة = اللحظية = المتوسط', () {
    final s = List.filled(30, 100.0);
    expect(SpeedStats.sustainedPeak(s), 100);
    expect(SpeedStats.peakInstant(s), 100);
  });
  test('عينات أقل من النافذة: لا مستدامة (لا اختلاق)', () {
    expect(SpeedStats.sustainedPeak([10, 20, 30]), isNull);
  });
  test('نسبة الذروة للمتوسط: 147.78 مقابل 58.3', () {
    expect(SpeedStats.burstRatio([147.78, 20], 58.3)!, closeTo(2.53, 0.01));
    expect(SpeedStats.burstRatio([1], 0), isNull);
  });
}
