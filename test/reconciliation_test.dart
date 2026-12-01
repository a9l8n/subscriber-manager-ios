import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/reconciliation.dart';

void main() {
  test('changed يعتمد على الفرق قبل/بعد', () {
    const same = ReconRow(kind: 'customer', id: '1', name: 'أ', before: 5, after: 5, reason: 'r', at: '');
    const diff = ReconRow(kind: 'customer', id: '1', name: 'أ', before: 5, after: 7, reason: 'r', at: '');
    const unk = ReconRow(kind: 'overlap', id: '1', name: 'أ', before: null, after: 7, reason: 'r', at: '');
    expect(same.changed, isFalse);
    expect(diff.changed, isTrue);
    expect(unk.changed, isFalse);
  });
  test('يقرأ صيغة 3.12.1 القديمة (adjust)', () {
    final r = ReconRow.fromJson({'kind': 'customer', 'id': '9', 'name': 'ب', 'adjust': 1200});
    expect(r.after, 1200);
    expect(r.before, isNull);
    expect(r.reason, isNotEmpty);
  });
  test('CSV: BOM، هروب الفواصل والاقتباس', () {
    final csv = reconciliationCsv([
      const ReconRow(kind: 'customer', id: '1', name: 'a,"b"', before: 1, after: 2, reason: 'x', at: 't'),
    ]);
    expect(csv.startsWith('\u{FEFF}'), isTrue);
    expect(csv, contains('"a,""b"""'));
    expect(csv.trim().split('\n').length, 2);
  });
}
