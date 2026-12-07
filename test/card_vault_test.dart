import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/card_vault.dart';

void main() {
  test('SavedCard json round-trip never carries a CVV field', () {
    const c = SavedCard('4111111111111111', '12', '29', 'A B');
    final j = c.toJson();
    expect(j.keys.toSet(), {'n', 'm', 'y', 'h'});
    final back = SavedCard.fromJson(j)!;
    expect(back.number, c.number);
    expect(back.id, '1111' '12' '29');
    expect(back.last4, '1111');
  });
  test('fromJson rejects malformed data', () {
    expect(SavedCard.fromJson({'n': '123', 'm': '12', 'y': '29'}), isNull);
    expect(SavedCard.fromJson('x'), isNull);
  });
}
