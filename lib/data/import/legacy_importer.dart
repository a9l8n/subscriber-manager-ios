import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../access/read_session.dart';
import '../adapters/legacy_state_projector.dart';
import '../db/migration_catalog.dart';
import '../db/migration_runner.dart';
import '../db/unit_of_work.dart';
import 'legacy_completeness.dart';
import 'legacy_import_report.dart';
import 'legacy_source.dart';
import 'relational_state_writer.dart';

class LegacyImportException implements Exception {
  final String message;
  const LegacyImportException(this.message);
  @override
  String toString() => 'LegacyImportException($message)';
}

/// الهدف يحتوي استيراداً سابقاً من نسخة مصدر مختلفة.
class ConflictingLegacySnapshot extends LegacyImportException {
  final String existing;
  final String incoming;
  const ConflictingLegacySnapshot({required this.existing, required this.incoming})
      : super('الهدف يحتوي استيراداً من نسخة مصدر مختلفة: $existing != $incoming');
}

/// الهدف فيه بيانات مالية بلا سجل استيراد مطابق.
class TargetDatabaseNotEmpty extends LegacyImportException {
  const TargetDatabaseNotEmpty()
      : super('قاعدة الهدف تحتوي بيانات مالية بلا استيراد مطابق؛ ارفض بدل الكتابة فوقها');
}

/// فشل تحقق بعد الكتابة: تُلغى المعاملة كاملة.
class LegacyImportValidationException extends LegacyImportException {
  final List<String> details;
  const LegacyImportValidationException(String message,
      {this.details = const []})
      : super(message);
  @override
  String toString() =>
      'LegacyImportValidationException($message${details.isEmpty ? '' : ': ${details.join(' · ')}'})';
}

/// يستورد حالة التطبيق القديمة من قاعدة قديمة **للقراءة فقط** إلى القاعدة العلائقية.
///
/// الضمانات:
/// - المصدر لا يُفتح للكتابة ولا يُعدَّل.
/// - كل الكتابة في معاملة واحدة: أي فشل = تراجع كامل.
/// - نفس البصمة = لا تكرار؛ بصمة مختلفة على هدف مستورد = رفض.
/// - تحقق بعد الكتابة: سلامة، مفاتيح أجنبية، إصدار، أعداد، إجماليات، إكمال غير مالي.
class LegacyImporter {
  LegacyImporter({
    required this.source,
    required this.target,
    this.writer = const RelationalStateWriter(),
    this.onProgress,
  });

  final LegacySource source;
  final Database target;
  final RelationalStateWriter writer;
  final void Function(String stage, int done, int total)? onProgress;

  static const String _opPrefix = 'legacy-import:';

  Future<LegacyImportReport> dryRun({String? expectedFingerprint}) async {
    final snapshot = await source.readSnapshot();
    if (expectedFingerprint != null &&
        snapshot.fingerprint != expectedFingerprint) {
      throw LegacySourceChanged(expectedFingerprint, snapshot.fingerprint);
    }
    final analysis = LegacyImportAnalysis.of(snapshot);
    return _report(snapshot, analysis, dryRun: true, completed: false);
  }

