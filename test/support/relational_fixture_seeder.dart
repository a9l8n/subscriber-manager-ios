// يكتب حالة M0 الاصطناعية (نفس شكلها القديم) في القاعدة العلائقية.
//
// هذا باني fixtures للاختبار فقط، وليس مستورد الإنتاج (M3).
// القاعدة: كل قيمة تُكتب في عمودها المطبع، وraw_json يحتفظ بالصف الأصلي كاملاً
// للتدقيق وللممرات الثابتة المصرّح بها فقط.
import 'dart:convert';

import 'package:sqflite/sqflite.dart';
import 'package:wakeel_app/services/finance/closed_period_compat.dart';
import 'package:wakeel_app/services/finance/finance_engine.dart';
import 'package:wakeel_app/services/finance/finance_time.dart';
import 'package:wakeel_app/services/finance/finance_values.dart';

const String _stamp = '2026-01-01T00:00:00.000Z';

const List<String> _appDocumentKeys = [
  'ftthInAppRenewals',
  'ftthExpiresSnapshot',
];

List<Map<String, dynamic>> _maps(Object? value) => value is List
    ? [
        for (final item in value)
          if (item is Map) Map<String, dynamic>.from(item)
      ]
    : const [];

double? _double(Object? value) => value is num ? value.toDouble() : null;

