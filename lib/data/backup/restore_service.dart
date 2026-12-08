import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:sqflite/sqflite.dart';

import '../crypto/database_cipher.dart';
import '../crypto/encrypted_database_migration.dart';
import '../crypto/key_contract.dart';
import '../db/database_scheduler.dart';
import '../db/migration.dart';
import '../db/migration_catalog.dart';
import '../db/migration_runner.dart';
import 'backup_format.dart';
import 'financial_integrity_fingerprint.dart';
import 'operation_history_fingerprint.dart';
import 'schema_fingerprint.dart';
import 'staging_cleanup_journal.dart';
import 'storage_operations.dart';

class BackupOwnershipMismatch extends BackupFormatException {
  const BackupOwnershipMismatch(String message) : super(message);
}

class UnsupportedBackupVersion extends BackupFormatException {
  const UnsupportedBackupVersion(String message) : super(message);
}

class StaleBackupException extends BackupFormatException {
  const StaleBackupException(String message) : super(message);
}

/// تاريخ العمليات في النسخة لا يطابق تاريخ القاعدة الحالي: انحراف.
class DivergentOperationHistoryException extends BackupFormatException {
  const DivergentOperationHistoryException(String message) : super(message);
}

class BackupVerificationException extends BackupFormatException {
  final List<String> details;
  const BackupVerificationException(String message, {this.details = const []})
      : super(message);
}

class RestoreVerification {
  const RestoreVerification({
    required this.manifest,
    required this.stagingPath,
    required this.stale,
    required this.warnings,
    required this.financial,
    this.stagingKey,
  });
  final BackupManifest manifest;
  final String stagingPath;
  final bool stale;
  final List<String> warnings;
  final Map<String, dynamic> financial;

  /// مفتاح SQLCipher لـstaging. الحمولات القديمة النصية تُحوَّل إلى staging
  /// مشفّر بمفتاح مؤقت، فلا يبقى مسار نصي بعد التحقق. null فقط لتحقق مُنشأ يدوياً.
  final List<int>? stagingKey;
}

class RestoreOutcome {
  const RestoreOutcome({
    required this.backupId,
    required this.committed,
    this.beforePath,
  });
  final String backupId;
  final bool committed;
  final String? beforePath;
}

/// نتيجة الاسترداد عند بدء التشغيل: حالة journal الاستعادة + تنظيف staging
/// + مصير ملفات المرشّح اليتيمة. لا تُحذف أي قاعدة ولا نسخة تراجع هنا.
class StartupRecoveryReport {
  const StartupRecoveryReport({
    required this.restore,
    required this.cleanup,
    required this.removedCandidates,
    required this.remainingCandidates,
  });

  final String restore;
  final StagingCleanupReport cleanup;
  final List<String> removedCandidates;
  final List<String> remainingCandidates;

  /// حالة لا يجوز معها فتح القاعدة للاستخدام العادي.
  bool get blocked => restore == 'needs-manual' || restore == 'journal-corrupt';
}

/// استعادة آمنة من نسخة مشفرة:
///
/// 1. فك تشفير ومصادقة (عبارة المستخدم فقط، بلا مفتاح جهاز).
/// 2. رفض اختلاف هوية الوكيل أو إصدار المخطط غير المدعوم.
/// 3. كتابة staging معزول، ثم التحقق: سلامة، مفاتيح أجنبية، أعداد، بصمة مالية.
/// 4. رفض النسخة الأقدم من الحالة الحالية بلا تأكيد صريح.
/// 5. الاستبدال فقط بتأكيد صريح، مع journal للاستعادة الآمنة والاحتفاظ بالأصل.
class RestoreService {
  RestoreService({
    required this.targetPath,
    required this.stagingPath,
    required this.currentAgentId,
    DateTime Function()? now,
    this.onPhase,
    this.cipher,
    this.databaseKey,
    this.storage = const IoStorageOperations(),
    List<Migration>? migrations,
  })  : _now = now ?? DateTime.now,
        migrations = migrations ?? kMigrations;

  final String targetPath;
  final String stagingPath;
  final String currentAgentId;
  final DateTime Function() _now;
  final Future<void> Function(String phase)? onPhase;

