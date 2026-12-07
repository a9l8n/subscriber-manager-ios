import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/schema/field_ownership.dart';

/// الحقول التي يقرأها المحرك فعلياً من الحركة (FinanceEngine/FinanceMerge).
const _engineTransactionKeys = {
  'id',
  'opId',
  'type',
  'amount',
  'customerId',
  'subId',
  'createdAt',
  'date',
  'timestamp',
  'operationDate',
  'time',
  'description',
  'note',
  'customerName',
  'category',
  'archiveCycleId',
  'archiveSubject',
  'rebateMonth',
  'fundingAccount',
  'priorDebtPayment',
  'removed',
  'workKind',
  'workRef',
  'workMonth',
  'salePrice',
  'capitalPart',
  'workExpenseCategory',
  'workSubscriber',
  'itemName',
};

void main() {
  test('بيان الملكية بلا تعارض أو حقل بلا مالك', () {
    expect(FieldOwnership.validate(), isEmpty);
  });

  test('raw_json للتدقيق فقط ولا يقرأه المحرك', () {
    final raw = FieldOwnership.entries.where((e) => e.owner.contains('raw_json'));
    expect(raw, isNotEmpty);
    for (final entry in raw) {
      if (entry.kind == OwnerKind.immutablePassthrough) continue;
      expect(entry.engineReads, isFalse, reason: entry.key);
    }
  });

  test('كل حقل يقرأه المحرك من الحركة له مالك واحد', () {
    for (final key in _engineTransactionKeys) {
      final owner = FieldOwnership.ownerOf('transaction', key);
      expect(owner, isNotNull, reason: 'حقل بلا مالك: $key');
    }
  });

  test('لا يمكن أن يكون raw_json مالكاً لعرض عادي', () {
    for (final entry in FieldOwnership.entries) {
      if (entry.kind == OwnerKind.auditOnly) continue;
      if (entry.kind == OwnerKind.immutablePassthrough) {
        expect(entry.owner, startsWith('raw_json#'));
        continue;
      }
      expect(entry.owner, isNot(startsWith('raw_json')));
    }
  });
}