  Future<LegacyImportReport> run({String? expectedFingerprint}) async {
    final snapshot = await source.readSnapshot();
    if (expectedFingerprint != null &&
        snapshot.fingerprint != expectedFingerprint) {
      throw LegacySourceChanged(expectedFingerprint, snapshot.fingerprint);
    }
    final analysis = LegacyImportAnalysis.of(snapshot);

    await MigrationRunner(db: target, migrations: kMigrations).run();

    final runs = await target.query('import_runs', orderBy: 'id ASC');
    final completed =
        runs.where((r) => '${r['status']}' == 'completed').toList();
    final matching = completed
        .where((r) => '${r['source_fingerprint']}' == snapshot.fingerprint)
        .toList();
    if (matching.isNotEmpty) {
      return _report(snapshot, analysis,
          dryRun: false,
          alreadyImported: true,
          completed: true,
          importRunId: (matching.first['id'] as num?)?.toInt());
    }
    if (completed.isNotEmpty) {
      throw ConflictingLegacySnapshot(
        existing: '${completed.first['source_fingerprint']}',
        incoming: snapshot.fingerprint,
      );
    }
    if (await _hasFinancialData()) {
      throw const TargetDatabaseNotEmpty();
    }

    WriteStats? stats;
    int? runId;
    String? integrity;
    int? foreignKeyViolations;
    final extraWarnings = <String>[];

    await UnitOfWork(target).run((txn) async {
      await txn.claimOperation(
        opId: '$_opPrefix${snapshot.fingerprint}',
        kind: 'legacy_import',
        payloadHash: snapshot.fingerprint,
        source: 'import',
      );
      stats = await writer.write(
        txn.raw,
        snapshot.state,
        sourceFingerprint: snapshot.fingerprint,
        onProgress: onProgress,
      );
      final check = await _validate(txn.raw, snapshot, analysis, stats!);
      integrity = check.integrity;
      foreignKeyViolations = check.foreignKeyViolations;
      extraWarnings.addAll(check.warnings);

      final preliminary = _report(
        snapshot,
        analysis,
        dryRun: false,
        completed: true,
        writtenRows: stats!.rows,
        quarantined: stats!.quarantined,
        unknownFields: stats!.unknownFields,
        schemaVersion: check.schemaVersion,
        integrity: integrity,
        foreignKeyViolations: foreignKeyViolations,
        extraWarnings: check.warnings,
      );
      runId = await txn.insert('import_runs', {
        'source_fingerprint': snapshot.fingerprint,
        'source_version': '${snapshot.schemaVersion}',
        'started_at': DateTime.now().toUtc().toIso8601String(),
        'completed_at': DateTime.now().toUtc().toIso8601String(),
        'status': 'completed',
        'report_json': jsonEncode(preliminary.toJson()),
      });
      await txn.completeOperation('$_opPrefix${snapshot.fingerprint}',
          resultJson: jsonEncode({'importRun': runId}));
    });

    final report = _report(
      snapshot,
      analysis,
      dryRun: false,
      completed: true,
      writtenRows: stats!.rows,
      quarantined: stats!.quarantined,
      unknownFields: stats!.unknownFields,
      schemaVersion: kMigrations.last.version,
      integrity: integrity,
      foreignKeyViolations: foreignKeyViolations,
      importRunId: runId,
      extraWarnings: extraWarnings,
    );
    return report;
  }

  Future<bool> _hasFinancialData() async {
    for (final table in const [
      'subscribers',
      'transactions',
      'owner_entries',
      'closed_periods',
      'debt_intents',
      'deleted_operations',
    ]) {
      final rows = await target.rawQuery('SELECT COUNT(*) AS n FROM $table');
      if (((rows.first['n'] as num?) ?? 0).toInt() > 0) return true;
    }
    return false;
  }

