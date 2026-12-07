import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/values/money_input.dart';

void main() {
  test('الأرقام الإنجليزية: نفس دلالات حقل المبلغ الحالي', () {
    expect(MoneyInput.parse('35'), 35000);
    expect(MoneyInput.parse('999'), 999000);
    expect(MoneyInput.parse('1000'), 1000);
    expect(MoneyInput.parse('35,000'), 35000);
    expect(MoneyInput.parse('0'), 0);
    expect(MoneyInput.parse(''), isNull);
    expect(MoneyInput.parse('abc'), isNull);
  });

  test('الأرقام العربية-الهندية', () {
    expect(MoneyInput.parse('٣٥'), 35000);
    expect(MoneyInput.parse('٣٥٬٠٠٠'), 35000);
    expect(MoneyInput.parse('١٢٣٤'), 1234);
    expect(MoneyInput.parse('٠'), 0);
  });

  test('الأرقام الفارسية', () {
    expect(MoneyInput.parse('۳۵'), 35000);
    expect(MoneyInput.parse('۳۵۰۰۰'), 35000);
    expect(MoneyInput.parse('۱۲۳۴'), 1234);
    expect(MoneyInput.parse('۰'), 0);
  });

  test('خلط الأنظمة يعطي نفس النتيجة', () {
    expect(MoneyInput.parse('٣5'), MoneyInput.parse('35'));
    expect(MoneyInput.parse('3۵000'), MoneyInput.parse('35000'));
  });
}