  /// عند استبدال قاعدة مشفّرة: محرك SQLCipher ومفتاح جهاز الهدف.
  final DatabaseCipher? cipher;
  final List<int>? databaseKey;
  final StorageOperations storage;
  final List<Migration> migrations;

  String get _stamp => _now().toUtc().toIso8601String().replaceAll(':', '-');

  /// أقدم مخطط تُقبل نسخه: تحديث السيرفر لا يُبطل النسخ السابقة منذ هذا الإصدار.
  static const int oldestRestorableSchema = 17;

  Future<RestoreVerification> verify({
    required String envelopeJson,
    required String passphrase,
    bool allowOlder = false,
  }) async {
    final payload = await BackupEnvelopeV2.open(envelopeJson, passphrase);
    final manifest = payload.manifest;

    if (manifest.agentId != currentAgentId) {
      throw const BackupOwnershipMismatch(
          'النسخة تعود لوكيل مختلف عن هذا الحساب');
    }
    // الأقدم يُتحقق على مخططه ثم يُرحَّل؛ الأحدث من هذا الكود يُرفض دائماً.
    if (manifest.schemaVersion > kMigrations.last.version ||
        manifest.schemaVersion < oldestRestorableSchema) {
      throw UnsupportedBackupVersion(
          'إصدار مخطط النسخة ${manifest.schemaVersion} غير مدعوم (المدعوم ${kMigrations.last.version})');
    }

    var historyWarning = '';
    try {
      if (await storage.exists(stagingPath)) {
        await storage.rename(stagingPath, '$stagingPath.stale-$_stamp');
      }
      // بقايا تحويل سابق (مفتاحه المؤقت فُقد): تُحفظ جانباً ولا تُحذف بصمت.
      if (await storage.exists('$stagingPath.enc')) {
        await storage.rename(
            '$stagingPath.enc', '$stagingPath.stale-$_stamp.enc');
      }
      final engine =
          cipher ?? SqlCipherDatabaseCipher(factory: databaseFactory);
      List<int>? stagingKey;
      Database stagingDb;
      if (manifest.hasEncryptedDatabase) {
        // staging مشفّر بـSQLCipher: لا ملف قاعدة نصي على القرص إطلاقاً.
        stagingKey = await BackupEnvelopeV2.deriveDatabaseKey(
          passphrase: passphrase,
          salt: base64Decode(manifest.databaseSalt),
        );
        if (!await engine.isEncryptionAvailable()) {
          throw const EncryptionUnavailableException(
              'SQLCipher غير متاح لفتح staging المشفّر؛ لا رجوع نصي');
        }
        await storage.writeBytes(stagingPath, payload.databaseBytes,
            flush: true);
        stagingDb = await engine.openEncrypted(stagingPath, key: stagingKey);
      } else {
        // حمولة v2 قديمة نصية: تُحوَّل فوراً إلى staging مشفّر بمفتاح مؤقت
        // في الذاكرة، ثم يُمحى الملف النصي ويُحذف. لا يبقى staging نصي بعد
        // التحقق، ولا رجوع نصي عند غياب SQLCipher.
        if (!await engine.isEncryptionAvailable()) {
          throw const EncryptionUnavailableException(
              'SQLCipher غير متاح لتحويل الحمولة القديمة النصية؛ لا يُنشأ staging نصي');
        }
        stagingKey = await BackupEnvelopeV2.deriveDatabaseKey(
          passphrase: passphrase,
          salt: BackupEnvelopeV2.newDatabaseSalt(),
        );
        await storage.writeBytes(stagingPath, payload.databaseBytes,
            flush: true);
        await _convertPlaintextStaging(stagingPath, stagingKey);
        stagingDb = await engine.openEncrypted(stagingPath, key: stagingKey);
      }
      Map<String, int> counts;
      Map<String, dynamic> financial;
      try {
        final integrity = await stagingDb.rawQuery('PRAGMA integrity_check');
        final integrityValue =
            integrity.isEmpty ? 'unknown' : '${integrity.first.values.first}';
        if (integrityValue.toLowerCase() != 'ok') {
          throw BackupVerificationException('integrity_check: $integrityValue');
        }
        if ((await stagingDb.rawQuery('PRAGMA foreign_key_check')).isNotEmpty) {
          throw const BackupVerificationException('foreign_key_check فشل');
        }
        counts = await _tableCounts(stagingDb);
        financial = await FinancialIntegrityFingerprint.snapshot(stagingDb);
        if (manifest.schemaFingerprint.isNotEmpty) {
          final actualSchema = await SchemaFingerprint.of(stagingDb);
          if (actualSchema != manifest.schemaFingerprint) {
            throw const BackupVerificationException(
                'بصمة المخطط لا تطابق (جدول/فهرس/مشغّل/قيد)');
          }
        }
      } finally {
        await stagingDb.close();
      }

      for (final entry in manifest.tableCounts.entries) {
        if ((counts[entry.key] ?? 0) != entry.value) {
          throw BackupVerificationException('عدد صفوف ${entry.key} مختلف',
              details: ['${counts[entry.key] ?? 0} != ${entry.value}']);
        }
      }
      for (final key in counts.keys) {
        if (!manifest.tableCounts.containsKey(key)) {
          throw BackupVerificationException('جدول غير معروف في النسخة: $key');
        }
      }
      final fingerprint = await FinancialIntegrityFingerprint.hash(financial);
      if (fingerprint != manifest.financialFingerprint) {
        throw const BackupVerificationException('البصمة المالية لا تطابق');
      }

      var stale = false;
      if (await File(targetPath).exists()) {
        // هدف مشفّر: قراءة الحالة الحالية تحتاج نفس محرك التشفير ومفتاحه.
        final cipher = this.cipher;
        final key = databaseKey;
        final current = cipher != null && key != null
            ? await cipher.openEncrypted(targetPath, key: key)
            : await openDatabase(targetPath,
                readOnly: true,
                singleInstance: false,
                onConfigure: (db) => db.execute('PRAGMA temp_store = MEMORY'));
        try {
          final live = await FinancialIntegrityFingerprint.snapshot(current);
          stale = ((live['operationWatermark'] as num) >
                  manifest.operationWatermark) ||
              ((live['ledgerEntries'] as num) > manifest.ledgerEntries) ||
              ((live['committedOperations'] as num) >
                  manifest.committedOperations);
          if (!stale) {
            final liveCounts = await _tableCounts(current);
            stale = liveCounts.entries
                .any((e) => e.value > (manifest.tableCounts[e.key] ?? 0));
          }
          // سجل العمليات الدائم: ليس طوابع أو أعداداً فقط.
          if (manifest.operationEventChain.isNotEmpty) {
            final liveHistory = await OperationHistoryFingerprint.of(current);
            if (liveHistory.watermark > manifest.operationEventWatermark) {
              stale = true;
            }
            final prefix = await OperationHistoryFingerprint.of(current,
                upTo: manifest.operationEventWatermark);
            if (prefix.watermark == manifest.operationEventWatermark &&
                prefix.chain != manifest.operationEventChain) {
              throw const DivergentOperationHistoryException(
                  'تاريخ العمليات في القاعدة لا يطابق النسخة (انحراف محتمل)');
            }
            if (manifest.operationEventWatermark > liveHistory.watermark) {
              historyWarning = 'النسخة من تاريخ عمليات أحدث من القاعدة الحالية';
            }
          }
        } finally {
          await current.close();
        }
      }
      if (stale && !allowOlder) {
        throw const StaleBackupException(
            'النسخة أقدم من عمليات مسجلة حالياً؛ لا تُستبدل الحالة الأحدث بصمت');
      }

      return RestoreVerification(
        manifest: manifest,
        stagingPath: stagingPath,
        stale: stale,
        warnings: [
          if (stale)
            'النسخة أقدم من الحالة الحالية؛ الاستبدال يتطلب تأكيداً صريحاً',
          if (historyWarning.isNotEmpty) historyWarning,
        ],
        financial: financial,
        stagingKey: stagingKey,
      );
    } catch (_) {
      // لا نترك لقطة staging نصية بعد فشل التحقق.
      await cleanupLeftovers();
      rethrow;
    }
  }

