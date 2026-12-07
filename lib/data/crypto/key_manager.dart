import 'dart:convert';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// المفتاح غير موجود: يُرفض الفتح ولا تُحذف القاعدة ولا تُعاد إنشاؤها.
class DatabaseKeyUnavailable implements Exception {
  final String message;
  const DatabaseKeyUnavailable(this.message);
  @override
  String toString() => 'DatabaseKeyUnavailable($message)';
}

class DatabaseKeyFormatException implements Exception {
  final String message;
  const DatabaseKeyFormatException(this.message);
  @override
  String toString() => 'DatabaseKeyFormatException($message)';
}

/// تخزين مفتاح القاعدة في حماية المنصة (Keychain/Keystore/DPAPI).
abstract class KeyManager {
  Future<List<int>?> readKey();
  Future<void> writeKey(List<int> key);
  Future<void> deleteKey();
}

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

/// توليد وإدارة مفتاح القاعدة (منفصل تماماً عن مفتاح النسخ الاحتياطي).
class DatabaseKeyService {
  DatabaseKeyService(this._manager, {Random? random})
      : _random = random ?? Random.secure();

  static const int keyLength = 32; // 256 بت
  final KeyManager _manager;
  final Random _random;

  /// مفتاح جديد عشوائي آمن تشفيرياً.
  List<int> generateKey() =>
      List<int>.generate(keyLength, (_) => _random.nextInt(256));

  /// للتهيئة الأولى فقط: يقرأ الموجود أو يولّد ويحفظ.
  Future<List<int>> loadOrCreateKey() async {
    final existing = await _manager.readKey();
    if (existing != null) return _validate(existing);
    final key = generateKey();
    await _manager.writeKey(key);
    return key;
  }

  /// لفتح قاعدة موجودة: لا يولّد مفتاحاً بديلاً ولا يحذف أي شيء عند الفشل.
  Future<List<int>> requireExistingKey() async {
    final existing = await _manager.readKey();
    if (existing == null) {
      throw const DatabaseKeyUnavailable(
          'مفتاح تشفير القاعدة غير موجود على هذا الجهاز؛ لا تُحذف القاعدة ولا يُعاد إنشاؤها');
    }
    return _validate(existing);
  }

  List<int> _validate(List<int> key) {
    if (key.length != keyLength) {
      throw DatabaseKeyFormatException(
          'طول المفتاح ${key.length} بايت وليس $keyLength');
    }
    return key;
  }

  static String hex(List<int> key) =>
      key.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}