Future<void> seedRelationalState(
    Database db, Map<String, dynamic> state) async {
  final settings =
      Map<String, dynamic>.from((state['settings'] as Map?) ?? const {});
  final customers = _maps(state['customers']);
  final transactions = _maps(state['transactions']);
  final history = _maps(settings['ftthHistory']);
  final closed = _maps(state['closedPeriods']);

  await db.transaction((txn) async {
    for (final entry in settings.entries) {
      await txn.insert(
        'settings',
        {
          'key': entry.key,
          'value_json': jsonEncode(entry.value),
          'updated_at': _stamp,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    for (final key in _appDocumentKeys) {
      if (!settings.containsKey(key)) continue;
      await txn.insert(
        'app_documents',
        {
          'key': key,
          'value_json': jsonEncode(settings[key]),
          'updated_at': _stamp,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    var seq = 0;
    for (final customer in customers) {
      final id = '${customer['id'] ?? ''}';
      if (id.isEmpty) {
        throw StateError('عميل اصطناعي بلا معرّف — أصلح الـ fixture');
      }
      await txn.insert('subscribers', {
        'id': id,
        'portal_subscription_id': customer['portalSubscriptionId']?.toString(),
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
        'legacy_seq': seq++,
        'raw_json': jsonEncode(customer),
        'created_at': _stamp,
        'updated_at': _stamp,
      });
    }

    for (final transaction in transactions) {
      await _insertTransaction(txn, transaction,
          source: 'local', seq: seq++, origin: 'legacy');
    }
    for (final entry in history) {
      await _insertTransaction(txn, entry,
          source: 'portal', seq: seq++, origin: 'legacy');
    }

    var deletedIndex = 0;
    for (final entry in _maps(settings['deletedOps'])) {
      await txn.insert('deleted_operations', {
        'row_uid': 'deleted:$deletedIndex',
        'deleted_id': entry['id']?.toString(),
        'op_id': entry['opId']?.toString(),
        'source': entry['source']?.toString(),
        'at': entry['at']?.toString(),
        'raw_json': jsonEncode(entry),
      });
      deletedIndex++;
    }
    for (final value in (settings['deletedOpIds'] as List? ?? const [])) {
      await txn.insert(
        'deleted_operation_ids',
        {'value': '$value'},
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }

    final basis = settings['ftthDebtBase'];
    if (basis is Map) {
      for (final entry in basis.entries) {
        final value =
            entry.value is Map ? Map<String, dynamic>.from(entry.value as Map) : const {};
        await txn.insert(
          'debt_basis',
          {
            'subscription_id': '${entry.key}',
            'base_amount': _double(value['b']) ?? 0,
            'cutoff_id': (value['c'] as num?)?.toInt() ?? 0,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    }
    final mirror = settings['ftthDebts'];
    if (mirror is Map) {
      for (final entry in mirror.entries) {
        await txn.insert(
          'debt_mirror',
          {'subscription_id': '${entry.key}', 'amount': _double(entry.value) ?? 0},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    }
    final policies = settings['debtMergePolicy'];
    if (policies is Map) {
      for (final entry in policies.entries) {
        await txn.insert(
          'debt_merge_policy',
          {'subscription_id': '${entry.key}', 'policy': '${entry.value}'},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    }
    final debtOps = settings['debtOps'];
    if (debtOps is Map) {
      for (final entry in debtOps.entries) {
        final value =
            entry.value is Map ? Map<String, dynamic>.from(entry.value as Map) : const {};
        await txn.insert(
          'debt_operations',
          {
            'op_key': '${entry.key}',
            'subscriber_id': value['subscriberId']?.toString(),
            'added': _double(value['added']) ?? 0,
            'raw_json': jsonEncode(entry.value),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    }
    final intents = settings['debtIntents'];
    if (intents is Map) {
      for (final entry in intents.entries) {
        final value =
            entry.value is Map ? Map<String, dynamic>.from(entry.value as Map) : const {};
        await txn.insert(
          'debt_intents',
          {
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
            'raw_json': jsonEncode(entry.value),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    }
    final exceptions = settings['debtServiceExceptions'];
    if (exceptions is Map) {
      for (final entry in exceptions.entries) {
        await txn.insert(
          'debt_service_exceptions',
          {
            'exception_key': '${entry.key}',
            'raw_json': jsonEncode(entry.value),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    }

    var ownerIndex = 0;
    for (final entry in _maps(settings['ownerLedger'])) {
      await txn.insert('owner_entries', {
        'id': '${entry['id'] ?? 'owner:$ownerIndex'}',
        'kind': '${entry['kind'] ?? ''}',
        'amount': _double(entry['amount']) ?? 0,
        'entry_date': entry['date']?.toString(),
        'note': entry['note']?.toString(),
        'voided': entry['voided'] == null ? null : jsonEncode(entry['voided']),
        'to_card': entry['toCard'] == null ? null : jsonEncode(entry['toCard']),
        'raw_json': jsonEncode(entry),
      });
      ownerIndex++;
    }

    var closedIndex = 0;
    for (final period in closed) {
      final legacy = isLegacyClosedPeriod(period);
      final id = '${period['id'] ?? 'closed:$closedIndex'}';
      await txn.insert('closed_periods', {
        'id': id,
        'op_id': period['opId']?.toString(),
        'kind': legacy
            ? 'legacy'
            : (period['cycleFrom'] != null ? 'cycle' : 'month'),
        'month': period['month']?.toString(),
        'cycle_from': period['cycleFrom']?.toString(),
        'cycle_to': period['cycleTo']?.toString(),
        'closed_at': '${period['closedAt'] ?? _stamp}',
        for (final key in const [
          'collected',
          'expenses',
          'portalFunding',
          'activationCosts',
          'activationsAmount',
          'priorDebtCollected',
          'currentDebtCollected',
          'rebateReceived',
          'archivedDebtCollected',
          'netCashFlow',
          'previousDebtCollected',
          'subscriptionNetFlow',
          'ownerDue',
          'ownerPaid',
          'debtTotal',
        ])
          _snake(key): _double(period[key]),
        'activations': (period['activations'] as num?)?.toInt(),
        'note': period['note']?.toString(),
        'legacy': legacy ? 1 : 0,
        'raw_json': jsonEncode(period),
      });
      for (final debtor in _maps(period['debtors'])) {
        await txn.insert(
          'closed_period_debtors',
          {
            'period_id': id,
            'subscriber_id': '${debtor['id'] ?? debtor['customerId'] ?? ''}',
            'debt': _double(debtor['debt']) ?? 0,
            'raw_json': jsonEncode(debtor),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      for (final uid in (period['uids'] as List? ?? const [])) {
        await txn.insert(
          'closed_period_uids',
          {'period_id': id, 'uid': '$uid'},
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
      closedIndex++;
    }
  });
}

String _snake(String camel) => camel.replaceAllMapped(
    RegExp('[A-Z]'), (m) => '_${m.group(0)!.toLowerCase()}');

Future<void> _insertTransaction(
  DatabaseExecutor txn,
  Map<String, dynamic> t, {
  required String source,
  required int seq,
  required String origin,
}) async {
  final rowUid = 'legacy:$source:$seq';
  final type = '${t['type'] ?? ''}';
  final createdAt =
      t['createdAt'] ?? t['timestamp'] ?? t['operationDate'] ?? t['date'] ?? t['time'];
  final wall = BaghdadTime.parse(createdAt);
  final kind = finKindForTransaction(t);

  await txn.insert('transactions', {
    'row_uid': rowUid,
    'legacy_seq': seq,
    'origin': origin,
    'id': '${t['id'] ?? ''}',
    'op_id': '${t['opId'] ?? ''}',
    'kind': kind.name,
    'raw_type': type,
    'amount': t['amount'] ?? 0,
    'occurred_at_raw': createdAt?.toString(),
    'occurred_at_utc': wall?.toIso8601String(),
    'subscriber_id': t['customerId']?.toString(),
    'portal_subscription_id': t['subId']?.toString(),
    'source': source,
    'description': t['description']?.toString(),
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
    'raw_json': jsonEncode(t),
    'created_at': _stamp,
  });

  if (const {
    FinKind.payment,
    FinKind.cashActivation,
    FinKind.archivedDebt
  }.contains(kind)) {
    await txn.insert('payments', {
      'transaction_uid': rowUid,
      'payment_subject': (t['paymentSubject'] ?? t['customerId'] ?? t['subId'])
          ?.toString(),
      'funding_account': t['fundingAccount']?.toString(),
      'received_from': t['receivedFrom']?.toString(),
      'collected_by': t['collectedBy']?.toString(),
      'expected_debt': _double(t['expectedDebt']),
      'archive_cycle_id': t['archiveCycleId']?.toString(),
    });
  } else if (kind == FinKind.expense || kind == FinKind.portalFunding) {
    await txn.insert('expenses', {
      'transaction_uid': rowUid,
      'category': t['category']?.toString(),
      'vendor': t['vendor']?.toString(),
      'funding_account': t['fundingAccount']?.toString(),
    });
  } else if (kind == FinKind.rebate) {
    await txn.insert('rebates', {
      'transaction_uid': rowUid,
      'rebate_month': '${t['rebateMonth'] ?? ''}',
    });
  }
}
