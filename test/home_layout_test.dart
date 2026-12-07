import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/screens/home_screen.dart';

void main() {
  homeActionsTests();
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

void homeActionsTests() {
  group('إجراءات الرئيسية السريعة', () {
    test('الافتراضي: ستة إجراءات كلها ظاهرة', () {
      final l = normalizeHomeActions(null);
      expect(l.order, homeActionKeys);
      expect(l.hidden, isEmpty);
    });
    test('ترتيب وإخفاء محفوظان، والمجهول يُتجاهل', () {
      final l = normalizeHomeActions({
        'order': ['reports', 'x', 'pay'],
        'hidden': ['remind', 'zzz'],
      });
      expect(l.order.take(2), ['reports', 'pay']);
      expect(l.order.toSet(), homeActionKeys.toSet());
      expect(l.hidden, {'remind'});
    });
  });
}
