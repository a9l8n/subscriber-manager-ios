import 'dart:convert';

import '../../services/debt_ledger.dart';
import '../../services/finance/owner_ledger.dart';
import '../db/unit_of_work.dart';
import 'auxiliary_write_repositories.dart';
import 'closed_period_write_repository.dart';
import 'debt_write_repository.dart';
import 'ledger_write_repository.dart';
import 'owner_write_repository.dart';
import 'settings_write_repository.dart';
import 'subscriber_write_repository.dart';
import 'write_errors.dart';

/// جلسة كتابة واحدة داخل `UnitOfWork`: كل المستودعات تشترك في نفس المعاملة،
/// وأي خطأ يُلغي كل شيء.
class FinancialWriteSession {
  FinancialWriteSession(this.operation);

  final UnitOfWorkTxn operation;

  late final LedgerWriteRepository ledger = LedgerWriteRepository(operation);
  late final SubscriberWriteRepository subscribers =
      SubscriberWriteRepository(operation);
  late final SettingsWriteRepository settings = SettingsWriteRepository(operation);
  late final DebtWriteRepository debts = DebtWriteRepository(operation);
  late final OwnerWriteRepository owner = OwnerWriteRepository(operation);
  late final ClosedPeriodWriteRepository closedPeriods =
      ClosedPeriodWriteRepository(operation);
  late final OntWriteRepository ont = OntWriteRepository(operation);
  late final WhatsappWriteRepository whatsapp = WhatsappWriteRepository(operation);
  late final NotificationWriteRepository notifications =
      NotificationWriteRepository(operation);
  late final AuditWriteRepository audit = AuditWriteRepository(operation);

  static const _ledgerTypes = ['charge', 'income', 'waiver'];

  static double _toDouble(Object? value) => value is num
      ? value.toDouble()
      : double.tryParse('${value ?? ''}') ?? 0;

  Future<List<LedgerEntry>> _entries(String column, String value) async {
    final rows = await operation.rawQuery(
      '''
      SELECT id, raw_type, amount
      FROM transactions
      WHERE $column = ? AND raw_type IN (?, ?, ?)
      ORDER BY legacy_seq ASC, row_uid ASC
      ''',
      [value, ..._ledgerTypes],
    );
    return [
      for (final row in rows)
        LedgerEntry('${row['id']}', '${row['raw_type']}', _toDouble(row['amount'])),
    ];
  }

  /// رصيد العميل المحلي بنفس قواعد DebtLedger تماماً (حارس داخل المعاملة).
  Future<double> customerBalance(String subscriberId) async {
    final rows = await operation.query('subscribers',
        where: 'id = ?', whereArgs: [subscriberId], limit: 1);
    if (rows.isEmpty) throw StateError('مشترك غير موجود: $subscriberId');
    final row = rows.first;
    final opening = (row['opening_debt'] as num?)?.toDouble() ?? 0;
    final entries = await _entries('subscriber_id', subscriberId);
    final adjust = (row['ledger_version'] as num?)?.toInt() == 1
        ? ((row['ledger_adjust'] as num?)?.toDouble() ?? 0)
        : DebtLedger.migrationAdjust(
            opening: opening,
            legacyDebt: (row['legacy_debt'] as num?)?.toDouble() ?? 0,
            entries: entries,
          );
    return DebtLedger.customerBalance(
        opening: opening, adjust: adjust, entries: entries);
  }

  Future<void> requireCustomerBalance(
    String subscriberId, {
    required double expected,
    double tolerance = 0.0001,
  }) async {
    final actual = await customerBalance(subscriberId);
    if ((actual - expected).abs() > tolerance) {
      throw StaleBalanceException(
          subject: 'customer:$subscriberId', expected: expected, actual: actual);
    }
  }

