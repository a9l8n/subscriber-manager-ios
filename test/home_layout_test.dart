import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/screens/home_screen.dart';

void main() {
  group('تفضيلات الرئيسية', () {
    test('بلا تفضيل محفوظ: الترتيب الافتراضي وكل الأقسام ظاهرة', () {
      final l = normalizeHomeLayout(null);
      expect(l.order, homeSectionKeys);
      expect(l.hidden, isEmpty);
    });

    test('مفاتيح مجهولة ومكررة تُتجاهل والأقسام الناقصة تُضاف بالآخر', () {
      final l = normalizeHomeLayout({
        'order': ['chart', 'bogus', 'chart', 'finance'],
        'hidden': ['nope', 'tasks'],
      });
      expect(l.order.take(2), ['chart', 'finance']);
      expect(l.order.toSet(), homeSectionKeys.toSet());
      expect(l.order, hasLength(homeSectionKeys.length));
      expect(l.hidden, {'tasks'});
    });

    test('بيانات تالفة لا تكسر شيئاً', () {
      expect(normalizeHomeLayout('x').order, homeSectionKeys);
      expect(normalizeHomeLayout({'order': 5, 'hidden': 'a'}).order, homeSectionKeys);
    });
  });
}
