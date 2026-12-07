import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/adapters/legacy_passthrough.dart';

void main() {
  const raw = '{"createdAt":"2026-01-01T00:00:00Z","note":null,"amount":1000}';

  test('الحقل المصرّح يُقرأ كما هو بما فيه null', () {
    final out = LegacyPassthrough.readAll(raw,
        entity: 'transaction', fields: ['createdAt', 'note']);
    expect(out, {'createdAt': '2026-01-01T00:00:00Z', 'note': null});
  });

  test('الحقل غير المصرّح يُرفض', () {
    expect(
      () => LegacyPassthrough.readAll(raw,
          entity: 'transaction', fields: ['amount']),
      throwsStateError,
    );
  });

  test('حقل مُعلن كعمود لا يُقرأ من raw_json', () {
    expect(
      () => LegacyPassthrough.readAll(raw, entity: 'subscriber', fields: ['id']),
      throwsStateError,
    );
  });

  test('raw_json التالف يرجع فارغاً بلا انفجار', () {
    expect(
      LegacyPassthrough.readAll('not json',
          entity: 'transaction', fields: ['createdAt']),
      isEmpty,
    );
  });
}