  Future<_Validation> _validate(
    DatabaseExecutor db,
    LegacySnapshot snapshot,
    LegacyImportAnalysis analysis,
    WriteStats stats,
  ) async {
    final warnings = <String>[];

    final integrityRows = await db.rawQuery('PRAGMA integrity_check');
    final integrity = integrityRows.isEmpty
        ? 'unknown'
        : '${integrityRows.first.values.first}';
    if (integrity.toLowerCase() != 'ok') {
      throw LegacyImportValidationException('integrity_check فشل: $integrity');
    }

    final fkRows = await db.rawQuery('PRAGMA foreign_key_check');
    if (fkRows.isNotEmpty) {
      throw LegacyImportValidationException(
          'foreign_key_check: ${fkRows.length} مخالفة');
    }

    final versionRows = await db.rawQuery('PRAGMA user_version');
    final schemaVersion =
        ((versionRows.first.values.first as num?) ?? 0).toInt();
    if (schemaVersion != kMigrations.last.version) {
      throw LegacyImportValidationException(
          'إصدار المخطط $schemaVersion != ${kMigrations.last.version}');
    }

    // الأعداد: لا ينقص عدد الحركات إلا بمقدار ما حُجر صراحةً.
    final txCount = await _count(db, 'transactions');
    final sourceTx = analysis.counts['transactions']! +
        analysis.counts['portalHistory']!;
    final quarantinedTx = stats.quarantined['transaction'] ?? 0;
    if (txCount < sourceTx - quarantinedTx) {
      throw LegacyImportValidationException(
          'عدد الحركات $txCount أقل من المصدر $sourceTx (محجور $quarantinedTx)');
    }

    // الإجماليات الرقمية حسب النوع.
    final targetTotals = <String, double>{};
    for (final row in await db.rawQuery('''
      SELECT raw_type AS t, SUM(amount) AS s FROM transactions
      WHERE typeof(amount) IN ('integer', 'real') GROUP BY raw_type
    ''')) {
      targetTotals['${row['t']}'] = ((row['s'] as num?) ?? 0).toDouble();
    }
    for (final entry in analysis.totalsByType.entries) {
      final actual = targetTotals[entry.key] ?? 0;
      if ((actual - entry.value).abs() > 0.0001) {
        throw LegacyImportValidationException(
            'إجمالي النوع ${entry.key} مختلف: $actual != ${entry.value}');
      }
    }

    // الإكمال غير المالي: كل حقل مصدر يجب أن يظهر في الإسقاط (أو يكون محجوراً صراحة).
    final projected =
        await const LegacyStateProjector().project(ReadSession.inExecutor(db));
    final missing = LegacyCompleteness.missing(snapshot.state, projected);
    if (missing.isNotEmpty) {
      final toleratedEntities = {
        for (final entry in stats.quarantined.entries)
          if (entry.value > 0) _pairEntityFor(entry.key)
      };
      final fatal = missing.where((m) {
        final entity = m.split('.').first;
        return !toleratedEntities.contains(entity);
      }).toList();
      if (fatal.isNotEmpty) {
        throw LegacyImportValidationException(
            'حقول غير مالية ناقصة بعد الاستيراد',
            details: fatal.take(20).toList());
      }
      warnings.addAll(
          missing.take(20).map((m) => 'حقل محجور صراحةً: $m'));
    }

    return _Validation(
      integrity: integrity,
      foreignKeyViolations: fkRows.length,
      schemaVersion: schemaVersion,
      warnings: warnings,
    );
  }

  static Future<int> _count(DatabaseExecutor db, String table) async =>
      (((await db.rawQuery('SELECT COUNT(*) AS n FROM $table')).first['n']
                  as num?) ??
              0)
          .toInt();

  static String _pairEntityFor(String quarantineEntity) => switch (quarantineEntity) {
        'customer' => 'customer',
        'closedPeriod' => 'closedPeriod',
        'closedPeriodDebtor' => 'closedPeriodDebtor',
        'ownerEntry' => 'ownerEntry',
        'debtIntent' => 'debtIntent',
        'debtOp' => 'debtOperation',
        'topLevel' => 'topLevel',
        _ => 'transaction',
      };

  LegacyImportReport _report(
    LegacySnapshot snapshot,
    LegacyImportAnalysis analysis, {
    required bool dryRun,
    bool alreadyImported = false,
    required bool completed,
    Map<String, int> writtenRows = const {},
    Map<String, int> quarantined = const {},
    int unknownFields = 0,
    int? schemaVersion,
    String? integrity,
    int? foreignKeyViolations,
    int? importRunId,
    String? error,
    List<String> extraWarnings = const [],
  }) =>
      LegacyImportReport(
        sourceFingerprint: snapshot.fingerprint,
        sourceSchemaVersion: snapshot.schemaVersion,
        dryRun: dryRun,
        alreadyImported: alreadyImported,
        completed: completed,
        counts: analysis.counts,
        totalsByType: analysis.totalsByType,
        malformedAmounts: analysis.malformedAmounts,
        writtenRows: writtenRows,
        quarantined: quarantined,
        unknownFields: unknownFields,
        skippedSecretKeys: analysis.skippedSecretKeys,
        warnings: [...analysis.warnings, ...extraWarnings],
        qualityFindings: analysis.qualityFindings,
        schemaVersion: schemaVersion,
        integrity: integrity,
        foreignKeyViolations: foreignKeyViolations,
        importRunId: importRunId,
        error: error,
      );
}

class _Validation {
  const _Validation({
    required this.integrity,
    required this.foreignKeyViolations,
    required this.schemaVersion,
    required this.warnings,
  });
  final String integrity;
  final int foreignKeyViolations;
  final int schemaVersion;
  final List<String> warnings;
}
