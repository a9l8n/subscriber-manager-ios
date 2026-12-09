import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/core/i18n.dart';

void main() {
  tearDown(() => Tr.lang = 'ar');

  test('التبديل المباشر: العربية أصل، والإنجليزية عند الطلب، وغياب الترجمة آمن', () {
    expect(Tr.t('اتصال'), 'اتصال');
    Tr.lang = 'en';
    expect(Tr.t('اتصال'), 'Connect');
    expect(Tr.t('نص بلا ترجمة'), 'نص بلا ترجمة');
    Tr.lang = 'ar';
    expect(Tr.t('اتصال'), 'اتصال');
  });
}
