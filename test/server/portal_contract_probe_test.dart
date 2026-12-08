import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/server/portal_contract_probe.dart';

void main() {
  group('وصف عقد البوابة المنقّى', () {
    test('يحفظ أسماء الحقول والأنواع ولا يكشف أي قيمة', () {
      final shape = describePortalResponse({
        'self': {
          'id': 'PARTNER-SECRET-1',
          'name': 'اسم وكيل حقيقي',
          'phone': '07700000000',
          'active': true,
        },
        'wallet': {'balance': 123456.78},
        'roles': ['Contractor', 'Admin'],
        'note': null,
      });
      final text = jsonEncode(shape);
      expect(text, contains('self'));
      expect(text, contains('name'));
      expect(text, contains('wallet'));
      expect(text, isNot(contains('PARTNER-SECRET-1')));
      expect(text, isNot(contains('اسم وكيل حقيقي')));
      expect(text, isNot(contains('07700000000')));
      expect(text, isNot(contains('123456')));
      expect(text, isNot(contains('Contractor')));

      final self = ((shape['keys'] as Map)['self'] as Map);
      final keys = (self['keys'] as Map);
      expect((keys['active']), 'bool');
      expect((keys['id'] as Map)['type'], 'string');
      expect((keys['id'] as Map)['empty'], isFalse);
      expect((shape['keys'] as Map)['note'], 'null');
    });

    test('القوائم تُوصف بالطول وأول عنصر فقط', () {
      final shape = describePortalResponse({
        'items': [
          {'id': 'x', 'secret': 'y'},
          {'other': 1},
        ],
      });
      final items = (shape['keys'] as Map)['items'] as Map;
      expect(items['type'], 'list');
      expect(items['length'], 2);
      expect((items['first'] as Map)['type'], 'object');
    });

    test('العمق المحدود يقطع بلا قيمة', () {
      Object? deep = 'سرّ';
      for (var i = 0; i < 10; i++) {
        deep = {'level': deep};
      }
      final text = jsonEncode(describePortalResponse(deep, maxDepth: 2));
      expect(text, contains('truncated'));
      expect(text, isNot(contains('سرّ')));
    });

    test('الجذر غير الكائن يُوصف كنوع', () {
      expect(describePortalResponse('secret')['type'], 'string');
      expect(describePortalResponse([1, 2])['type'], 'list');
    });
  });
}
