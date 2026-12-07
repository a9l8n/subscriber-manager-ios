import 'dart:async';

import 'package:sqflite/sqflite.dart';

import 'async_mutex.dart';
import 'restore_coordinator.dart';

/// استخدام متداخل غير آمن (معاملة داخل معاملة أو عمليتان على نفس الاتصال).
class NestedDatabaseUseException implements Exception {
  final String message;
  const NestedDatabaseUseException(this.message);
  @override
  String toString() => 'NestedDatabaseUseException($message)';
}

/// جدولة الوصول إلى SQLite:
///
/// 1. **ملكية الاتصال:** قفل واحد لكل اتصال `Database`، فلا تتقاطع عمليتان
///    على نفس الاتصال أبداً (قراءة/كتابة/جلسة).
/// 2. **قفل الكاتب على مستوى الملف:** معاملة كتابة واحدة فقط في نفس العزل
///    لكل ملف قاعدة. المنتظر يقف في طابور Dart، فلا يمنع COMMIT المعاملة النشطة
///    (سبب `database is locked` الموثّق سابقاً).
/// 3. **كشف التداخل:** معاملة داخل معاملة، أو استخدام نفس الاتصال من داخل
///    معاملته، يرمي فوراً بدل الجمود.
///
/// الأقفال لكل عزل: العزل الثاني له أقفاله، والتنسيق بينهما يبقى عبر SQLite
/// (WAL + busy_timeout + معاملات قصيرة).
class DatabaseScheduler {
  DatabaseScheduler._();

  static final Expando<AsyncMutex> _connectionLocks =
      Expando<AsyncMutex>('wakeel.connection');
  static final Map<String, AsyncMutex> _writeLocks = {};

  /// الاتصالات المفتوحة المعروفة في هذا العزل (للتنسيق قبل استبدال ملف).
  /// لا يرى اتصالات العزل الآخر: التنسيق بين المحركات يبقى مانعاً.
  static final Map<String, Set<Database>> _openConnections = {};

  static void register(Database db) =>
      (_openConnections[db.path] ??= {}).add(db);

  static void unregister(Database db) {
    final set = _openConnections[db.path];
    if (set == null) return;
    set.remove(db);
    if (set.isEmpty) _openConnections.remove(db.path);
  }

  static int activeConnections(String path) =>
      _openConnections[path]?.length ?? 0;

  /// يمنح وصولاً حصرياً لملف قاعدة:
  /// - لا اتصالات مسجّلة في هذا العزل،
  /// - ولا اتصال في عزل/عملية أخرى (قفل ملف نظامي مشترك/حصري)،
  /// - ولا كاتب آخر في العزل.
  ///
  /// عند تعذّر إثبات الحصرية خلال [lockTimeout] يفشل مغلقاً بلا أي تعديل.
  static Future<T> exclusive<T>(
    String path,
    Future<T> Function() action, {
    Duration lockTimeout = const Duration(seconds: 10),
  }) {
    return _writeLock(path).run(() async {
      final active = activeConnections(path);
      if (active > 0) {
        throw StateError(
            'يوجد $active اتصال قاعدة نشط على $path؛ أغلقها قبل الاستبدال');
      }
      final lock = await RestoreCoordinator.acquireExclusive(path,
          timeout: lockTimeout);
      try {
        return await action();
      } finally {
        await lock.release();
      }
    });
  }

  static final Object _connectionZoneKey = Object();
  static final Object _writeZoneKey = Object();

  static AsyncMutex _connectionLock(Database db) =>
      _connectionLocks[db] ??= AsyncMutex();

  static AsyncMutex _writeLock(String path) =>
      _writeLocks.putIfAbsent(path, AsyncMutex.new);

  /// يضمن أن [action] هي الوحيدة على هذا الاتصال طوال تنفيذها.
  static Future<T> onConnection<T>(Database db, Future<T> Function() action) {
    if (Zone.current[_connectionZoneKey] != null) {
      throw const NestedDatabaseUseException(
          'استخدام متداخل لنفس اتصال قاعدة البيانات');
    }
    return _connectionLock(db).run(
      () => runZoned(action, zoneValues: {_connectionZoneKey: db}),
    );
  }

  /// يضمن كاتباً واحداً لكل ملف قاعدة داخل العزل، ثم معاملة الاتصال.
  static Future<T> writeTransaction<T>(
      Database db, Future<T> Function() action) {
    if (Zone.current[_writeZoneKey] != null) {
      throw const NestedDatabaseUseException('معاملة قاعدة بيانات متداخلة');
    }
    return onConnection(db, () {
      final lock = _writeLock(db.path);
      return lock.run(
        () => runZoned(action, zoneValues: {_writeZoneKey: lock}),
      );
    });
  }
}