  /// رصيد البوابة بنفس قواعد DebtLedger.portalBalance.
  Future<double> portalBalance(String subscriptionId) async {
    final rows = await operation.rawQuery(
      'SELECT base_amount, cutoff_id FROM debt_basis WHERE subscription_id = ? LIMIT 1',
      [subscriptionId],
    );
    final base = rows.isEmpty ? 0.0 : (rows.first['base_amount'] as num).toDouble();
    final cutoff = rows.isEmpty ? 0 : (rows.first['cutoff_id'] as num).toInt();
    final entries = (await _entries(
            'portal_subscription_id', subscriptionId))
        .where((e) => (int.tryParse(e.id) ?? 0) > cutoff)
        .toList();
    return DebtLedger.portalBalance(base: base, cutoff: cutoff, entries: entries);
  }

  Future<void> requirePortalBalance(
    String subscriptionId, {
    required double expected,
    double tolerance = 0.0001,
  }) async {
    final actual = await portalBalance(subscriptionId);
    if ((actual - expected).abs() > tolerance) {
      throw StaleBalanceException(
          subject: 'portal:$subscriptionId', expected: expected, actual: actual);
    }
  }

  /// عميل محلي واحد مطابق لاشتراك البوابة أو للمعرّف المحلي (بلا مطابقة اسم).
  /// عند أكثر من مطابقة يرفض بدل تخمين عميل قد يكون خاطئاً.
  Future<String?> localCustomerIdFor(String subjectId) async {
    final rows = await operation.rawQuery(
      'SELECT DISTINCT id FROM subscribers '
      'WHERE portal_subscription_id = ? OR id = ? ORDER BY id ASC',
      [subjectId, subjectId],
    );
    if (rows.length > 1) {
      throw AmbiguousSubscriberException(
          subjectId, [for (final row in rows) '${row['id']}']);
    }
    return rows.isEmpty ? null : '${rows.first['id']}';
  }

  /// إجمالي الدين المعروض (مخزن البوابة + العميل المحلي بسياسة الدمج).
  Future<double> totalDebtFor(String subjectId) async {
    final customerId = await localCustomerIdFor(subjectId);
    var customer = 0.0;
    if (customerId != null) {
      try {
        customer = await customerBalance(customerId);
      } on StateError {
        customer = 0;
      }
    }
    final portal = await portalBalance(subjectId);
    final policyRows = await operation.rawQuery(
      'SELECT policy FROM debt_merge_policy WHERE subscription_id = ? LIMIT 1',
      [subjectId],
    );
    final policy = policyRows.isEmpty ? null : '${policyRows.first['policy']}';
    return DebtLedger.totalWithPolicy(
        portal: portal, customer: customer, policy: policy);
  }

  Future<void> requireTotalDebt(
    String subjectId, {
    required double expected,
    double tolerance = 0.0001,
  }) async {
    final actual = await totalDebtFor(subjectId);
    if ((actual - expected).abs() > tolerance) {
      throw StaleBalanceException(
          subject: 'total:$subjectId', expected: expected, actual: actual);
    }
  }

  /// ملخص المالك من الحركات المخزّنة (نفس OwnerLedger القائم).
  Future<OwnerSummary> ownerSummary() async {
    final rows = await operation.query('owner_entries', orderBy: 'rowid ASC');
    Object? scalar(Object? value) {
      if (value == null) return null;
      try {
        return jsonDecode('$value');
      } catch (_) {
        return value;
      }
    }

    return OwnerLedger.summarize([
      for (final row in rows)
        {
          'id': '${row['id'] ?? ''}',
          'kind': '${row['kind'] ?? ''}',
          'amount': row['amount'],
          'date': row['entry_date'],
          'note': row['note'],
          if (row['voided'] != null) 'voided': scalar(row['voided']),
          if (row['to_card'] != null) 'toCard': scalar(row['to_card']),
          if (row['cash_affected'] != null)
            'cashAffected': scalar(row['cash_affected']),
        }
    ]);
  }
}
