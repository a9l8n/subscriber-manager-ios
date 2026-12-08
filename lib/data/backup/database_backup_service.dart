import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:sqflite/sqflite.dart';

import '../crypto/database_cipher.dart';
import '../crypto/key_contract.dart';
import '../db/database_scheduler.dart';
import '../db/migration_catalog.dart';
import '../import/legacy_field_policy.dart';
import 'backup_format.dart';
import 'financial_integrity_fingerprint.dart';
import 'operation_history_fingerprint.dart';
import 'schema_fingerprint.dart';
import 'staging_cleanup_journal.dart';
import 'storage_operations.dart';

/// قاعدة تحوي حقولاً سرية: النسخ يُرفض ولا تُنشأ أي نسخة.
class BackupContainsSecretsException implements Exception {
  final List<String> findings;
  const BackupContainsSecretsException(this.findings);
  @override
  String toString() => 'BackupContainsSecretsException(${findings.join(', ')})';
}

class BackupContext {
  const BackupContext({
    required this.agentId,
    required this.deviceId,
    required this.appVersion,
  });
  final String agentId;
  final String deviceId;
  final String appVersion;
}

/// يلتقط نسخة متسقة من القاعدة العلائقية ويشفّرها بmanifest موثّق.
///
/// - الالتقاط مباشرة إلى حمولة SQLCipher داخل معاملة قراءة: نسخة واحدة
///   متماسكة، تشمل WAL الملتزم، ولا تُنتج صفوفاً نصف مكتوبة. لا يُنشأ أي
///   ملف قاعدة نصي وسيط (حتى لو كانت قاعدة المصدر نصية).
/// - الكتابة المتزامنة لا تنتج نسخة جزئية.
/// - الحمولة المؤقتة مشفّرة وتُحذف دائماً (نجاحاً أو فشلاً).
/// - لا يوجد مفتاح جهاز في النسخة: الاستعادة بعبارة المستخدم فقط.
class DatabaseBackupService {
  DatabaseBackupService({
    required this.db,
    required this.passphrase,
    required this.context,
    this.tempDirectory,
    this.cipher,
    this.databaseKey,
    this.storage = const IoStorageOperations(),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final Database db;
  final String passphrase;
  final BackupContext context;
  final Directory? tempDirectory;

  /// محرك SQLCipher للتحقق من الحمولة المشفّرة. لا يُستعمل أي مفتاح جهاز في
  /// مسار التصدير المباشر، ولا يدخل مفتاح الجهاز النسخة أبداً.
  final DatabaseCipher? cipher;
  final List<int>? databaseKey;
  final StorageOperations storage;
  final DateTime Function() _now;

  Future<BackupArtifact> create({void Function(String stage)? onStage}) async {
    if (passphrase.length < 12) {
      throw const BackupFormatException(
          'عبارة التشفير تحتاج 12 حرفاً على الأقل');
    }
    final findings = await _secretFindings(db);
    if (findings.isNotEmpty) {
      throw BackupContainsSecretsException(findings);
    }

    // الحمولة دائماً SQLCipher. غياب المحرك فشل مغلق، لا ملف نصي بديل.
    final engine = cipher ?? SqlCipherDatabaseCipher(factory: databaseFactory);
    if (!await engine.isEncryptionAvailable()) {
      throw const EncryptionUnavailableException(
          'SQLCipher غير متاح لإنشاء حمولة نسخة مشفّرة؛ لا يُنشأ بديل نصي');
    }

    final tempDir = tempDirectory ?? await _newRunDirectory();
    final portablePath =
        '${tempDir.path}${Platform.pathSeparator}portable-${_hex(8)}.db';
    try {
      final salt = BackupEnvelopeV2.newDatabaseSalt();
      final portableKey = await BackupEnvelopeV2.deriveDatabaseKey(
          passphrase: passphrase, salt: salt);
      final out = portablePath.replaceAll("'", "''");

      // تصدير مباشر من اتصال المصدر إلى حمولة مشفّرة: لا توجد لقطة قاعدة
      // نصية وسيطة إطلاقاً. معاملة القراءة تضمن لقطة واحدة متماسكة تشمل WAL
      // الملتزم. ATTACH خارج المعاملة لأن SQLite يمنع ATTACH/DETACH داخلها.
      await DatabaseScheduler.onConnection(db, () async {
        // لا ملفات SQLite مؤقتة على القرص أثناء التصدير.
        await db.execute('PRAGMA temp_store = MEMORY');
        await db.execute(
            'ATTACH DATABASE \'$out\' AS portable KEY "x\'${DatabaseKeyService.hex(portableKey)}\'"');
        try {
          await db.execute('BEGIN');
          try {
            await db.rawQuery("SELECT sqlcipher_export('portable')");
            // تسلسل AUTOINCREMENT يُحفظ صراحة إن وُجد في الطرفين؛ التصدير
            // وحده يعيد بناءه من أكبر مفتاح وقد يفقد تسلسلاً محذوفاً.
            final sequence = await db.rawQuery(
                "SELECT (SELECT 1 FROM main.sqlite_master WHERE name = 'sqlite_sequence') AS m, "
                "(SELECT 1 FROM portable.sqlite_master WHERE name = 'sqlite_sequence') AS p");
            final hasSequence =
                sequence.first['m'] != null && sequence.first['p'] != null;
            if (hasSequence) {
              // sqlite_sequence بلا قيد تفرّد على name، فـINSERT OR REPLACE
              // كان يضيف صفاً مكرراً في كل نسخة. يُفرَّغ أولاً ثم يُنسخ.
              await db.rawQuery('DELETE FROM portable.sqlite_sequence');
              await db.rawQuery('''
                INSERT INTO portable.sqlite_sequence(name, seq)
                SELECT name, seq FROM main.sqlite_sequence
              ''');
            }
            await db.execute('COMMIT');
          } catch (_) {
            try {
              await db.execute('ROLLBACK');
            } catch (_) {}
            rethrow;
          }
        } finally {
          await db.execute('DETACH DATABASE portable');
        }
      });
      onStage?.call('snapshot');

      final portable =
          await engine.openEncrypted(portablePath, key: portableKey);
      Map<String, int> counts;
      Map<String, dynamic> financial;
      String fingerprint;
      String schemaFingerprint;
      var schemaVersion = kMigrations.last.version;
      ({int watermark, String chain}) history;
      try {
        await portable.execute('PRAGMA temp_store = MEMORY');
        final integrity = await portable.rawQuery('PRAGMA integrity_check');
        final integrityValue =
            integrity.isEmpty ? 'unknown' : '${integrity.first.values.first}';
        if (integrityValue.toLowerCase() != 'ok') {
          throw BackupFormatException('integrity_check فشل: $integrityValue');
        }
        if ((await portable.rawQuery('PRAGMA foreign_key_check')).isNotEmpty) {
          throw const BackupFormatException('foreign_key_check فشل');
        }
        counts = await _tableCounts(portable);
        financial = await FinancialIntegrityFingerprint.snapshot(portable);
        fingerprint = await FinancialIntegrityFingerprint.hash(financial);
        schemaFingerprint = await SchemaFingerprint.of(portable);
        // إصدار القاعدة المنسوخة فعلاً، لا إصدار الكود.
        final tables = await portable.rawQuery(
            "SELECT 1 FROM sqlite_master WHERE name = 'schema_migrations'");
        if (tables.isNotEmpty) {
          final rows = await portable.rawQuery(
              'SELECT MAX(version) AS v FROM schema_migrations');
          schemaVersion =
              (rows.first['v'] as num?)?.toInt() ?? schemaVersion;
        }
        history = await OperationHistoryFingerprint.of(portable);
      } finally {
        await portable.close();
      }

      final bytes = Uint8List.fromList(await storage.readBytes(portablePath));
      final sha = await _sha256(bytes);
      final now = _now().toUtc();
      final manifest = BackupManifest(
        backupId: 'bk-${now.millisecondsSinceEpoch}-${_hex(6)}',
        createdAt: now.toIso8601String(),
        appVersion: context.appVersion,
        schemaVersion: schemaVersion,
        agentId: context.agentId,
        deviceId: context.deviceId,
        operationWatermark: (financial['operationWatermark'] as num).toInt(),
        committedOperations: (financial['committedOperations'] as num).toInt(),
        ledgerEntries: (financial['ledgerEntries'] as num).toInt(),
        tableCounts: counts,
        databaseSha256: sha,
        financialFingerprint: fingerprint,
        integrity: 'ok',
        operationEventWatermark: history.watermark,
        operationEventChain: history.chain,
        databaseEncryption: BackupManifest.databaseEncryptionSqlCipher,
        databaseSalt: base64Encode(salt),
        schemaFingerprint: schemaFingerprint,
      );
      final envelope = await BackupEnvelopeV2.seal(
        databaseBytes: bytes,
        manifest: manifest,
        passphrase: passphrase,
        now: now,
      );
      return BackupArtifact(
        backupId: manifest.backupId,
        envelopeJson: envelope,
        envelopeSha256: await _sha256(utf8.encode(envelope)),
        manifest: manifest,
      );
    } finally {
      // فشل التنظيف لا يُلغي النسخة الناتجة ولا يُخفي الخطأ الأصلي؛ يُسجَّل
      // دواماً لاستعادته لاحقاً تحت القفل الحصري (الحذف اليدوي ليس الحل).
      await _cleanupTemp(portablePath);
      if (tempDirectory == null) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
        try {
          final root = backupTempRoot(db.path);
          if (await root.exists() && root.listSync().isEmpty) {
            await root.delete();
          }
        } catch (_) {}
      }
    }
  }

  /// جذر مجلدات التشغيل المؤقتة لنسخ هذه القاعدة (بجوارها، لا في temp النظام):
  /// انهيار العملية يترك مساراً معروفاً قابلاً للتنظيف عند إعادة التشغيل.
  static Directory backupTempRoot(String dbPath) =>
      Directory('$dbPath.backup-tmp');

  Future<Directory> _newRunDirectory() async {
    final root = backupTempRoot(db.path);
    await root.create(recursive: true);
    final run =
        Directory('${root.path}${Platform.pathSeparator}run-${_hex(8)}');
    await run.create();
    return run;
  }

  /// يحذف مجلدات التشغيل اليتيمة لنسخ [dbPath]. يُستدعى عند بدء التشغيل تحت
  /// القفل الحصري (لا نسخة جارية). لا يحذف إلا:
  /// - مجلداً باسم `run-<16 hex>` تحت `<dbPath>.backup-tmp` نفسه (بعد حل
  ///   الروابط، فلا junction إلى خارج الجذر)،
  /// - وكل محتوياته ملفات SQLite من إنشاء النسخ بأسماء صارمة.
  /// أي محتوى غير معروف يترك المجلد كاملاً للمراجعة، بلا حذف جزئي.
  static Future<List<String>> cleanupOrphanTempDirs(String dbPath) async {
    final root = backupTempRoot(dbPath);
    if (!await root.exists()) return const [];
    final canonicalRoot = StagingCleanupJournal.canonical(root.path);
    final namePattern = RegExp(
        r'^(portable|snapshot|export)-[0-9a-f]{16}\.db(-wal|-shm|-journal)?$');
    final removed = <String>[];
    for (final run in root.listSync(followLinks: false)) {
      if (run is! Directory) continue;
      // uri.pathSegments ينتهي بعنصر فارغ للمجلدات على Windows.
      final name = run.path.split(Platform.pathSeparator).last;
      if (!RegExp(r'^run-[0-9a-f]{16}$').hasMatch(name)) continue;
      final canonicalRun = StagingCleanupJournal.canonical(run.path);
      if (!canonicalRun.startsWith('$canonicalRoot${Platform.pathSeparator}')) {
        continue;
      }
      var safe = true;
      for (final entity in run.listSync(recursive: true, followLinks: false)) {
        if (entity is! File) {
          safe = false;
          break;
        }
        final canonical = StagingCleanupJournal.canonical(entity.path);
        if (!canonical.startsWith('$canonicalRun${Platform.pathSeparator}') ||
            !namePattern.hasMatch(entity.uri.pathSegments.last)) {
          safe = false;
          break;
        }
      }
      if (!safe) continue;
      try {
        await run.delete(recursive: true);
        removed.add(run.path);
      } catch (_) {}
    }
    try {
      if (await root.exists() && root.listSync().isEmpty) await root.delete();
    } catch (_) {}
    return removed;
  }

  /// يحذف ملف الحمولة المؤقتة ومرافقات SQLite (-wal/-shm/-journal).
  ///
  /// الحمولة مشفّرة، لكن تُنظَّف كل المرافقات أيضاً؛ وفشل الحذف يُسجَّل دواماً
  /// في سجل التنظيف بدل ادعاء النجاح.
  Future<void> _cleanupTemp(String portablePath) async {
    final journal = StagingCleanupJournal(
        path: '${db.path}.staging-cleanup.json', storage: storage);
    for (final p in _sqliteFamily(portablePath)) {
      try {
        await storage.delete(p);
        if (await storage.exists(p)) {
          throw StorageFailure('delete', p, 'still_exists');
        }
      } catch (_) {
        try {
          await journal.record(StagingCleanupEntry(
            path: p,
            kind: 'backup-temp',
            root: File(p).parent.path,
            recordedAt: _now().toUtc().toIso8601String(),
          ));
        } catch (_) {}
      }
    }
  }

  /// الملف ومرافقات SQLite المؤقتة المرتبطة به.
  static List<String> _sqliteFamily(String path) =>
      [path, '$path-wal', '$path-shm', '$path-journal'];

  /// ينفّذ التنظيف المعلّق المسجّل دواماً تحت القفل الحصري لقاعدة البيانات.
  ///
  /// يُستدعى عند بدء التطبيق قبل فتح الاتصال (أو بعد إغلاقه). قابل للتكرار:
  /// لا يحذف إلا ملفات مؤقتة من إنشاء النسخ، ولا يمس القاعدة النشطة ولا
  /// النسخة السليمة ولا نسخة التراجع.
  Future<StagingCleanupReport> recoverPendingCleanup({
    Duration lockTimeout = const Duration(seconds: 10),
  }) {
    final dbPath = db.path;
    return DatabaseScheduler.exclusive(dbPath, () {
      final journal = StagingCleanupJournal(
          path: '$dbPath.staging-cleanup.json', storage: storage);
      return journal.recover(
        protectedPath: dbPath,
        isAllowed: _isAllowedTempCleanup,
      );
    }, lockTimeout: lockTimeout);
  }

  static bool _isAllowedTempCleanup(StagingCleanupEntry entry) {
    if (entry.kind != 'backup-temp') return false;
    if (StagingCleanupJournal.canonical(File(entry.path).parent.path) !=
        StagingCleanupJournal.canonical(entry.root)) {
      return false;
    }
    final name = File(entry.path).uri.pathSegments.last;
    // ملفات النسخ المؤقتة القديمة والجديدة ومرافقات SQLite المرتبطة بها.
    return RegExp(
            r'^(snapshot|export|portable)-[0-9a-f]{16}\.db(-wal|-shm|-journal)?$')
        .hasMatch(name);
  }

  /// يكتب مخرج النسخة إلى [path] عبر [storage] القابل للحقن.
  ///
  /// - الكتابة إلى مسار مؤقت مجاور، ثم قراءة تحقق (الطول + SHA-256) قبل
  ///   إعادة التسمية الذرية: كتابة جزئية أو امتلاء قرص لا يستبدل آخر نسخة
  ///   سليمة ولا يُنشر ملف مبتور أبداً.
  /// - الملف المؤقت يُحذف دائماً، ويبقى الهدف السابق كما هو عند الفشل.
  Future<void> writeArtifact(BackupArtifact artifact, String path) async {
    final bytes = utf8.encode(artifact.envelopeJson);
    final tempPath = '$path.writing-${_hex(8)}';
    try {
      await storage.writeBytes(tempPath, bytes, flush: true);
      final written = await storage.readBytes(tempPath);
      if (written.length != bytes.length ||
          await _sha256(written) != artifact.envelopeSha256) {
        throw StorageFailure('write', path, 'incomplete');
      }
      await storage.rename(tempPath, path);
    } catch (_) {
      try {
        await storage.delete(tempPath);
      } catch (_) {}
      rethrow;
    }
  }

  static Future<Map<String, int>> _tableCounts(DatabaseExecutor db) async {
    final tables = await db.rawQuery('''
      SELECT name FROM sqlite_master
      WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name
    ''');
    final out = <String, int>{};
    for (final table in tables) {
      final name = '${table['name']}';
      final rows = await db.rawQuery('SELECT COUNT(*) AS n FROM $name');
      out[name] = ((rows.first['n'] as num?) ?? 0).toInt();
    }
    return out;
  }

  /// أي مفتاح يشبه سرّاً (بالمحتوى) يمنع النسخ. لا تُطبع أي قيمة.
  static Future<List<String>> _secretFindings(DatabaseExecutor db) async {
    final findings = <String>{};
    void scan(Object? value, String path) {
      if (value is Map) {
        for (final entry in value.entries) {
          final key = '${entry.key}';
          if (LegacyFieldPolicy.isSecretKey(key)) {
            findings.add('$path.$key');
          } else {
            scan(entry.value, '$path.$key');
          }
        }
      } else if (value is List) {
        for (final item in value) {
          scan(item, '$path[]');
        }
      }
    }

    void scanJsonText(Object? text, String path) {
      if (text is! String || text.isEmpty) return;
      try {
        scan(jsonDecode(text), path);
      } catch (_) {}
    }

    for (final row in await db.query('settings')) {
      if (LegacyFieldPolicy.isSecretKey('${row['key']}')) {
        findings.add('settings.${row['key']}');
      } else {
        scanJsonText(row['value_json'], 'settings.${row['key']}');
      }
    }
    for (final row in await db.query('app_documents')) {
      scanJsonText(row['value_json'], 'app_documents.${row['key']}');
    }
    for (final row in await db.query('wa_state')) {
      scanJsonText(row['value_json'], 'wa_state.${row['key']}');
    }
    for (final row in await db.query('operations')) {
      scanJsonText(row['intent_json'], 'operations.${row['op_id']}.intent');
    }
    for (final row in await db.query('legacy_unknown_fields')) {
      if (LegacyFieldPolicy.isSecretKey('${row['field']}')) {
        findings.add('legacy_unknown_fields.${row['field']}');
      }
    }
    for (final row in await db.query('owner_documents')) {
      scanJsonText(row['value_json'], 'owner_documents.${row['key']}');
    }
    for (final row in await db.query('debt_service_exceptions')) {
      scanJsonText(
          row['raw_json'], 'debt_service_exceptions.${row['exception_key']}');
    }
    for (final row in await db.query('transactions')) {
      scanJsonText(row['raw_json'], 'transactions.${row['row_uid']}');
    }
    return findings.toList()..sort();
  }

  static Future<String> _sha256(List<int> bytes) async {
    final digest = await Sha256().hash(bytes);
    return digest.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static String _hex(int bytes) {
    final random = Random.secure();
    return List.generate(
            bytes, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
  }
}
