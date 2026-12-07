import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/crypto/key_manager.dart';

void main() {
  test('توليد المفتاح: 32 بايت عشوائية مختلفة كل مرة', () {
    final service = DatabaseKeyService(MemoryKeyManager());
    final a = service.generateKey();
    final b = service.generateKey();
    expect(a, hasLength(32));
    expect(b, hasLength(32));
    expect(a, isNot(equals(b)));
    expect(DatabaseKeyService.hex(a), hasLength(64));
  });

  test('loadOrCreateKey يحفظ ويسترجع نفس المفتاح', () async {
    final manager = MemoryKeyManager();
    final service = DatabaseKeyService(manager);
    final first = await service.loadOrCreateKey();
    final second = await service.loadOrCreateKey();
    expect(second, first);
  });

  test('requireExistingKey لا يولّد ولا يحذف شيئاً عند الغياب', () async {
    final manager = MemoryKeyManager();
    final service = DatabaseKeyService(manager);
    await expectLater(
        service.requireExistingKey(), throwsA(isA<DatabaseKeyUnavailable>()));
    expect(manager.key, isNull);
  });

  test('مفتاح بطول خاطئ يُرفض', () async {
    final service = DatabaseKeyService(MemoryKeyManager([1, 2, 3]));
    await expectLater(service.requireExistingKey(),
        throwsA(isA<DatabaseKeyFormatException>()));
  });

  test('حذف المفتاح صريح فقط', () async {
    final manager = MemoryKeyManager();
    final service = DatabaseKeyService(manager);
    await service.loadOrCreateKey();
    expect(manager.key, isNotNull);
    await manager.deleteKey();
    expect(manager.key, isNull);
  });
}
