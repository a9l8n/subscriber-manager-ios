import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../services/finance/closed_period_compat.dart';
import '../../services/finance/finance_engine.dart';
import '../../services/finance/finance_time.dart';
import '../../services/finance/finance_values.dart';

import 'legacy_field_policy.dart';
import 'legacy_state_view.dart';

class WriteStats {
  final Map<String, int> rows;
  final Map<String, int> quarantined;
  final int unknownFields;
  final List<String> skippedSecretKeys;

  const WriteStats({
    required this.rows,
    required this.quarantined,
    required this.unknownFields,
    required this.skippedSecretKeys,
  });

  int get totalQuarantined =>
      quarantined.values.fold(0, (sum, value) => sum + value);
}

/// يكتب حالة قديمة واحدة داخل معاملة قائمة.
///
/// لا يحذف شيئاً، ولا يعدّل صفاً موجوداً في القاعدة القديمة، ويحفظ:
/// - كل سجل صالح بمعرّفه وترتيبه.
/// - الحقول غير المعروفة في `legacy_unknown_fields`.
/// - أي سجل يتعذّر إدراجه (تكرار/معرّف فارغ) في `import_quarantine` حرفياً.
/// - الأسرار لا تُخزَّن ولا تُطبع.
class RelationalStateWriter {
  const RelationalStateWriter();

  static const String _stamp = '2026-01-01T00:00:00.000Z';

