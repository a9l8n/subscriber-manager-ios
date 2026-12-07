import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:sqflite/sqflite.dart';

import '../../services/debt_ledger.dart';

/// بصمة سلامة مالية للنسخ والاستعادة (ليست تقريراً محاسبياً رسمياً):
/// - أرصدة المشتركين المحليين بقواعد `DebtLedger` نفسها.
/// - أرصدة البوابة بقواعد `DebtLedger.portalBalance`.
/// - مجموع الدين، ومجاميع الحركات حسب النوع، وعلامة العمليات الملتزمة.
///
/// تُخزَّن في manifest النسخة وتُعاد على قاعدة staging قبل أي استبدال.
class FinancialIntegrityFingerprint {
  const FinancialIntegrityFingerprint._();

  static double _num(Object? value) => value is num
      ? value.toDouble()
      : double.tryParse('${value ?? ''}') ?? 0;

  static Future<Map<String, dynamic>> snapshot(DatabaseExecutor db) async {
    final customers = await db.query('subscribers', orderBy: 'id ASC');
    final entries = await db.query(
      'transactions',
      where: "raw_type IN ('charge', 'income', 'waiver')",
      orderBy: 'legacy_seq ASC, row_uid ASC',
    );

    final byCustomer = <String, List<LedgerEntry>>{};
    final byPortal = <String, List<LedgerEntry>>{};
    final kindTotals = <String, double>{};
    final malformed = <String>[];
    for (final row in entries) {
      final id = '${row['id'] ?? ''}';
      final type = '${row['raw_type'] ?? ''}';
      final amount = _num(row['amount']);
      final entry = LedgerEntry(id, type, amount);
      final customer = '${row['subscriber_id'] ?? ''}';
      if (customer.isNotEmpty) {
        (byCustomer[customer] ??= []).add(entry);
      }
      final portal = '${row['portal_subscription_id'] ?? ''}';
      if (portal.isNotEmpty) {
        (byPortal[portal] ??= []).add(entry);
      }
      kindTotals[type] = (kindTotals[type] ?? 0) + amount;
    }
    for (final row in await db.query('transactions',
        where: "typeof(amount) NOT IN ('integer','real')")) {
      malformed.add('${row['row_uid']}');
    }

    final customerBalances = <String, double>{};
    final portalOfCustomer = <String, String>{};
    for (final customer in customers) {
      final id = '${customer['id']}';
      final opening = _num(customer['opening_debt']);
      final ledger = byCustomer[id] ?? const <LedgerEntry>[];
      final adjust = ((customer['ledger_version'] as num?)?.toInt() ?? 0) == 1
          ? _num(customer['ledger_adjust'])
          : DebtLedger.migrationAdjust(
              opening: opening,
              legacyDebt: _num(customer['legacy_debt']),
              entries: ledger,
            );
      customerBalances[id] = DebtLedger.customerBalance(
          opening: opening, adjust: adjust, entries: ledger);
      final portal = '${customer['portal_subscription_id'] ?? ''}'.trim();
      if (portal.isNotEmpty) portalOfCustomer[id] = portal;
    }

    final basis = {
      for (final row in await db.query('debt_basis'))
        '${row['subscription_id']}': (
          base: _num(row['base_amount']),
          cutoff: ((row['cutoff_id'] as num?) ?? 0).toInt(),
        )
    };
    final policies = {
      for (final row in await db.query('debt_merge_policy'))
        '${row['subscription_id']}': '${row['policy']}'
    };
    final portalBalances = <String, double>{};
    for (final id in {...basis.keys, ...byPortal.keys}) {
      final b = basis[id];
      final list = (byPortal[id] ?? const <LedgerEntry>[])
          .where((e) => (int.tryParse(e.id) ?? 0) > (b?.cutoff ?? 0))
          .toList();
      portalBalances[id] = DebtLedger.portalBalance(
          base: b?.base ?? 0, cutoff: b?.cutoff ?? 0, entries: list);
    }

    final subjectDebt = <String, double>{};
    final consumedPortal = <String>{};
    for (final entry in customerBalances.entries) {
      final portalId = portalOfCustomer[entry.key];
      final subject = portalId ?? entry.key;
      if (portalId != null) consumedPortal.add(portalId);
      subjectDebt[subject] = DebtLedger.totalWithPolicy(
        portal: portalId == null ? 0 : (portalBalances[portalId] ?? 0),
        customer: entry.value,
        policy: policies[subject],
      );
    }
    for (final entry in portalBalances.entries) {
      if (consumedPortal.contains(entry.key)) continue;
      subjectDebt[entry.key] =
          DebtLedger.total(portal: entry.value, customer: 0);
    }

    final operations = await db.rawQuery('''
      SELECT COUNT(*) AS committed, COALESCE(MAX(rowid), 0) AS watermark
      FROM operations WHERE status = 'committed'
    ''');
    final watermark = await db.rawQuery(
        'SELECT COALESCE(MAX(rowid), 0) AS watermark FROM operations');

    return {
      'customerBalances': _sorted(customerBalances),
      'portalBalances': _sorted(portalBalances),
      'subjectDebt': _sorted(subjectDebt),
      'totalDebt': subjectDebt.values.fold<double>(
          0, (sum, value) => sum + (value > 0 ? value : 0)),
      'kindTotals': _sorted(kindTotals),
      'ledgerEntries': entries.length,
      'malformedAmounts': malformed..sort(),
      'committedOperations':
          ((operations.first['committed'] as num?) ?? 0).toInt(),
      'committedWatermark':
          ((operations.first['watermark'] as num?) ?? 0).toInt(),
      'operationWatermark':
          ((watermark.first['watermark'] as num?) ?? 0).toInt(),
    };
  }

  static Map<String, double> _sorted(Map<String, double> input) {
    final keys = input.keys.toList()..sort();
    return {for (final key in keys) key: input[key]!};
  }

  static Future<String> compute(DatabaseExecutor db) async =>
      hash(await snapshot(db));

  static Future<String> hash(Map<String, dynamic> data) async {
    final digest = await Sha256().hash(utf8.encode(jsonEncode(_canonical(data))));
    return digest.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static Object? _canonical(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((k) => '$k').toList()..sort();
      return {for (final key in keys) key: _canonical(value[key])};
    }
    if (value is List) return [for (final item in value) _canonical(item)];
    if (value is num) return value.toDouble();
    return value;
  }
}
