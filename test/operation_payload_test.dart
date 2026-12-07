import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/operations/operation_payload.dart';

void main() {
  test('التمثيل القانوني مستقل عن ترتيب المفاتيح', () {
    final a = OperationPayload.canonicalJson({
      'kind': 'payment',
      'amount': 1000,
      'meta': {'b': 2, 'a': 1},
    });
    final b = OperationPayload.canonicalJson({
      'meta': {'a': 1, 'b': 2},
      'amount': 1000,
      'kind': 'payment',
    });
    expect(a, b);
  });

  test('null يعادل الغياب و1000 يعادل 1000.0', () {
    expect(OperationPayload.canonicalJson({'a': 1, 'b': null}),
        OperationPayload.canonicalJson({'a': 1.0}));
  });

  test('البصمة حتمية وتتغيّر عند اختلاف جوهري', () async {
    final h1 = await OperationPayload.hash({'amount': 1000, 'kind': 'income'});
    final h2 = await OperationPayload.hash({'kind': 'income', 'amount': 1000.0});
    final h3 = await OperationPayload.hash({'amount': 1001, 'kind': 'income'});
    expect(h1, h2);
    expect(h1, isNot(h3));
    expect(h1, hasLength(64));
  });

  test('يرفض الأنواع غير المدعومة بدل تحويلها ضمنياً', () {
    expect(() => OperationPayload.canonicalize({'at': DateTime(2026)}),
        throwsArgumentError);
    expect(() => OperationPayload.canonicalize({'tags': {'a', 'b'}}),
        throwsArgumentError);
    expect(() => OperationPayload.canonicalize({1: 'x'}), throwsArgumentError);
  });

  test('أنواع مختلفة لا تتطابق', () {
    expect(OperationPayload.canonicalJson({'a': 1}),
        isNot(OperationPayload.canonicalJson({'a': '1'})));
    expect(OperationPayload.canonicalJson({'a': true}),
        isNot(OperationPayload.canonicalJson({'a': 1})));
    expect(OperationPayload.canonicalJson({'a': [1, 2]}),
        isNot(OperationPayload.canonicalJson({'a': [2, 1]})));
  });

  test('كشف التعارض الدلالي يميّز الأثر المالي عن الوصف', () {
    expect(
      OperationPayload.sameFinancialEffect(
        {'kind': 'payment', 'subjectId': 'S1', 'amount': 1000, 'note': 'أ'},
        {'kind': 'payment', 'subjectId': 'S1', 'amount': 1000, 'note': 'ب'},
      ),
      isTrue,
    );
    expect(
      OperationPayload.sameFinancialEffect(
        {'kind': 'payment', 'subjectId': 'S1', 'amount': 1000},
        {'kind': 'payment', 'subjectId': 'S1', 'amount': 1001},
      ),
      isFalse,
    );
  });
}
