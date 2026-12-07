import '../../services/finance/closed_period_compat.dart';
import '../../services/finance/finance_engine.dart';
import 'legacy_field_policy.dart';
import 'legacy_source.dart';
import 'legacy_state_view.dart';

/// تحليل مصدر قديم بلا أي كتابة: أعداد، إجماليات، تحذيرات، وجودة بيانات.
class LegacyImportAnalysis {
  const LegacyImportAnalysis({
    required this.view,
    required this.counts,
    required this.totalsByType,
    required this.warnings,
    required this.qualityFindings,
    required this.skippedSecretKeys,
    required this.malformedAmounts,
  });

  final LegacyStateView view;
  final Map<String, int> counts;

  /// مجاميع المبالغ الرقمية فقط حسب النوع الفعّال (النصوص التالفة لا تُجمع).
  final Map<String, double> totalsByType;
  final List<String> warnings;
  final List<String> qualityFindings;
  final List<String> skippedSecretKeys;
  final int malformedAmounts;

  static String effectiveType(Map<String, dynamic> t) {
    final value = t['type'] ??
        t['transactionType'] ??
        t['operationType'] ??
        t['kind'] ??
        t['action'];
    return '${value ?? ''}'.trim().toLowerCase();
  }

  static double? numericAmount(Map<String, dynamic> t) {
    final value = t['amount'] ?? t['value'] ?? t['total'] ?? t['price'];
    if (value is num) return value.toDouble();
    if (value is String) {
      final cleaned = value.replaceAll(',', '').trim();
      return double.tryParse(cleaned);
    }
    return null;
  }

  static LegacyImportAnalysis of(LegacySnapshot snapshot) {
    final view = LegacyStateView.from(snapshot.state);
    final warnings = <String>[
      for (final invalid in view.invalidItems)
        'عنصر غير صالح في ${invalid.collection}${invalid.index >= 0 ? '[$invalid.index]' : ''}: ${invalid.reason}',
      for (final key in view.unknownTopLevelKeys)
        'مفتاح أعلى غير معروف سيُحجر: $key',
    ];
    final totals = <String, double>{};
    var malformed = 0;
    final opIds = <String, int>{};
    final customerIds = <String, int>{};
    final portalIds = <String, int>{};
    var noId = 0, orphans = 0, emptyCustomerIds = 0, unknownTypes = 0;

    for (final item in view.transactions) {
      final t = item.row;
      final amount = numericAmount(t);
      if (amount == null) {
        malformed++;
      } else {
        final type = effectiveType(t);
        totals[type.isEmpty ? 'غير محدد' : type] =
            (totals[type.isEmpty ? 'غير محدد' : type] ?? 0) + amount;
      }
      final op = '${t['opId'] ?? ''}'.trim();
      if (op.isNotEmpty) opIds[op] = (opIds[op] ?? 0) + 1;
      if ('${t['id'] ?? ''}'.trim().isEmpty && op.isEmpty) noId++;
      if (item.source == 'portal' &&
          '${t['subId'] ?? ''}'.trim().startsWith('local:')) {
        orphans++;
      }
      if (finKindOf(t['type']) == FinKind.other) unknownTypes++;
    }
    for (final customer in view.customers) {
      final id = '${customer['id'] ?? ''}'.trim();
      if (id.isEmpty) {
        emptyCustomerIds++;
      } else {
        customerIds[id] = (customerIds[id] ?? 0) + 1;
      }
      final portal = '${customer['portalSubscriptionId'] ?? ''}'.trim();
      if (portal.isNotEmpty) portalIds[portal] = (portalIds[portal] ?? 0) + 1;
    }

    final duplicates = opIds.entries.where((e) => e.value > 1).length;
    final duplicateCustomers = customerIds.entries.where((e) => e.value > 1).length;
    final duplicatePortals = portalIds.entries.where((e) => e.value > 1).length;
    final legacyClosed = [
      for (final p in view.closedPeriods)
        if (isLegacyClosedPeriod(p)) p
    ].length;

    final quality = <String>[
      if (duplicates > 0) '$duplicates معرّف عملية مكرر (تاريخياً، يبقى للمراجعة)',
      if (noId > 0) '$noId حركة بلا معرّف',
      if (orphans > 0) '$orphans حركة بوابة بمعرّف محلي (يتيمة)',
      if (emptyCustomerIds > 0) '$emptyCustomerIds عميل بلا معرّف (سيُحجر)',
      if (duplicateCustomers > 0) '$duplicateCustomers معرّف عميل مكرر',
      if (duplicatePortals > 0) '$duplicatePortals اشتراك بوابة مكرر لدى أكثر من عميل',
      if (unknownTypes > 0) '$unknownTypes حركة بنوع غير معروف للمحرك',
      if (malformed > 0) '$malformed مبلغ غير رقمي (لا يُحوَّل إلى صفر)',
      if (legacyClosed > 0) '$legacyClosed شهر مقفل بالمخطط القديم',
    ];

    final secretKeys = <String>{};
    for (final key in view.settings.keys) {
      if (LegacyFieldPolicy.nonImportableSettings.contains(key) ||
          LegacyFieldPolicy.isSecretKey(key)) {
        secretKeys.add(key);
      }
    }
    void scanRow(Map<String, dynamic> row) {
      for (final key in row.keys) {
        if (LegacyFieldPolicy.isSecretKey(key)) secretKeys.add(key);
      }
    }

    for (final c in view.customers) {
      scanRow(c);
    }
    for (final t in view.transactions) {
      scanRow(t.row);
    }
    for (final p in view.closedPeriods) {
      scanRow(p);
    }

    return LegacyImportAnalysis(
      view: view,
      counts: {
        'customers': view.customers.length,
        'transactions': view.transactions.where((t) => t.source == 'local').length,
        'portalHistory':
            view.transactions.where((t) => t.source == 'portal').length,
        'closedPeriods': view.closedPeriods.length,
        'settingsKeys': view.settings.length,
        'deletedOperations': _listLength(view.settings['deletedOps']),
        'deletedOperationIds': _listLength(view.settings['deletedOpIds']),
        'debtIntents': _mapLength(view.settings['debtIntents']),
        'debtOperations': _mapLength(view.settings['debtOps']),
        'ownerEntries': _listLength(view.settings['ownerLedger']),
        'invalidItems': view.invalidItems.length,
      },
      totalsByType: totals,
      warnings: warnings,
      qualityFindings: quality,
      skippedSecretKeys: secretKeys.toList()..sort(),
      malformedAmounts: malformed,
    );
  }

