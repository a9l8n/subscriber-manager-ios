// اتصال قاعدة البيانات العلائقية الجديدة (Data Architecture 2.0).
//
// قواعد ثابتة:
// - ملف منفصل تماماً عن قاعدة التطبيق القديمة `agent_portal_manager.db`.
// - لا يُلمس الملف القديم ولا يُفتح من هنا إطلاقاً.
// - الإعدادات (WAL/foreign_keys/synchronous/busy_timeout) تُطبَّق على كل اتصال
//   وتُتحقَّق عبر [pragmas] قبل الاعتماد عليها.
import 'dart:io';

import 'package:sqflite/sqflite.dart';

import '../backup/startup_recovery.dart';
import '../crypto/database_cipher.dart';
import 'database_scheduler.dart';
import 'restore_coordinator.dart';

/// إعدادات SQLite الفعلية لاتصال واحد، كما تعيدها القاعدة نفسها.
class DbPragmas {
  final String journalMode;
  final int foreignKeys;
  final int synchronous; // 2 = FULL
  final int busyTimeout; // بالميلي ثانية
  final int schemaVersion; // PRAGMA user_version

  const DbPragmas({
    required this.journalMode,
    required this.foreignKeys,
    required this.synchronous,
    required this.busyTimeout,
    required this.schemaVersion,
  });

  bool get isWal => journalMode.toLowerCase() == 'wal';
  bool get isForeignKeysOn => foreignKeys == 1;
  bool get isSynchronousFull => synchronous == 2;
  bool get isBusyTimeoutConfigured => busyTimeout > 0;

  /// يرمي خطأً صريحاً إذا لم تُطبَّق الإعدادات المطلوبة على هذه المنصة.
  void verify({bool requireWal = true}) {
    final problems = <String>[
      if (requireWal && !isWal) 'journal_mode=$journalMode وليس wal',
      if (!isForeignKeysOn) 'foreign_keys=$foreignKeys وليس 1',
      if (!isSynchronousFull) 'synchronous=$synchronous وليس FULL(2)',
      if (!isBusyTimeoutConfigured) 'busy_timeout=$busyTimeout',
    ];
    if (problems.isNotEmpty) {
      throw StateError(
          'إعدادات قاعدة البيانات غير مكتملة: ${problems.join(' · ')}');
    }
  }

  @override
  String toString() =>
      'DbPragmas(journal=$journalMode, fk=$foreignKeys, sync=$synchronous, '
      'busy=$busyTimeout, schema=$schemaVersion)';
}

/// غلاف اتصال واحد بقاعدة البيانات الجديدة.
///
/// كل محرك Flutter (واجهة/خلفية) يفتح اتصاله الخاص؛ التزامن تديره SQLite
/// (WAL + معاملات قصيرة + busy_timeout)، لا حالة مشتركة في الذاكرة.
class WakeelDatabase {
  WakeelDatabase._(this.db, this.path);

  /// اسم الملف الجديد. لا يُغيّر اسم ملف التطبيق القديم أبداً.
  static const String fileName = 'wakeel_data_v2.db';

  /// مهلة انتظار قفل الكتابة. قصيرة بما يكفي لعدم تجميد الواجهة.
  static const int busyTimeoutMs = 5000;

  final Database db;
  final String path;

  static Future<String> defaultPath() async {
    final dir = await getDatabasesPath();
    return '$dir${Platform.pathSeparator}$fileName';
  }

  /// يفتح (أو ينشئ) قاعدة البيانات الجديدة ويطبّق إعدادات الأمان.
  /// لا يشغّل أي ترحيل؛ الترحيل مسؤولية [MigrationRunner] صراحة.
  ///
  /// قبل الفتح يُشغَّل استرداد بدء التشغيل إن وُجدت آثار استعادة/تنظيف: قاعدة
  /// غير مستقرة لا تُفتح للاستخدام العادي. على مسار نظيف لا يفعل شيئاً.
  static Future<WakeelDatabase> open({
    String? path,
    bool recoverBeforeOpen = true,
    String? restoreStagingPath,
    String currentAgentId = '',
  }) async {
    final dbPath = path ?? await defaultPath();
    if (recoverBeforeOpen) {
      await DatabaseStartupRecovery.runIfNeeded(
        targetPath: dbPath,
        stagingPath:
            restoreStagingPath ?? DatabaseStartupRecovery.stagingPathFor(dbPath),
        currentAgentId: currentAgentId,
      );
    }
    // قفل مشترك عبر العزل والعمليات: يمنع فتح اتصال أثناء استعادة حصرية.
    await RestoreCoordinator.acquireShared(dbPath);
    try {
      final db = await openDatabase(dbPath, onConfigure: configure);
      DatabaseScheduler.register(db);
      return WakeelDatabase._(db, dbPath);
    } catch (_) {
      await RestoreCoordinator.releaseShared(dbPath);
      rethrow;
    }
  }

  /// نفس [open] لكن عبر محرك تشفير يثبت التشفير قبل الفتح (قاعدة السيرفر).
  /// لا يوجد رجوع إلى فتح نصي: أي فشل يُرمى كما هو.
  static Future<WakeelDatabase> openEncrypted({
    required String path,
    required DatabaseCipher cipher,
    required List<int> key,
  }) async {
    await DatabaseStartupRecovery.runIfNeeded(targetPath: path);
    await RestoreCoordinator.acquireShared(path);
    try {
      final db = await cipher.openEncrypted(path, key: key);
      DatabaseScheduler.register(db);
      return WakeelDatabase._(db, path);
    } catch (_) {
      await RestoreCoordinator.releaseShared(path);
      rethrow;
    }
  }

  /// تُطبَّق على كل اتصال (بما فيه اتصالات الاختبار المستقلة).
  static Future<void> configure(Database db) async {
    // WAL: قراءات متعددة مع كاتب واحد (ضروري لمحركين في نفس الوقت).
    await db.rawQuery('PRAGMA journal_mode = WAL');
    await db.execute('PRAGMA foreign_keys = ON');
    await db.execute('PRAGMA synchronous = FULL');
    // لا ملفات SQLite مؤقتة على القرص: قد تحوي بيانات نصية غير مشفّرة.
    await db.execute('PRAGMA temp_store = MEMORY');
    await db.rawQuery('PRAGMA busy_timeout = $busyTimeoutMs');
  }

  Future<DbPragmas> pragmas() async {
    Future<Object?> single(String sql) async {
      final rows = await db.rawQuery(sql);
      return rows.isEmpty ? null : rows.first.values.first;
    }

    final version = await single('PRAGMA user_version');
    return DbPragmas(
      journalMode: '${await single('PRAGMA journal_mode')}',
      foreignKeys:
          ((await single('PRAGMA foreign_keys')) as num?)?.toInt() ?? 0,
      synchronous: ((await single('PRAGMA synchronous')) as num?)?.toInt() ?? 0,
      busyTimeout:
          ((await single('PRAGMA busy_timeout')) as num?)?.toInt() ?? 0,
      schemaVersion: (version as num?)?.toInt() ?? 0,
    );
  }

  Future<void> close() async {
    DatabaseScheduler.unregister(db);
    await db.close();
    await RestoreCoordinator.releaseShared(path);
  }
}
