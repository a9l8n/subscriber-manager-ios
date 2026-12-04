import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/finance/owner_ledger.dart';
import 'package:wakeel_app/services/finance/owner_reconciliation.dart';

void main() {
  test('reference assets and owner balance apply each amount once', () {
    final actual = readBoxAmounts(
        {'cash': 736000, 'master': 140000, 'zain': 0, 'portal': 19000});
    final owner = OwnerLedger.summarize([
      {'kind': 'capitalIn', 'amount': 1360000},
      {'kind': 'rebateShare', 'amount': 217000},
    ]);
    expect(confirmedLiquidAssets(actual), 876000);
    final assets = confirmedAssets(actual, 630000)!;
    expect(assets, 1525000);
    expect(owner.totalDue, 1577000);
    expect(assets - owner.totalDue, -52000);
    expect(
        confirmedAssets(
            readBoxAmounts({'cash': 736000, 'master': 140000, 'portal': 19000}),
            630000),
        isNull);
  });

  test(
      'opening boundary includes an exact match and excludes earlier movements',
      () {
    final expected = expectedBoxAmounts(
      from: DateTime.utc(2026, 11, 18, 12, 30),
      openings: {BoxAccount.cash: 0, BoxAccount.electronic: 0},
      ownerEntries: [
        {
          'kind': 'capitalIn',
          'amount': 40000,
          'effectiveAt': '2026-11-18T12:29:59'
        },
        {
          'kind': 'capitalIn',
          'amount': 100000,
          'effectiveAt': '2026-11-18T12:30:00'
        },
        {
          'kind': 'cashToElectronic',
          'amount': 2500,
          'effectiveAt': '2026-11-18T12:31:00'
        },
      ],
      transactions: [],
    );
    expect(expected, {BoxAccount.cash: 97500, BoxAccount.electronic: 2500});
  });
  test(
      'legacy owner entry on a split opening day keeps cash expectation unknown',
      () {
    final expected = expectedBoxAmounts(
      from: DateTime.utc(2026, 11, 18, 12, 30),
      openings: {BoxAccount.cash: 1000, BoxAccount.electronic: 2000},
      ownerEntries: [
        {'kind': 'capitalIn', 'amount': 1000, 'date': '2026-11-18'}
      ],
      transactions: [],
    );
    expect(expected, {BoxAccount.electronic: 2000});
  });
  test(
      'partial comparison exposes measured assets while leaving total unconfirmed',
      () {
    final actual = readBoxAmounts({'cash': 736000, 'portal': 19000});
    expect(confirmedAssets(actual, 630000), isNull);
    expect(assetsBeforeElectronicBalance(actual, 630000), 1385000);
    expect(
        assetsBeforeElectronicBalance(
            {...actual, BoxAccount.electronic: 0}, 630000),
        isNull);
  });
}