  /// يحوّل حمولة قديمة نصية إلى staging مشفّر بمفتاح مؤقت في الذاكرة.
  ///
  /// المحرك الحالي لا يفتح صورة قاعدة من الذاكرة مباشرة، فيبقى الملف النصي
  /// لحظة التحويل فقط: يُفتح، يُصدَّر مشفّراً، يُفتح SQLCipher جديد، ثم يُمحى
  /// المحتوى النصي ويُحذف ويُستبدل بالمشفّر. أي انقطاع يترك مساراً معروفاً
  /// يُنظَّف عند البدء، ولا يُدّعى أنه لا يوجد أي تعرّض لحظي.
  Future<void> _convertPlaintextStaging(
      String plaintextPath, List<int> key) async {
    final encryptedPath = '$plaintextPath.enc';
    final plain = await openDatabase(plaintextPath, singleInstance: false,
        onConfigure: (db) async {
      // لا journal/WAL على القرص للنسخة النصية الوسيطة.
      await db.execute('PRAGMA temp_store = MEMORY');
      await db.execute('PRAGMA journal_mode = MEMORY');
    });
    try {
      final out = encryptedPath.replaceAll("'", "''");
      await plain.execute(
          'ATTACH DATABASE \'$out\' AS encrypted KEY "x\'${DatabaseKeyService.hex(key)}\'"');
      try {
        await plain.rawQuery("SELECT sqlcipher_export('encrypted')");
      } finally {
        await plain.execute('DETACH DATABASE encrypted');
      }
    } finally {
      await plain.close();
    }

    // محو المحتوى النصي قبل الحذف (تقليل بقايا القرص) ثم الاستبدال بالمشفّر.
    try {
      final length = (await storage.readBytes(plaintextPath)).length;
      await storage.writeBytes(plaintextPath, List<int>.filled(length, 0),
          flush: true);
    } catch (_) {}
    await storage.delete(plaintextPath);
    if (await storage.exists(plaintextPath)) {
      throw StateError('تعذّر حذف staging النصي بعد التحويل المشفّر');
    }
    await storage.rename(encryptedPath, plaintextPath);
  }

