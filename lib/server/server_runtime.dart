import 'dart:io';

import 'package:sqflite/sqflite.dart';

import '../data/backup/startup_recovery.dart';
import '../data/crypto/server_database_encryption.dart';
import '../data/db/database.dart';
import '../data/db/migration_catalog.dart';
import '../data/db/migration_runner.dart';
import 'agent_identity.dart';
import 'api_server.dart';
import 'clock.dart';
import 'role_control.dart';
import 'tls.dart';

/// سيرفر آخر يعمل بالفعل على نفس القاعدة (أو قفل الملف ممسوك).
class ServerAlreadyRunningException implements Exception {
  const ServerAlreadyRunningException(this.databasePath);

  final String databasePath;

  @override
  String toString() =>
      'ServerAlreadyRunningException: خادم مركزي يعمل بالفعل على $databasePath';
}

/// لقطة صحة السيرفر — بلا أسرار وبلا مسار القاعدة.
class ServerHealth {
  const ServerHealth({
    required this.running,
    required this.apiVersion,
    required this.schemaVersion,
    required this.port,
    required this.at,
  });

  final bool running;
  final int apiVersion;
  final int schemaVersion;
  final int port;
  final DateTime at;

  Map<String, Object?> toJson() => {
        'running': running,
        'apiVersion': apiVersion,
        'schemaVersion': schemaVersion,
        'port': port,
        'time': isoStamp(at),
      };
}

/// دورة حياة السيرفر المركزي داخل حاسبة المحل:
///
/// 1. بوابة استرداد قبل الفتح (fail-closed).
/// 2. قفل ملف نظامي حصري يمنع سيرفرين على نفس القاعدة (منع Split Brain الأولى).
/// 3. فتح القاعدة وتطبيق الترحيلات.
/// 4. تشغيل الـAPI.
///
/// الإيقاف بالترتيب المعاكس: إيقاف الـAPI ثم القاعدة ثم القفل. لا يُحذف ملف
/// القفل (حذفه يفتح ثغرة سباق)؛ هو مجرد علامة يحرسها نظام التشغيل.
class MilanoServerRuntime {
  MilanoServerRuntime._({
    required WakeelDatabase db,
    required MilanoApiServer api,
    required RandomAccessFile lock,
    required String canonicalPath,
    required Clock clock,
  })  : _db = db,
        _api = api,
        _lock = lock,
        _canonicalPath = canonicalPath,
        _clock = clock;

  /// منفذ الـAPI المركزي الافتراضي (بوابة واتساب تستخدم 8765).
  static const int defaultPort = 4848;

  static final Set<String> _activePaths = {};

  final WakeelDatabase _db;
  final MilanoApiServer _api;
  RandomAccessFile? _lock;
  final String _canonicalPath;
  final Clock _clock;
  bool _running = true;

  bool get isRunning => _running;
  int get port => _api.port;
  Uri get baseUri => _api.baseUri;
  MilanoApiServer get api => _api;
  Database get database => _db.db;

  static String _canonical(String path) {
    final absolute = File(path).absolute.path;
    return Platform.isWindows ? absolute.toLowerCase() : absolute;
  }

  static Future<MilanoServerRuntime> start({
    required String databasePath,
    required PortalAuthenticator portalAuthenticator,
    InternetAddress? bindAddress,
    int port = defaultPort,
    Clock? clock,
    bool runStartupRecovery = true,
    ServerTlsConfig? tls,
    void Function(ApiAccessLog entry)? accessLogger,
    ExtraRoutesFactory? domainRoutes,
    String? serverRole,
    ServerDatabaseEncryption? encryption,
  }) async {
    final effectiveClock = clock ?? systemClock;
    final canonical = _canonical(databasePath);
    // حارس داخل العملية: لا نعتمد على قفل الملف وحده في نفس العملية.
    if (_activePaths.contains(canonical)) {
      throw ServerAlreadyRunningException(databasePath);
    }
    _activePaths.add(canonical);

    RandomAccessFile? lock;
    WakeelDatabase? db;
    MilanoApiServer? api;
    try {
      if (runStartupRecovery) {
        await DatabaseStartupRecovery.runIfNeeded(targetPath: databasePath);
      }
      lock = await File('$databasePath.server.lock').open(mode: FileMode.write);
      try {
        // exclusive = محاولة غير حاجزة: تفشل فوراً إن كان سيرفر آخر يمسكها.
        await lock.lock(FileLock.exclusive);
      } on FileSystemException {
        throw ServerAlreadyRunningException(databasePath);
      }

      // مدخلا الإنتاج يمرران التشفير دائماً؛ القاعدة النصية عندها تُرفض.
      db = encryption == null
          ? await WakeelDatabase.open(path: databasePath)
          : await encryption.open(databasePath);
      await MigrationRunner(db: db.db, migrations: kMigrations).run();

      // دور الحاسبة محفوظ في القاعدة نفسها: الاحتياطي لا يكتب، والتحويل
      // اليدوي المُسيَّج هو الطريق الوحيد للترقية.
      // الحارس يعمل دائماً: تشغيل بلا --role لا يتجاوز سياجاً محفوظاً.
      final roleController = ServerRoleController(
          db: db.db,
          instanceId: await ServerRoleController.machineIdFor(databasePath),
          now: effectiveClock);
      final roleState = await roleController.read();
      if (serverRole == 'backup' && roleState.role != 'backup') {
        await roleController.demoteToBackup(reason: 'تشغيل بدور احتياطي');
      }

      api = MilanoApiServer(
        db: db.db,
        portalAuthenticator: portalAuthenticator,
        bindAddress: bindAddress,
        port: port,
        clock: effectiveClock,
        securityContext: tls?.context,
        accessLogger: accessLogger,
        roleController: roleController,
        extraRoutes:
            domainRoutes?.call(db.db, effectiveClock) ?? const <ApiRoute>[],
      );
      await api.start();

      return MilanoServerRuntime._(
        db: db,
        api: api,
        lock: lock,
        canonicalPath: canonical,
        clock: effectiveClock,
      );
    } catch (_) {
      await api?.close();
      await db?.close();
      await lock?.close();
      _activePaths.remove(canonical);
      rethrow;
    }
  }

  Future<ServerHealth> health() async {
    if (!_running) {
      return ServerHealth(
        running: false,
        apiVersion: MilanoApiServer.apiVersion,
        schemaVersion: 0,
        port: 0,
        at: _clock(),
      );
    }
    final rows = await _db.db.rawQuery('PRAGMA user_version');
    return ServerHealth(
      running: true,
      apiVersion: MilanoApiServer.apiVersion,
      schemaVersion: (rows.first['user_version'] as num?)?.toInt() ?? 0,
      port: _api.port,
      at: _clock(),
    );
  }

  /// إيقاف آمن وقابل للتكرار. الطلبات الجارية تُكمل قبل إغلاق القاعدة.
  Future<void> stop() async {
    if (!_running) return;
    _running = false;
    await _api.close(force: false);
    await _db.close();
    final lock = _lock;
    _lock = null;
    await lock?.close();
    _activePaths.remove(_canonicalPath);
  }
}
