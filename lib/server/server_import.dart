import 'dart:convert';
import 'dart:io';

import 'package:sqflite/sqflite.dart';

import '../data/crypto/server_database_encryption.dart';
import '../data/db/unit_of_work.dart';
import '../data/import/legacy_import_report.dart';
import '../data/import/legacy_importer.dart';
import '../data/import/legacy_source.dart';
import '../data/import/milano_json_importer.dart';
import '../data/import/non_financial_cache_importer.dart';
import 'reminder_generator.dart';
import 'wa_dispatcher.dart';

/// رفض نقل قبل المساس بقاعدة السيرفر.
class ServerImportRefused implements Exception {
  const ServerImportRefused(this.code);

  /// `plaintext-target` أو `source-is-target` أو `unmigrated-ledger` أو
  /// `milano-json`.
  final String code;

  @override
  String toString() => 'ServerImportRefused: $code';
}

/// أعداد فقط: لا أسماء ولا أرقام ولا مبالغ في ناتج الأمر.
class ServerImportResult {
  const ServerImportResult({
    required this.applied,
    required this.fingerprint,
    required this.counts,
    required this.warnings,
    this.alreadyImported = false,
    this.heldMessages = 0,
  });

  final bool applied;
  final bool alreadyImported;
  final String fingerprint;
  final Map<String, int> counts;
  final int warnings;
  final int heldMessages;
}

/// نقل بيانات التطبيق القديم إلى قاعدة السيرفر **المشفّرة** والسيرفر متوقف
/// (المستدعي يمسك قفله).
///
/// - المصدر يُقرأ فقط ولا يُعدَّل.
/// - بلا `apply` لا تُكتب ولا تُنشأ أي قاعدة هدف.
/// - البيانات المالية ذرّية عبر `LegacyImporter` نفسه ويرفض هدفاً فيه غيرها.
///   ملف الواتساب وكاش الشبكة معاملة ثانية؛ إعادة التشغيل تكملها بلا تكرار.
/// - رسائل المصدر المنتظرة قد يكون التطبيق أرسلها: تُحجز للمراجعة، والجدولة
///   والتذكيرات تبقى متوقفة.
class ServerImport {
  ServerImport({required this.encryption, DateTime Function()? now})
      : _now = now ?? DateTime.now;

  final ServerDatabaseEncryption encryption;
  final DateTime Function() _now;

  Future<ServerImportResult> run({
    required String sourcePath,
    required String databasePath,
    String? milanoJsonPath,
    bool apply = false,
  }) async {
    if (File(sourcePath).absolute.path.toLowerCase() ==
        File(databasePath).absolute.path.toLowerCase()) {
      throw const ServerImportRefused('source-is-target');
    }
    final source = LegacySource(sourcePath);
    final snapshot = await source.readSnapshot();
    _requireMigratedLedger(snapshot.state);
    final analysis = LegacyImportAnalysis.of(snapshot);

    // الملف الاختياري يُقرأ قبل أي كتابة: تلفه يوقف النقل كله.
    Map<String, dynamic>? milano;
    var milanoFingerprint = '';
    if (milanoJsonPath != null) {
      try {
        final bytes = await File(milanoJsonPath).readAsBytes();
        milano = Map<String, dynamic>.from(
            jsonDecode(utf8.decode(bytes)) as Map);
        milanoFingerprint = await LegacySource.sha256Hex(bytes);
      } catch (_) {
        throw const ServerImportRefused('milano-json');
      }
    }
    final counts = Map<String, int>.from(analysis.counts);
    if (!apply) {
      return ServerImportResult(
        applied: false,
        fingerprint: snapshot.fingerprint,
        counts: counts,
        warnings: analysis.warnings.length,
      );
    }

    if (await ServerDatabaseEncryption.inspect(databasePath) ==
        ServerDatabaseState.plaintext) {
      throw const ServerImportRefused('plaintext-target');
    }
    final database = await encryption.open(databasePath);
    try {
      final db = database.db;
      final report = await LegacyImporter(source: source, target: db)
          .run(expectedFingerprint: snapshot.fingerprint);
      final settings = snapshot.state['settings'] is Map
          ? Map<String, dynamic>.from(snapshot.state['settings'] as Map)
          : <String, dynamic>{};
      final held = await UnitOfWork(db).run((txn) async {
        const caches = NonFinancialCacheImporter();
        await caches.importNetworkCaches(txn.raw, settings, now: _now());
        await caches.importSignalCache(txn.raw, settings['signalCache'],
            fingerprint: snapshot.fingerprint, now: _now());
        if (milano != null) {
          await const MilanoJsonImporter().import(txn.raw, milano,
              fingerprint: milanoFingerprint, now: _now());
        }
        // إعادة تشغيل الأمر لا تمس طابوراً صار السيرفر يديره.
        if (report.alreadyImported) return 0;
        return _hold(txn);
      });
      return ServerImportResult(
        applied: true,
        alreadyImported: report.alreadyImported,
        fingerprint: snapshot.fingerprint,
        counts: counts,
        warnings: report.warnings.length,
        heldMessages: held,
      );
    } finally {
      await database.close();
    }
  }

  Future<int> _hold(UnitOfWorkTxn txn) async {
    final stamp = _now().toUtc().toIso8601String();
    final count = await txn.update(
      'wa_outbox',
      {'status': 'needs_review', 'error': 'imported', 'updated_at': stamp},
      // أوامر الطابور القديم تصل بلا حالة؛ تظهر للمراجعة ولا تُرسل.
      where: "status IS NULL OR status IN ('queued', 'held', 'sending')",
    );
    for (final key in const [
      WaDispatcher.enabledKey,
      ReminderGenerator.enabledKey,
    ]) {
      await txn.insert(
        'wa_state',
        {'key': key, 'value_json': 'false', 'updated_at': stamp},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    return count;
  }

  /// التطبيق يثبّت أرصدته القديمة عند فتحه. مصدر لم يمر بذلك تُحسب أرصدته على
  /// السيرفر بغير ما يعرضه التطبيق، فيُرفض بدل التخمين.
  void _requireMigratedLedger(Map<String, dynamic> state) {
    Map<dynamic, dynamic> map(Object? value) => value is Map ? value : const {};
    List<dynamic> list(Object? value) => value is List ? value : const [];

    final customers = list(state['customers']).whereType<Map>();
    final unmigrated = customers.any((c) => c['ledgerV'] != 1);
    final settings = map(state['settings']);
    final basis = {for (final key in map(settings['ftthDebtBase']).keys) '$key'};
    final withHistory = {
      for (final t in list(settings['ftthHistory']).whereType<Map>())
        '${t['subId'] ?? ''}'
    };
    final orphanDebt = map(settings['ftthDebts']).entries.any((e) =>
        e.value is num &&
        (e.value as num) > 0 &&
        !basis.contains('${e.key}') &&
        !withHistory.contains('${e.key}'));
    if (unmigrated || orphanDebt) {
      throw const ServerImportRefused('unmigrated-ledger');
    }
  }
}