  /// يحذف ملفات staging النصية المتبقية (الجزئية والقديمة) — لا يمس الهدف
  /// ولا نسخة before-restore.
  ///
  /// فشل الحذف يُسجَّل دواماً في سجل التنظيف ليُستعاد تحت القفل الحصري؛
  /// لا يُبتلع الفشل، والحذف اليدوي ليس الحل الأمني النهائي.
  Future<void> cleanupLeftovers() async {
    final parent = Directory(File(stagingPath).parent.path);
    if (!await parent.exists()) return;
    final journal = StagingCleanupJournal(
        path: '$targetPath.staging-cleanup.json', storage: storage);
    Future<void> recordPending(String p) async {
      try {
        await journal.record(StagingCleanupEntry(
          path: p,
          kind: 'restore-staging',
          root: stagingPath,
          recordedAt: _stamp,
        ));
      } catch (_) {}
    }

    for (final entity in parent.listSync()) {
      if (entity is! File) continue;
      final p = entity.path;
      if (_isStagingFamily(p)) {
        try {
          await storage.delete(p);
          if (await storage.exists(p)) await recordPending(p);
        } catch (_) {
          await recordPending(p);
        }
      }
    }
  }

  /// staging ومرافقات SQLite (-wal/-shm/-journal) والنسخ القديمة والمشفّرة
  /// الوسيطة. المسارات الأخرى لا تُمس.
  bool _isStagingFamily(String p) {
    final core = _withoutSqliteSuffix(p);
    return core == stagingPath ||
        core == '$stagingPath.enc' ||
        core.startsWith('$stagingPath.stale-');
  }

  static const List<String> _sqliteSuffixes = ['-wal', '-shm', '-journal'];

  static String _withoutSqliteSuffix(String path) {
    for (final suffix in _sqliteSuffixes) {
      if (path.endsWith(suffix)) {
        return path.substring(0, path.length - suffix.length);
      }
    }
    return path;
  }

