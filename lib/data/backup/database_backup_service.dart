import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:sqflite/sqflite.dart';

import '../crypto/database_cipher.dart';
import '../crypto/key_manager.dart';
import '../db/database_scheduler.dart';
import '../db/migration_catalog.dart';
import '../import/legacy_field_policy.dart';
import 'backup_format.dart';
import 'financial_integrity_fingerprint.dart';
import 'operation_history_fingerprint.dart';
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
/// - الالتقاط بـ`VACUUM INTO`: نسخة واحدة متماسكة، تشمل WAL الملتزم، ولا تُنتج
///   صفوفاً نصف مكتوبة. الكتابة المتزامنة لا تنتج نسخة جزئية.
/// - ملف الالتقاط النصي مؤقت ويُحذف دائماً (نجاحاً أو فشلاً).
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

  /// عند قاعدة مشفّرة: محرك SQLCipher ومفتاح الجهاز لفتح اللقطة المؤقتة.
  /// المفتاح لا يدخل النسخة أبداً.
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

    final tempDir = tempDirectory ??
        await Directory.systemTemp.createTemp('wakeel_backup_');
    final tempPath =
        '${tempDir.path}${Platform.pathSeparator}snapshot-${_hex(8)}.db';
    String? portablePath;
    try {
      final escaped = tempPath.replaceAll("'", "''");
      await db.rawQuery("VACUUM INTO '$escaped'");
      onStage?.call('snapshot');

      // VACUUM INTO من قاعدة مشفّرة ينتج قاعدة بنفس مفتاح الجهاز (مُثبت
      // بالاختبار). لا نصدّرها نصية: نفتحها بمفتاحها ثم نصدّر إلى قاعدة
      // SQLCipher بمفتاح مشتق من عبارة المستخدم، فتكون النسخة محمولة بين
      // الأجهزة ولا تحمل مفتاح الجهاز ولا تمر بأي ملف نصي.
      final cipher = this.cipher;
      final key = databaseKey;
      if (cipher != null && key == null) {
        throw const BackupFormatException(
            'مفتاح قاعدة مطلوب لنسخة قاعدة مشفّرة');
      }
      final snapshot = cipher != null
          ? await cipher.openEncrypted(tempPath, key: key!)
          : await openDatabase(tempPath, singleInstance: false);
      try {
        final integrity = await snapshot.rawQuery('PRAGMA integrity_check');
        final integrityValue =
            integrity.isEmpty ? 'unknown' : '${integrity.first.values.first}';
        if (integrityValue.toLowerCase() != 'ok') {
          throw BackupFormatException('integrity_check فشل: $integrityValue');
        }
        if ((await snapshot.rawQuery('PRAGMA foreign_key_check')).isNotEmpty) {
          throw const BackupFormatException('foreign_key_check فشل');
        }
        final counts = await _tableCounts(snapshot);
        final financial =
            await FinancialIntegrityFingerprint.snapshot(snapshot);
        final fingerprint = await FinancialIntegrityFingerprint.hash(financial);
        final history = await OperationHistoryFingerprint.of(snapshot);

        // الحمولة دائماً SQLCipher. غياب المحرك فشل مغلق، لا staging نصي بديل.
        final engine =
            cipher ?? SqlCipherDatabaseCipher(factory: databaseFactory);
        if (!await engine.isEncryptionAvailable()) {
          throw const EncryptionUnavailableException(
              'SQLCipher غير متاح لإنشاء حمولة نسخة مشفّرة؛ لا يُنشأ بديل نصي');
        }
        final salt = BackupEnvelopeV2.newDatabaseSalt();
        final portableKey = await BackupEnvelopeV2.deriveDatabaseKey(
            passphrase: passphrase, salt: salt);
        portablePath =
            '${tempDir.path}${Platform.pathSeparator}portable-${_hex(8)}.db';
        final out = portablePath.replaceAll("'", "''");
        await snapshot.rawQuery(
            "ATTACH DATABASE '$out' AS portable KEY \"x'${DatabaseKeyService.hex(portableKey)}'\"");
        try {
          await snapshot.rawQuery("SELECT sqlcipher_export('portable')");
        } finally {
          await snapshot.rawQuery('DETACH DATABASE portable');
        }

        final bytes = Uint8List.fromList(await storage.readBytes(portablePath));
        final sha = await _sha256(bytes);
        final now = _now().toUtc();
        final manifest = BackupManifest(
          backupId: 'bk-${now.millisecondsSinceEpoch}-${_hex(6)}',
          createdAt: now.toIso8601String(),
          appVersion: context.appVersion,
          schemaVersion: kMigrations.last.version,
          agentId: context.agentId,
          deviceId: context.deviceId,
          operationWatermark: (financial['operationWatermark'] as num).toInt(),
          committedOperations:
              (financial['committedOperations'] as num).toInt(),
          ledgerEntries: (financial['ledgerEntries'] as num).toInt(),
          tableCounts: counts,
          databaseSha256: sha,
          financialFingerprint: fingerprint,
          integrity: 'ok',
          operationEventWatermark: history.watermark,
          operationEventChain: history.chain,
          databaseEncryption: BackupManifest.databaseEncryptionSqlCipher,
          databaseSalt: base64Encode(salt),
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
        await snapshot.close();
      }
    } finally {
      // فشل التنظيف لا يُلغي النسخة الناتجة ولا يُخفي الخطأ الأصلي؛ يُسجَّل
      // دواماً لاستعادته لاحقاً تحت القفل الحصري (الحذف اليدوي ليس الحل).
      await _cleanupTemp(tempPath, portablePath);
      if (tempDirectory == null) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  Future<void> _cleanupTemp(String tempPath, String? portablePath) async {
    final journal = StagingCleanupJournal(
        path: '${db.path}.staging-cleanup.json', storage: storage);
    for (final p in [tempPath, if (portablePath != null) portablePath]) {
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
    return RegExp(r'^(snapshot|export|portable)-[0-9a-f]{16}\.db$')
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
