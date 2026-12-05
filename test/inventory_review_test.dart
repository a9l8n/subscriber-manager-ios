import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/finance/finance_engine.dart';
import 'package:wakeel_app/services/finance/inventory_review.dart';
import 'package:wakeel_app/services/finance/smart_workflow.dart';

void main() {
  test(
      'compares at the saved count and treats later movement as timing evidence',
      () {
    final match = <String, dynamic>{
      'at': '2026-12-05T10:00:00Z',
      'actual': {'cash': 35000, 'electronic': 0},
      'expected': {'cash': 40000, 'electronic': 0},
    };
    final rows = [
      for (final (id, at, type, amount) in [
        ('p1', '09:00:00', 'portal_funding', 30000),
        ('p2', '09:01:00', 'portal_funding', 30000),
        ('e1', '09:03:00', 'expense', 2000),
        ('e2', '10:03:00', 'expense', 9000),
      ])
        {
          'id': id,
          'type': type,
          'amount': amount,
          'fundingAccount': 'cash',
          'createdAt': '2026-12-05T${at}Z',
        },
    ];
    final engine = FinanceEngine.build(transactions: rows, history: []);
    final review = InventoryReview.build(
        match: match, finance: engine, workflow: SmartWorkflow(rows));
    expect(review.variance, -5000);
    expect(
        review.clues,
        containsAll([
          InventoryClue.timing,
          InventoryClue.portalFunding,
          InventoryClue.expenses,
          InventoryClue.possibleDuplicate,
          InventoryClue.unexplainedShortfall,
        ]));
    expect(rows, hasLength(4));
    expect(
        InventoryReview.build(match: {
          ...match,
          'actual': {'cash': 35000},
        }, finance: engine, workflow: SmartWorkflow(rows))
            .variance,
        isNull);
  });
}
