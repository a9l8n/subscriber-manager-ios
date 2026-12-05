import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakeel_app/screens/desktop/subscriber_columns.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('column preferences retain ordering, visibility and width', () async {
    SharedPreferences.setMockInitialValues({});
    final layout = SubscriberColumnLayout(
      [
        SubscriberColumn.rx,
        ...SubscriberColumn.values
            .where((column) => column != SubscriberColumn.rx),
      ],
      {SubscriberColumn.phone},
      {SubscriberColumn.rx: 11},
    );

    expect(await layout.save(), isTrue);
    final restored = await SubscriberColumnLayout.load();
    expect(restored.visible.first, SubscriberColumn.rx);
    expect(restored.visible, isNot(contains(SubscriberColumn.phone)));
    expect(restored.weightOf(SubscriberColumn.rx), 11);
  });
}
