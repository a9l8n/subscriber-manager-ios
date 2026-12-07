import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/integration/experimental_relational_mode.dart';

void main() {
  test('العلم معطّل افتراضياً (ما لم يُبنَ بـdart-define)', () {
    expect(const ExperimentalRelationalMode().enabled,
        ExperimentalRelationalMode.buildEnabled);
    expect(ExperimentalRelationalMode.current.enabled,
        ExperimentalRelationalMode.buildEnabled);
  });

  test('الوضع المعطّل يرفض الاستعمال', () {
    expect(() => const ExperimentalRelationalMode(enabled: false).ensureEnabled(),
        throwsStateError);
  });

  test('الوضع المفعّل صراحةً يسمح بالاستعمال التجريبي فقط', () {
    expect(
        () => const ExperimentalRelationalMode(enabled: true).ensureEnabled(),
        returnsNormally);
  });
}
