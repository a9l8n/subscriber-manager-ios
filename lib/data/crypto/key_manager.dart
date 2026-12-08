import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'key_contract.dart';

export 'key_contract.dart';

/// التخزين الحقيقي عبر flutter_secure_storage:
/// - Windows: DPAPI، Android: Keystore، iOS: Keychain.
/// المفتاح يُحفظ base64 فقط، ولا يدخل الإعدادات ولا النسخ ولا السجلات.
class SecureStorageKeyManager implements KeyManager {
  const SecureStorageKeyManager({
    FlutterSecureStorage storage = const FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.first_unlock_this_device,
        synchronizable: false,
      ),
    ),
    this.keyName = defaultKeyName,
  }) : _storage = storage;

  static const String defaultKeyName = 'wakeelDbEncryptionKeyV1';
  final FlutterSecureStorage _storage;
  final String keyName;

  @override
  Future<List<int>?> readKey() async {
    final value = await _storage.read(key: keyName);
    if (value == null || value.isEmpty) return null;
    try {
      return base64Decode(value);
    } catch (_) {
      throw const DatabaseKeyFormatException('المفتاح المحفوظ ليس base64 صالحاً');
    }
  }

  @override
  Future<void> writeKey(List<int> key) =>
      _storage.write(key: keyName, value: base64Encode(key));

  @override
  Future<void> deleteKey() => _storage.delete(key: keyName);
}

/// للاختبارات فقط: ليس تخزيناً محمياً، ويُستعمل فقط لاختبار منطق الخدمة.
class MemoryKeyManager implements KeyManager {
  MemoryKeyManager([List<int>? initial]) : key = initial;
  List<int>? key;

  @override
  Future<List<int>?> readKey() async => key == null ? null : List<int>.from(key!);

  @override
  Future<void> writeKey(List<int> value) async => key = List<int>.from(value);

  @override
  Future<void> deleteKey() async => key = null;
}