  /// يستعيد التنظيف المعلّق لملفات staging تحت القفل الحصري للهدف.
  ///
  /// قابل للتكرار بأمان، ولا يحذف إلا staging/القديم التابع لـ[stagingPath]
  /// الحالي؛ الهدف النشط ونسخة التراجع وjournal الاستعادة والمرشّح محمية.
  Future<StagingCleanupReport> recoverPendingCleanup({
    Duration lockTimeout = const Duration(seconds: 10),
  }) =>
      DatabaseScheduler.exclusive(targetPath, _recoverPendingCleanupLocked,
          lockTimeout: lockTimeout);

  Future<StagingCleanupReport> _recoverPendingCleanupLocked() {
    final journal = StagingCleanupJournal(
        path: '$targetPath.staging-cleanup.json', storage: storage);
    return journal.recover(
      protectedPath: targetPath,
      isAllowed: _isAllowedStagingCleanup,
    );
  }

  bool _isAllowedStagingCleanup(StagingCleanupEntry entry) {
    if (entry.kind != 'restore-staging') return false;
    final staging = StagingCleanupJournal.canonical(stagingPath);
    final p = _withoutSqliteSuffix(StagingCleanupJournal.canonical(entry.path));
    return p == staging ||
        p == '$staging.enc' ||
        p.startsWith('$staging.stale-');
  }