  static int _listLength(Object? value) => value is List ? value.length : 0;
  static int _mapLength(Object? value) => value is Map ? value.length : 0;
}

/// تقرير الاستيراد: لا يحوي أي قيمة سرية، فقط أسماء المفاتيح المستبعدة.
class LegacyImportReport {
  const LegacyImportReport({
    required this.sourceFingerprint,
    required this.sourceSchemaVersion,
    required this.dryRun,
    required this.alreadyImported,
    required this.completed,
    required this.counts,
    required this.totalsByType,
    required this.malformedAmounts,
    required this.writtenRows,
    required this.quarantined,
    required this.unknownFields,
    required this.skippedSecretKeys,
    required this.warnings,
    required this.qualityFindings,
    this.schemaVersion,
    this.integrity,
    this.foreignKeyViolations,
    this.importRunId,
    this.error,
  });

  final String sourceFingerprint;
  final int sourceSchemaVersion;
  final bool dryRun;
  final bool alreadyImported;
  final bool completed;
  final Map<String, int> counts;
  final Map<String, double> totalsByType;
  final int malformedAmounts;
  final Map<String, int> writtenRows;
  final Map<String, int> quarantined;
  final int unknownFields;
  final List<String> skippedSecretKeys;
  final List<String> warnings;
  final List<String> qualityFindings;
  final int? schemaVersion;
  final String? integrity;
  final int? foreignKeyViolations;
  final int? importRunId;
  final String? error;

  Map<String, dynamic> toJson() => {
        'sourceFingerprint': sourceFingerprint,
        'sourceSchemaVersion': sourceSchemaVersion,
        'dryRun': dryRun,
        'alreadyImported': alreadyImported,
        'completed': completed,
        'counts': counts,
        'totalsByType': totalsByType,
        'malformedAmounts': malformedAmounts,
        'writtenRows': writtenRows,
        'quarantined': quarantined,
        'unknownFields': unknownFields,
        'skippedSecretKeys': skippedSecretKeys,
        'warnings': warnings,
        'qualityFindings': qualityFindings,
        if (schemaVersion != null) 'schemaVersion': schemaVersion,
        if (integrity != null) 'integrity': integrity,
        if (foreignKeyViolations != null)
          'foreignKeyViolations': foreignKeyViolations,
        if (importRunId != null) 'importRunId': importRunId,
        if (error != null) 'error': error,
      };

  String describe() {
    final b = StringBuffer()
      ..writeln(dryRun
          ? 'تقرير استيراد جاف (لم تُكتب أي بيانات)'
          : alreadyImported
              ? 'النسخة مستوردة مسبقاً — لم تُكتب بيانات جديدة'
              : 'تقرير استيراد منفّذ')
      ..writeln('بصمة المصدر: $sourceFingerprint (مخطط قديم v$sourceSchemaVersion)')
      ..writeln('السجلات: ${counts.entries.map((e) => '${e.key}=${e.value}').join(' · ')}')
      ..writeln('الإجماليات حسب النوع (د.ع): '
          '${totalsByType.entries.map((e) => '${e.key}=${e.value.toStringAsFixed(2)}').join(' · ')}');
    if (malformedAmounts > 0) {
      b.writeln('مبالغ غير رقمية لم تُجمع: $malformedAmounts');
    }
    if (writtenRows.isNotEmpty) {
      b.writeln('الصفوف المكتوبة: '
          '${writtenRows.entries.map((e) => '${e.key}=${e.value}').join(' · ')}');
    }
    if (quarantined.isNotEmpty) {
      b.writeln('محجور (محفوظ للمراجعة): '
          '${quarantined.entries.map((e) => '${e.key}=${e.value}').join(' · ')}');
    }
    if (unknownFields > 0) b.writeln('حقول غير معروفة محفوظة: $unknownFields');
    if (skippedSecretKeys.isNotEmpty) {
      b.writeln('مفاتيح سرية مستبعدة (بلا قيم): ${skippedSecretKeys.join(', ')}');
    }
    for (final w in warnings) {
      b.writeln('تحذير: $w');
    }
    for (final q in qualityFindings) {
      b.writeln('جودة البيانات: $q');
    }
    if (integrity != null) b.writeln('integrity_check: $integrity');
    if (foreignKeyViolations != null) {
      b.writeln('foreign_key_check: $foreignKeyViolations مخالفة');
    }
    if (schemaVersion != null) b.writeln('إصدار المخطط بعد: v$schemaVersion');
    if (error != null) b.writeln('الخطأ: $error');
    return b.toString();
  }
}
