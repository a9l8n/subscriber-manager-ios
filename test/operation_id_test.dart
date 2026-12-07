import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/operations/operation_id.dart';

void main() {
  test('المعرّفات الجديدة فريدة وبصيغة مميزة عن القديم', () {
    final ids = {for (var i = 0; i < 1000; i++) OperationId.generate()};
    expect(ids.length, 1000);
    for (final id in ids) {
      expect(id, startsWith(OperationId.newPrefix));
      expect(OperationId.isNewStyle(id), isTrue);
    }
    expect(OperationId.isNewStyle('1234567890'), isFalse);
    expect(OperationId.isNewStyle(''), isFalse);
  });

  test('توليد ثابت مع نفس البذرة والوقت', () {
    final now = DateTime.utc(2026, 1, 1, 12);
    expect(OperationId.generate(now: now, random: Random(7)),
        OperationId.generate(now: now, random: Random(7)));
    expect(OperationId.generate(now: now, random: Random(7)),
        isNot(OperationId.generate(now: now, random: Random(8))));
  });

  test('هوية السجل المستورد تُحفظ ولا تُعاد تسميتها', () {
    expect(OperationId.identityOf({'opId': 'legacy-7', 'id': 'T1'}),
        'op:legacy-7');
    expect(OperationId.identityOf({'id': 'T1'}), 'id:T1');
    expect(OperationId.identityOf({'type': 'income', 'amount': 1000}),
        startsWith('content:'));
  });

  test('بصمة المحتوى مستقلة عن ترتيب المفاتيح وتتغير عند تغير المبلغ', () {
    final a = OperationId.payloadFingerprint(
        {'type': 'income', 'amount': 1000, 'customerId': 'C1'});
    final b = OperationId.payloadFingerprint(
        {'customerId': 'C1', 'amount': 1000, 'type': 'income'});
    final c = OperationId.payloadFingerprint(
        {'type': 'income', 'amount': 1001, 'customerId': 'C1'});
    expect(a, b);
    expect(a, isNot(c));
  });

  test('معرّف جديد لا يطابق هوية سجل قديم رقمي', () {
    final generated = OperationId.generate();
    expect(OperationId.identityOf({'id': generated}),
        isNot(OperationId.identityOf({'id': '1234567890'})));
  });

  test('توافق الهوية بين السجلات التاريخية والجديدة', () {
    const historicalIds = ['12345', 'T1', 'op-legacy-7'];
    final generated = {for (var i = 0; i < 500; i++) OperationId.generate()};
    for (final legacy in historicalIds) {
      expect(generated.contains(legacy), isFalse);
    }
    // opId يغلب id، ونفس opId يعطي نفس الهوية مهما اختلف الصف.
    expect(OperationId.identityOf({'opId': '12345', 'id': 'T1'}), 'op:12345');
    expect(OperationId.identityOf({'opId': '12345', 'id': 'T2'}), 'op:12345');
    expect(OperationId.identityOf({'id': 'T1'}), 'id:T1');
    // id يشبه opId لكنهما ليسا نفس الهوية.
    expect(OperationId.identityOf({'opId': '12345'}),
        isNot(OperationId.identityOf({'id': '12345'})));
  });
}