  /// الاستبدال الفعلي: لا يبدأ قبل [authorized]، ويحتفظ بالأصل دائماً.
  ///
  /// عند تمرير [cipher] و[databaseKey] يُعاد تشفير staging بمفتاح جهاز الهدف
  /// ويُتحقق منه، ثم يُستبدل الملف المشفّر فقط. staging النصي يُحذف قبل التبديل.
  Future<RestoreOutcome> commit(
    RestoreVerification verification, {
    required bool authorized,
  }) async {
    if (!authorized) {
      throw StateError('الاستبدال يحتاج تأكيداً صريحاً من المستخدم');
    }
    if (!await storage.exists(verification.stagingPath)) {
      throw StateError('ملف staging غير موجود');
    }
    final cipher = this.cipher;
    final key = databaseKey;
    var swapSource = verification.stagingPath;

    return DatabaseScheduler.exclusive(targetPath, () async {
      if (cipher != null) {
        if (key == null) throw StateError('مفتاح جهاز الهدف مطلوب');
        // إن وُجد هدف مشفّر: لا يُستبدل إلا إذا فُتح بالمفتاح المقدَّم.
        if (await storage.exists(targetPath)) {
          final current = await cipher.openEncrypted(targetPath, key: key);
          await current.close();
        }
      } else if (await storage.exists(targetPath)) {
        // لا تخفيض صامت: هدف قائم يجب أن يُثبت أنه قاعدة نصية قبل استبداله.
        Database? current;
        try {
          current = await openDatabase(targetPath,
              readOnly: true, singleInstance: false);
          await current.rawQuery('SELECT COUNT(*) FROM sqlite_master');
        } catch (error) {
          throw StateError(
              'الهدف القائم لا يُفتح كقاعدة نصية؛ يُرفض استبداله بنص (لا تخفيض صامت): $error');
        } finally {
          await current?.close();
        }
      }

      // مرشّح رُحِّل من نسخة أقدم: يزيد سجل الترحيلات ويتغير المخطط، أما صفوف
      // النسخة وبصمتها المالية فيجب أن تبقى كما هي.
      final upgraded = cipher != null &&
          verification.manifest.schemaVersion < migrations.last.version;

      Future<void> verifyCandidate(Database candidateDb,
          {required bool encrypted}) async {
        final integrity = await candidateDb.rawQuery('PRAGMA integrity_check');
        if ('${integrity.first.values.first}'.toLowerCase() != 'ok') {
          throw BackupVerificationException(encrypted
              ? 'integrity_check للقاعدة المشفرة فشل'
              : 'integrity_check للمرشّح فشل');
        }
        if ((await candidateDb.rawQuery('PRAGMA foreign_key_check'))
            .isNotEmpty) {
          throw BackupVerificationException(encrypted
              ? 'foreign_key_check للقاعدة المشفرة فشل'
              : 'foreign_key_check للمرشّح فشل');
        }
        final counts = await _tableCounts(candidateDb);
        for (final entry in verification.manifest.tableCounts.entries) {
          if (upgraded && entry.key == MigrationRunner.table) continue;
          if ((counts[entry.key] ?? 0) != entry.value) {
            throw const BackupVerificationException(
                'أعداد صفوف المرشّح لا تطابق manifest');
          }
        }
        final financial =
            await FinancialIntegrityFingerprint.snapshot(candidateDb);
        if (await FinancialIntegrityFingerprint.hash(financial) !=
            verification.manifest.financialFingerprint) {
          throw const BackupVerificationException(
              'البصمة المالية للمرشّح لا تطابق');
        }
        // بصمة مخطط النسخة تحقّقت على staging قبل الترحيل.
        if (!upgraded &&
            verification.manifest.schemaFingerprint.isNotEmpty &&
            await SchemaFingerprint.of(candidateDb) !=
                verification.manifest.schemaFingerprint) {
          throw const BackupVerificationException(
              'بصمة مخطط المرشّح لا تطابق');
        }
      }

      final stagingKey = verification.stagingKey;
      if (stagingKey != null) {
        // staging مشفّر بـSQLCipher: التصدير بين قاعدتين مشفّرتين (أو إلى هدف
        // نصي عند غياب مفتاح الجهاز). لا تُنشأ نسخة staging نصية.
        final candidatePath = '$targetPath.restore-candidate-$_stamp.db';
        if (await File(candidatePath).exists()) {
          throw StateError('مرشّح استعادة سابق موجود: $candidatePath');
        }
        await onPhase?.call('candidate-start');
        final stagingCipher = SqlCipherDatabaseCipher(factory: databaseFactory);
        final source = await stagingCipher
            .openEncrypted(verification.stagingPath, key: stagingKey);
        try {
          final out = candidatePath.replaceAll("'", "''");
          final destination = cipher != null
              ? "KEY \"x'${DatabaseKeyService.hex(key!)}'\""
              : "KEY ''";
          await source
              .rawQuery("ATTACH DATABASE '$out' AS candidate $destination");
          try {
            await source.rawQuery("SELECT sqlcipher_export('candidate')");
          } finally {
            await source.rawQuery('DETACH DATABASE candidate');
          }
        } finally {
          await source.close();
        }

        final candidateDb = cipher != null
            ? await cipher.openEncrypted(candidatePath, key: key!)
            : await openDatabase(candidatePath,
                readOnly: true,
                singleInstance: false,
                onConfigure: (db) => db.execute('PRAGMA temp_store = MEMORY'));
        try {
          if (cipher != null) {
            await MigrationRunner(db: candidateDb, migrations: migrations)
                .run();
          }
          await verifyCandidate(candidateDb, encrypted: cipher != null);
        } finally {
          await candidateDb.close();
        }
        swapSource = candidatePath;
        await onPhase?.call('candidate-verified');

        // staging أصبح مشفّراً؛ بقاؤه ليس تسريباً نصياً ويُستعاد من السجل.
        await cleanupLeftovers();
      } else if (cipher != null) {
        final candidatePath = '$targetPath.restore-candidate-$_stamp.db';
        final candidate = File(candidatePath);
        if (await candidate.exists()) {
          throw StateError('مرشّح استعادة سابق موجود: $candidatePath');
        }
        await onPhase?.call('candidate-start');
        await EncryptedDatabaseMigration(
          cipher: cipher,
          keyService: DatabaseKeyService(_StaticKeyManager(key!)),
          migrations: migrations,
        ).run(
            plaintextPath: verification.stagingPath,
            encryptedPath: candidatePath);

        final encrypted = await cipher.openEncrypted(candidatePath, key: key);
        try {
          await verifyCandidate(encrypted, encrypted: true);
        } finally {
          await encrypted.close();
        }
        swapSource = candidatePath;
        await onPhase?.call('candidate-verified');

        // لا نُبقي نسخة نصية بعد توفر بديل مشفّر موثّق.
        await cleanupLeftovers();
        if (await storage.exists(verification.stagingPath)) {
          throw StateError('تعذّر حذف staging النصي؛ أُلغي الاستبدال');
        }
      }

      if (!await storage.exists(swapSource)) {
        throw StateError('ملف التبديل غير موجود');
      }
      final journal = File('$targetPath.restore-journal.json');
      final beforePath = '$targetPath.before-restore-$_stamp';
      // بصمة المحتوى: تمنع إعلان «اكتمل» على ملف ليس النسخة الجديدة فعلاً.
      final swapSha = await _sha256File(swapSource);
      final base = {
        // هل كان للهدف أصل؟ بدونه لا يُفرَّق انقطاع أول استعادة عن أصل مفقود.
        'hadTarget': await storage.exists(targetPath),
        'target': targetPath,
        'staging': swapSource,
        'stagingSha256': swapSha,
        'before': beforePath,
        'backupId': verification.manifest.backupId,
        'at': _stamp,
      };
      await _writeJournal(journal, {...base, 'phase': 'prepared'});
      if (await storage.exists(targetPath)) {
        await storage.rename(targetPath, beforePath);
      }
      await onPhase?.call('moved-before');
      await storage.rename(swapSource, targetPath);
      await onPhase?.call('moved-staging');
      await _writeJournal(journal, {...base, 'phase': 'done'});
      return RestoreOutcome(
        backupId: verification.manifest.backupId,
        committed: true,
        beforePath: beforePath,
      );
    });
  }