  Future<WriteStats> write(
    DatabaseExecutor db,
    Map<String, dynamic> state, {
    required String sourceFingerprint,
    void Function(String stage, int done, int total)? onProgress,
  }) async {
    final rows = <String, int>{};
    final quarantined = <String, int>{};
    final skippedSecrets = <String>{};
    var unknownCount = 0;

    void count(String key) => rows[key] = (rows[key] ?? 0) + 1;

    Future<void> quarantine(String entity, int index, String reason,
        Map<String, dynamic> raw) async {
      quarantined[entity] = (quarantined[entity] ?? 0) + 1;
      await db.insert('import_quarantine', {
        'import_fingerprint': sourceFingerprint,
        'entity': entity,
        'legacy_index': index,
        'reason': reason,
        'raw_json': jsonEncode(_scrubSecrets(raw)),
      });
    }

    Future<void> writeUnknown(
        String entity, String rowKey, Map<String, Object?> unknown) async {
      for (final entry in unknown.entries) {
        await db.insert(
          'legacy_unknown_fields',
          {
            'entity': entity,
            'row_key': rowKey,
            'field': entry.key,
            'value_json': jsonEncode(entry.value),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        unknownCount++;
      }
    }

    final view = LegacyStateView.from(state);
    final customers = view.customers;
    final closedPeriods = view.closedPeriods;
    final settings = view.settings;

    for (final invalid in view.invalidItems) {
      await quarantine(invalid.collection, invalid.index, invalid.reason, {
        'legacyValue': invalid.value,
      });
    }
    for (final key in view.unknownTopLevelKeys) {
      await quarantine('topLevel', -1, 'مفتاح أعلى غير معروف', {
        key: state[key],
      });
    }

    // ── المشتركون ──
    var customerIndex = 0;
    for (final customer in customers) {
      final id = '${customer['id'] ?? ''}'.trim();
      if (id.isEmpty) {
        await quarantine('customer', customerIndex++, 'معرّف فارغ', customer);
        continue;
      }
      final unknown = LegacyFieldPolicy.extractUnknown(customer,
          known: LegacyFieldPolicy.customerKnown);
      try {
        await db.insert('subscribers', {
          'id': id,
          'portal_subscription_id':
              customer['portalSubscriptionId']?.toString(),
          'username': (customer['username'] ??
                  customer['user'] ??
                  customer['profile'])
              ?.toString(),
          'name': (customer['name'] ?? customer['firstname'])?.toString(),
          'phone': (customer['phone'] ?? customer['line'])?.toString(),
          'opening_debt': _double(customer['openingDebt']) ?? 0,
          'ledger_adjust': _double(customer['ledgerAdjust']) ?? 0,
          'ledger_version': (customer['ledgerV'] as num?)?.toInt() ?? 0,
          'legacy_debt': _double(customer['debt']) ?? 0,
          'suspended': readFinanceFlag(customer['suspended']) == true ? 1 : 0,
          'legacy_seq': customerIndex,
          'raw_json': jsonEncode(_scrubSecrets(customer)),
          'created_at': _stamp,
          'updated_at': _stamp,
        });
        await writeUnknown('customer', id, unknown);
        count('customers');
      } on DatabaseException catch (error) {
        await quarantine('customer', customerIndex,
            'تعارض مفتاح: ${error.getResultCode()}', customer);
      }
      customerIndex++;
    }

    // ── الحركات (المخزنان) بالترتيب الأصلي ──
    final totalTransactions = view.transactions.length;
    for (final item in view.transactions) {
      onProgress?.call('transaction', item.seq + 1, totalTransactions);
      await _writeTransaction(
        db,
        item.row,
        source: item.source,
        seq: item.seq,
        index: item.seq,
        entity: 'transaction',
        quarantine: quarantine,
        writeUnknown: writeUnknown,
        count: count,
      );
    }

    // ── المحذوفات المعتمدة ──
    var deletedIndex = 0;
    for (final entry in _list(settings['deletedOps'])) {
      final rowUid = 'deleted:$deletedIndex';
      try {
        await db.insert('deleted_operations', {
          'row_uid': rowUid,
          'deleted_id': entry['id']?.toString(),
          'op_id': entry['opId']?.toString(),
          'source': entry['source']?.toString(),
          'at': entry['at']?.toString(),
          'raw_json': jsonEncode(_scrubSecrets(entry)),
        });
        count('deletedOperations');
      } on DatabaseException catch (error) {
        await quarantine('deletedOp', deletedIndex,
            'تعارض مفتاح: ${error.getResultCode()}', entry);
      }
      deletedIndex++;
    }
    for (final value in _rawList(settings['deletedOpIds'])) {
      try {
        await db.insert(
            'deleted_operation_ids', {'value': '$value'});
        count('deletedOperationIds');
      } on DatabaseException {
        // مكرر حرفياً: موجود أصلاً، لا فقدان.
      }
    }

    // ── أرصدة الترحيل والسياسة ──
    final basis = _map(settings['ftthDebtBase']);
    for (final entry in basis.entries) {
      final value = _map(entry.value);
      await db.insert(
        'debt_basis',
        {
          'subscription_id': '${entry.key}',
          'base_amount': _double(value['b']) ?? 0,
          'cutoff_id': (value['c'] as num?)?.toInt() ?? 0,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      count('debtBasis');
    }
    final mirror = _map(settings['ftthDebts']);
    for (final entry in mirror.entries) {
      await db.insert(
        'debt_mirror',
        {'subscription_id': '${entry.key}', 'amount': _double(entry.value) ?? 0},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      count('debtMirror');
    }
    final policies = _map(settings['debtMergePolicy']);
    for (final entry in policies.entries) {
      await db.insert(
        'debt_merge_policy',
        {'subscription_id': '${entry.key}', 'policy': '${entry.value}'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      count('debtMergePolicy');
    }

    // ── سجل عمليات الدين ──
    var debtOpIndex = 0;
    for (final entry in _map(settings['debtOps']).entries) {
      final value = _map(entry.value);
      final unknown = LegacyFieldPolicy.extractUnknown(value,
          known: LegacyFieldPolicy.debtOperationKnown);
      try {
        await db.insert('debt_operations', {
          'op_key': '${entry.key}',
          'subscriber_id': value['subscriberId']?.toString(),
          'added': _double(value['added']) ?? 0,
          'raw_json': jsonEncode(_scrubSecrets(value)),
        });
        await writeUnknown('debt_operation', '${entry.key}', unknown);
        count('debtOperations');
      } on DatabaseException catch (error) {
        await quarantine('debtOp', debtOpIndex,
            'تعارض مفتاح: ${error.getResultCode()}', value);
      }
      debtOpIndex++;
    }

    // ── نوايا التفعيل ──
    var intentIndex = 0;
    for (final entry in _map(settings['debtIntents']).entries) {
      final value = _map(entry.value);
      final unknown = LegacyFieldPolicy.extractUnknown(value,
          known: LegacyFieldPolicy.debtIntentKnown);
      try {
        await db.insert('debt_intents', {
          'op_id': '${entry.key}',
          'subscriber_id': '${value['id'] ?? ''}',
          'amount': _double(value['amount']) ?? 0,
          'charge_note': value['chargeNote']?.toString(),
          'pay_note': value['payNote']?.toString(),
          'portal_cost': _double(value['portalCost']),
          'paid': readFinanceFlag(value['paid']) == true ? 1 : 0,
          'status': '${value['status'] ?? 'pending'}',
          'reason': value['reason']?.toString(),
          'source': value['source']?.toString(),
          'end_before': value['endBefore']?.toString(),
          'confirmed_at': value['confirmedAt']?.toString(),
          'created_at': '${value['at'] ?? _stamp}',
          'updated_at': '${value['updatedAt'] ?? value['at'] ?? _stamp}',
          'raw_json': jsonEncode(_scrubSecrets(value)),
        });
        await writeUnknown('debt_intent', '${entry.key}', unknown);
        count('debtIntents');
      } on DatabaseException catch (error) {
        await quarantine('debtIntent', intentIndex,
            'تعارض مفتاح: ${error.getResultCode()}', value);
      }
      intentIndex++;
    }

    // ── استثناءات خدمة الدين ──
    for (final entry in _map(settings['debtServiceExceptions']).entries) {
      final value = _map(entry.value);
      final unknown = LegacyFieldPolicy.extractUnknown(value, known: const {});
      await db.insert(
        'debt_service_exceptions',
        {
          'exception_key': '${entry.key}',
          'raw_json': jsonEncode(_scrubSecrets(value)),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await writeUnknown('debt_service_exception', '${entry.key}', unknown);
      count('debtServiceExceptions');
    }

    // ── دفتر المالك ──
    var ownerIndex = 0;
    for (final entry in _list(settings['ownerLedger'])) {
      final id = '${entry['id'] ?? 'owner:$ownerIndex'}';
      final unknown =
          LegacyFieldPolicy.extractUnknown(entry, known: LegacyFieldPolicy.ownerEntryKnown);
      try {
        await db.insert('owner_entries', {
          'id': id,
          'kind': '${entry['kind'] ?? ''}',
          'amount': _double(entry['amount']) ?? 0,
          'entry_date': entry['date']?.toString(),
          'note': entry['note']?.toString(),
          'voided': entry['voided'] == null ? null : jsonEncode(entry['voided']),
          'to_card': entry['toCard'] == null ? null : jsonEncode(entry['toCard']),
          'raw_json': jsonEncode(_scrubSecrets(entry)),
        });
        await writeUnknown('owner_entry', id, unknown);
        count('ownerEntries');
      } on DatabaseException catch (error) {
        await quarantine('ownerEntry', ownerIndex,
            'تعارض مفتاح: ${error.getResultCode()}', entry);
      }
      ownerIndex++;
    }

    // ── الدورات المقفلة ──
    var periodIndex = 0;
    for (final period in closedPeriods) {
      final id = '${period['id'] ?? ''}'.trim();
      if (id.isEmpty) {
        await quarantine('closedPeriod', periodIndex++, 'معرّف فارغ', period);
        continue;
      }
      final legacy = isLegacyClosedPeriod(period);
      final unknown = LegacyFieldPolicy.extractUnknown(period,
          known: LegacyFieldPolicy.closedPeriodKnown);
      try {
        await db.insert('closed_periods', {
          'id': id,
          'op_id': period['opId']?.toString(),
          'kind': legacy
              ? 'legacy'
              : (period['cycleFrom'] != null ? 'cycle' : 'month'),
          'month': period['month']?.toString(),
          'cycle_from': period['cycleFrom']?.toString(),
          'cycle_to': period['cycleTo']?.toString(),
          'closed_at': '${period['closedAt'] ?? ''}',
          for (final key in const [
            'collected', 'expenses', 'portalFunding', 'activationCosts',
            'activationsAmount', 'priorDebtCollected', 'currentDebtCollected',
            'rebateReceived', 'archivedDebtCollected', 'netCashFlow',
            'previousDebtCollected', 'subscriptionNetFlow', 'ownerDue',
            'ownerPaid', 'debtTotal',
          ])
            _snake(key): _double(period[key]),
          'activations': (period['activations'] as num?)?.toInt(),
          'note': period['note']?.toString(),
          'legacy': legacy ? 1 : 0,
          'raw_json': jsonEncode(_scrubSecrets(period)),
        });
        await writeUnknown('closed_period', id, unknown);
        count('closedPeriods');

        var debtorIndex = 0;
        Future<void> debtor(Object? raw, String keyName) async {
          final index = debtorIndex++;
          final d = _map(raw);
          final sid = '${d[keyName] ?? d['id'] ?? d['customerId'] ?? ''}'.trim();
          if (sid.isEmpty) {
            await quarantine('closedPeriodDebtor', index, 'معرّف مدين فارغ', d);
            return;
          }
          final existing = await db.query('closed_period_debtors',
              where: 'period_id = ? AND subscriber_id = ?',
              whereArgs: [id, sid],
              limit: 1);
          final debt = _double(d['debt']) ?? 0;
          if (existing.isNotEmpty) {
            if (_double(existing.first['debt']) == debt) return;
            await quarantine(
                'closedPeriodDebtor', index, 'مدين مكرر برصيد مختلف', d);
            return;
          }
          await db.insert('closed_period_debtors', {
            'period_id': id,
            'subscriber_id': sid,
            'debt': debt,
            'name': d['name']?.toString(),
            'raw_json': jsonEncode(_scrubSecrets(d)),
          });
          count('closedPeriodDebtors');
        }

        for (final d in _list(period['debtors'])) {
          await debtor(d, 'id');
        }
        for (final d in _list(period['debts'])) {
          await debtor(d, 'customerId');
        }
        for (final uid in _rawList(period['uids'])) {
          try {
            await db.insert('closed_period_uids',
                {'period_id': id, 'uid': '$uid'});
            count('closedPeriodUids');
          } on DatabaseException {
            // uid مكرر حرفياً داخل نفس الدورة: لا فقدان.
          }
        }
      } on DatabaseException catch (error) {
        await quarantine('closedPeriod', periodIndex,
            'تعارض مفتاح: ${error.getResultCode()}', period);
      }
      periodIndex++;
    }

    // ── الإعدادات غير المملوكة لجداول ──
    const tableOwnedSettings = {
      'ftthHistory', 'ftthDebts', 'ftthDebtBase', 'debtMergePolicy',
      'debtIntents', 'debtOps', 'debtServiceExceptions', 'ownerLedger',
      'deletedOps', 'deletedOpIds', 'ftthInAppRenewals', 'ftthExpiresSnapshot',
    };
    for (final entry in settings.entries) {
      if (LegacyFieldPolicy.nonImportableSettings.contains(entry.key) ||
          LegacyFieldPolicy.isSecretKey(entry.key)) {
        skippedSecrets.add(entry.key);
        continue;
      }
      if (tableOwnedSettings.contains(entry.key)) continue;
      await db.insert(
        'settings',
        {
          'key': entry.key,
          'value_json': jsonEncode(entry.value),
          'updated_at': _stamp,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      count('settings');
    }
    for (final key in const ['ftthInAppRenewals', 'ftthExpiresSnapshot']) {
      if (!settings.containsKey(key)) continue;
      await db.insert(
        'app_documents',
        {
          'key': key,
          'value_json': jsonEncode(settings[key]),
          'updated_at': _stamp,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      count('appDocuments');
    }

    return WriteStats(
      rows: rows,
      quarantined: quarantined,
      unknownFields: unknownCount,
      skippedSecretKeys: skippedSecrets.toList()..sort(),
    );
  }

  Future<bool> _writeTransaction(
    DatabaseExecutor db,
    Map<String, dynamic> t, {
    required String source,
    required int seq,
    required int index,
    required String entity,
    required Future<void> Function(
            String, int, String, Map<String, dynamic>) quarantine,
    required Future<void> Function(
            String, String, Map<String, Object?>) writeUnknown,
    required void Function(String) count,
  }) async {
    final rowUid = 'legacy:$source:$seq';
    final type = _firstText([
      t['type'], t['transactionType'], t['operationType'], t['kind'],
      t['action'],
    ]);
    final amount = t['amount'] ?? t['value'] ?? t['total'] ?? t['price'] ?? 0;
    final createdAt = t['createdAt'] ??
        t['timestamp'] ??
        t['operationDate'] ??
        t['date'] ??
        t['time'];
    final wall = BaghdadTime.parse(createdAt);
    final customerId = _firstText([
      t['customerId'], t['clientId'], t['subscriberId'], t['customer_id'],
      t['subscriber_id'],
    ]);
    final subId = _firstText([t['subId'], t['subscriptionId']]);
    final unknown = LegacyFieldPolicy.extractUnknown(t,
        known: LegacyFieldPolicy.transactionKnown);
    try {
      await db.insert('transactions', {
        'row_uid': rowUid,
        'legacy_seq': seq,
        'origin': 'legacy',
        'id': '${t['id'] ?? ''}',
        'op_id': '${t['opId'] ?? ''}',
        'kind': finKindForTransaction(t).name,
        'raw_type': type,
        'amount': amount,
        'occurred_at_raw': createdAt?.toString(),
        'occurred_at_utc': wall?.toIso8601String(),
        'subscriber_id': customerId.isEmpty ? null : customerId,
        'portal_subscription_id': subId.isEmpty ? null : subId,
        'source': source,
        'description': _firstText([t['description'], t['note']]),
        'funding_account': t['fundingAccount']?.toString(),
        'archive_cycle_id': t['archiveCycleId']?.toString(),
        'archive_subject': t['archiveSubject']?.toString(),
        'prior_debt_payment': t['priorDebtPayment'] == null
            ? null
            : (readFinanceFlag(t['priorDebtPayment']) == true ? 1 : 0),
        'removed': readFinanceFlag(t['removed']) == true ? 1 : 0,
        'rebate_month': t['rebateMonth']?.toString(),
        'category': t['category']?.toString(),
        'work_kind': t['workKind']?.toString(),
        'work_month': t['workMonth']?.toString(),
        'work_ref': t['workRef']?.toString(),
        'item_name': t['itemName']?.toString(),
        'sale_price': _double(t['salePrice']),
        'capital_part': _double(t['capitalPart']),
        'work_expense_category': t['workExpenseCategory']?.toString(),
        'work_subscriber': t['workSubscriber']?.toString(),
        'raw_json': jsonEncode(_scrubSecrets(t)),
        'created_at': _stamp,
      });
      await writeUnknown('transaction', rowUid, unknown);
      count(source == 'portal' ? 'portalHistory' : 'transactions');

      final kind = finKindForTransaction(t);
      if (const {
        FinKind.payment,
        FinKind.cashActivation,
        FinKind.archivedDebt,
      }.contains(kind)) {
        final explicit = '${t['paymentSubject'] ?? ''}'.trim();
        final paymentSubject = explicit.isNotEmpty
            ? explicit
            : (customerId.isNotEmpty
                ? customerId
                : (subId.isNotEmpty ? subId : null));
        await db.insert('payments', {
          'transaction_uid': rowUid,
          'payment_subject': paymentSubject,
          'funding_account': t['fundingAccount']?.toString(),
          'received_from': t['receivedFrom']?.toString(),
          'collected_by': t['collectedBy']?.toString(),
          'expected_debt': _double(t['expectedDebt']),
          'archive_cycle_id': t['archiveCycleId']?.toString(),
        });
        count('payments');
      } else if (kind == FinKind.expense || kind == FinKind.portalFunding) {
        await db.insert('expenses', {
          'transaction_uid': rowUid,
          'category': t['category']?.toString(),
          'vendor': t['vendor']?.toString(),
          'funding_account': t['fundingAccount']?.toString(),
        });
        count('expenses');
      } else if (kind == FinKind.rebate) {
        await db.insert('rebates', {
          'transaction_uid': rowUid,
          'rebate_month': '${t['rebateMonth'] ?? ''}',
        });
        count('rebates');
      }
      return true;
    } on DatabaseException catch (error) {
      await quarantine(entity, index,
          'تعارض مفتاح: ${error.getResultCode()}', t);
      return false;
    }
  }

  static List<Map<String, dynamic>> _list(Object? value) => value is List
      ? [
          for (final item in value)
            if (item is Map) Map<String, dynamic>.from(item)
        ]
      : const [];

  /// قائمة خام (قد تكون نصوصاً أو أرقاماً) بخلاف [_list] التي تُبقي الخرائط فقط.
  static List<Object?> _rawList(Object? value) =>
      value is List ? List<Object?>.from(value) : const [];

  static Map<String, dynamic> _map(Object? value) =>
      value is Map ? Map<String, dynamic>.from(value) : const {};

  static double? _double(Object? value) => value is num ? value.toDouble() : null;

  static String _firstText(List<Object?> values) {
    for (final value in values) {
      if (value == null) continue;
      final text = value is Map ? _firstText(value.values.toList()) : '$value';
      if (text.trim().isNotEmpty && text != 'null') return text.trim();
    }
    return '';
  }

  static String _snake(String camel) => camel.replaceAllMapped(
      RegExp('[A-Z]'), (m) => '_${m.group(0)!.toLowerCase()}');

  /// يحذف أي مفتاح يشبه سرّاً من أي عمق قبل التخزين.
  static Object? _scrubSecrets(Object? value) {
    if (value is Map) {
      return {
        for (final entry in value.entries)
          if (!LegacyFieldPolicy.isSecretKey('${entry.key}'))
            '${entry.key}': _scrubSecrets(entry.value)
      };
    }
    if (value is List) return [for (final item in value) _scrubSecrets(item)];
    return value;
  }
}
