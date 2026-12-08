import 'dart:math';

// عقود مفاتيح القاعدة النقية (بلا Flutter): يستخدمها محرك النسخ والاستعادة
// والتشفير في التطبيق والسيرفر المركزي وأدوات سطر الأوامر. التخزين الحقيقي
// (Secure Storage) يبقى في key_manager.dart على جهة المنصة فقط.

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

/// مصدر مفتاح القاعدة. التنفيذ الحقيقي محمي بالمنصة، والاختبارات تستخدم
/// تنفيذاً في الذاكرة.
abstract class KeyManager {
  Future<List<int>?> readKey();
  Future<void> writeKey(List<int> key);
  Future<void> deleteKey();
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