  /// استعادة بعد انهيار أثناء commit:
  /// - إن اكتمل الاستبدال (الهدف الجديد موجود والـstaging مفقود) → يُثبَّت done.
  /// - إن حُرك الأصل ولم يُثبَّت الجديد → يُعاد الأصل.
  /// - لا يُحذف أي ملف.
  Future<String> recover() =>
      DatabaseScheduler.exclusive(targetPath, _recoverImpl);

  /// للاستدعاء عند بدء التطبيق: استعادة الحالة ثم التنظيف المعلّق ثم حذف
  /// بقايا staging النصية (التوافق الخلفي: حالة الاستعادة فقط).
  Future<String> recoverAndCleanupOnStartup() async =>
      (await recoverForStartup()).restore;

  /// الاسترداد الكامل عند بدء التشغيل تحت القفل الحصري.
  ///
  /// - يعيد حالة journal الاستعادة ويستعيد سجل التنظيف الدائم.
  /// - لا يحذف القاعدة النشطة ولا نسخة التراجع ولا journal الاستعادة.
  /// - ملفات المرشّح اليتيمة (`<target>.restore-candidate-*`) تُحذف فقط بعد
  ///   انتهاء الاستعادة إلى حالة نهائية أو عدم وجود journal؛ في `needs-manual`
  ///   أو `journal-corrupt` تبقى للمراجعة اليدوية.
  /// - قابل للتكرار: الملف المحذوف/المفقود يُسقط بلا حذف ثانٍ.
  Future<StartupRecoveryReport> recoverForStartup({
    Duration lockTimeout = const Duration(seconds: 10),
  }) =>
      DatabaseScheduler.exclusive(targetPath, _recoverForStartupLocked,
          lockTimeout: lockTimeout);

  Future<StartupRecoveryReport> _recoverForStartupLocked() async {
    final restore = await _recoverImpl();
    // انقطاع بين كتابة السجل المؤقت وإعادة تسميته: المحتوى الكامل موجود في
    // `.writing`، فتُرقّى قبل الاسترداد بدل تجاهلها وفقدان قائمة التنظيف.
    final journalPath = '$targetPath.staging-cleanup.json';
    if (!await storage.exists(journalPath) &&
        await storage.exists('$journalPath.writing')) {
      await storage.rename('$journalPath.writing', journalPath);
    }
    final cleanup = await storage.exists(journalPath)
        ? await _recoverPendingCleanupLocked()
        : const StagingCleanupReport(
            deleted: [], remaining: [], refused: []);
    await cleanupLeftovers();

    final removed = <String>[];
    final remaining = <String>[];
    if (restore != 'needs-manual' && restore != 'journal-corrupt') {
      final parent = Directory(File(targetPath).parent.path);
      if (await parent.exists()) {
        final prefix = '$targetPath.restore-candidate-';
        final candidates = <String>{};
        for (final entity in parent.listSync()) {
          if (entity is File && entity.path.startsWith(prefix)) {
            candidates.add(_withoutSqliteSuffix(entity.path));
          }
        }
        for (final candidate in candidates.toList()..sort()) {
          for (final p in [..._sqliteSuffixes.map((s) => '$candidate$s'),
              candidate]) {
            try {
              await storage.delete(p);
              if (await storage.exists(p)) {
                remaining.add(p);
              } else if (p == candidate) {
                removed.add(candidate);
              }
            } catch (_) {
              remaining.add(p);
            }
          }
        }
      }
    }
    return StartupRecoveryReport(
      restore: restore,
      cleanup: cleanup,
      removedCandidates: removed,
      remainingCandidates: remaining,
    );
  }

  Future<String> _recoverImpl() async {
    final journal = File('$targetPath.restore-journal.json');
    if (!await journal.exists()) return 'no-journal';
    Map<String, dynamic> data;
    try {
      data = Map<String, dynamic>.from(
          jsonDecode(await journal.readAsString()) as Map);
    } catch (_) {
      // journal تالف: يُحفظ جانباً ولا يُحذف، ولا نخمّن أي استعادة.
      await journal.rename('$targetPath.restore-journal.json.corrupt-$_stamp');
      return 'journal-corrupt';
    }
    final phase = '${data['phase']}';
    if (phase == 'done') return 'already-done';
    if (phase == 'rolled-back') return 'already-rolled-back';

    final staging = File('${data['staging']}');
    final before = File('${data['before']}');
    final target = File('${data['target']}');

    if (await target.exists() && !await staging.exists()) {
      final expected = '${data['stagingSha256'] ?? ''}';
      if (expected.isNotEmpty && await _sha256File(target.path) != expected) {
        // الهدف الحالي ليس النسخة الجديدة (استبدال لم يكتمل/ملف خارجي).
        // نحفظه جانباً ثم نعيد الأصل إن وُجد. الاستثناء: كان للهدف أصل ولا
        // `before`، فالأرجح أنه الأصل نفسه أعاده استرداد انقطع قبل تسجيله.
        final hasBefore = await before.exists();
        if (hasBefore || data['hadTarget'] != true) {
          await target.rename('$targetPath.mismatched-$_stamp');
          await onPhase?.call('recover-moved-aside');
        }
        if (hasBefore) {
          await before.rename(target.path);
          await onPhase?.call('recover-restored');
          await _writeJournal(journal, {...data, 'phase': 'rolled-back'});
          return 'rolled-back-after-mismatch';
        }
        await _writeJournal(journal, {...data, 'phase': 'needs-manual'});
        return 'needs-manual';
      }
      await _writeJournal(journal, {...data, 'phase': 'done'});
      return 'completed-forward';
    }
    if (!await target.exists() && await before.exists()) {
      await before.rename(target.path);
      await onPhase?.call('recover-restored');
      await _writeJournal(journal, {...data, 'phase': 'rolled-back'});
      return 'rolled-back';
    }
    if (await target.exists() && await staging.exists()) {
      // لم يبدأ الاستبدال بعد.
      await _writeJournal(journal, {...data, 'phase': 'rolled-back'});
      return 'rolled-back';
    }
    if (data['hadTarget'] == false &&
        !await target.exists() &&
        !await before.exists()) {
      // لم يكن هناك أصل ولم يتم التبديل: لا شيء يُستعاد.
      await _writeJournal(journal, {...data, 'phase': 'rolled-back'});
      return 'rolled-back';
    }
    return 'needs-manual';
  }

  /// كتابة ذرّية: انقطاع أثناء الكتابة يُبقي السجل السابق كاملاً.
  static Future<void> _writeJournal(
      File journal, Map<String, dynamic> data) async {
    final writing = File('${journal.path}.writing');
    await writing.writeAsString(jsonEncode(data), flush: true);
    await writing.rename(journal.path);
  }

  static Future<String> _sha256File(String path) async {
    final digest = await Sha256().hash(await File(path).readAsBytes());
    return digest.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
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
}

/// يمرّر مفتاح جهاز الهدف إلى مسار الهجرة بلا أي كتابة إلى Secure Storage.
class _StaticKeyManager implements KeyManager {
  _StaticKeyManager(this._key);
  final List<int> _key;

  @override
  Future<List<int>?> readKey() async => _key;

  @override
  Future<void> writeKey(List<int> key) async {}

  @override
  Future<void> deleteKey() async {}
}
