import 'dart:convert';

import '../access/read_session.dart';
import '../models/ledger_rows.dart';
import '../models/owner_rows.dart';
import '../models/subscriber_rows.dart';
import '../repositories/audit_repository.dart';
import '../repositories/closed_period_repository.dart';
import '../repositories/debt_repository.dart';
import '../repositories/legacy_import_repository.dart';
import '../repositories/ledger_repository.dart';
import '../repositories/owner_repository.dart';
import '../repositories/settings_repository.dart';
import '../repositories/subscriber_repository.dart';
import 'legacy_passthrough.dart';

/// يُعيد بناء خرائط الحالة القديمة (customers/transactions/closedPeriods/settings)
/// من الجداول العلائقية، بنفس الأشكال التي يتوقعها المحرك المالي القائم.
///
/// للقراءة فقط. لا يُربط بـ AppState أو الواجهة.
class LegacyStateProjector {
  const LegacyStateProjector({
    this.settings = const SettingsRepository(),
    this.subscribers = const SubscriberRepository(),
    this.ledger = const LedgerRepository(),
    this.debts = const DebtRepository(),
    this.owner = const OwnerRepository(),
    this.closedPeriods = const ClosedPeriodRepository(),
    this.legacyImport = const LegacyImportRepository(),
    this.audit = const AuditRepository(),
  });

  final SettingsRepository settings;
  final SubscriberRepository subscribers;
  final LedgerRepository ledger;
  final DebtRepository debts;
  final OwnerRepository owner;
  final ClosedPeriodRepository closedPeriods;
  final LegacyImportRepository legacyImport;
  final AuditRepository audit;

  /// الحقول الوحيدة المسموح قراءتها من raw_json (مُعلنة في FieldOwnership).
  static const List<String> transactionPassthrough = [
    'createdAt',
    'date',
    'timestamp',
    'operationDate',
    'time',
    'note',
    'customerName',
  ];

  Future<Map<String, dynamic>> project(ReadSession s) async {
    final settingsMap = await settings.asMap(s);
    final unknown = await legacyImport.unknownFields(s);

    Map<String, dynamic> withUnknown(
        Map<String, dynamic> base, String entity, String rowKey) {
      final extra = unknown['$entity|$rowKey'];
      // الأعمدة تغلب دائماً؛ الحقول غير المعروفة تملأ الغائب فقط.
      return extra == null ? base : {...extra, ...base};
    }

    final payments = await ledger.payments(s);
    final expenses = await ledger.expenses(s);
    final rebates = await ledger.rebates(s);

    final local = await ledger.localTransactions(s);
    final portal = await ledger.portalHistory(s);

    Map<String, dynamic> projected(LedgerEntryRow row) => withUnknown(
          _transactionMap(
            row,
            payment: payments[row.rowUid],
            expense: expenses[row.rowUid],
            rebate: rebates[row.rowUid],
          ),
          'transaction',
          row.rowUid,
        );

    settingsMap['ftthHistory'] = [for (final row in portal) projected(row)];
    settingsMap['ftthDebts'] = await debts.mirrorAsMap(s);
    settingsMap['ftthDebtBase'] = await debts.basisAsMap(s);
    settingsMap['debtMergePolicy'] = await debts.mergePolicyAsMap(s);
    settingsMap['debtIntents'] = await _intents(s, unknown);
    settingsMap['debtOps'] = {
      for (final row in await debts.operations(s))
        row.opKey: {
          ...?unknown['debt_operation|${row.opKey}'],
          'added': row.added,
        },
    };
    settingsMap['deletedOps'] = [
      for (final row in await ledger.deletedOperations(s))
        {
          if (row.deletedId != null) 'id': row.deletedId,
          if (row.opId != null) 'opId': row.opId,
          if (row.source != null) 'source': row.source,
          if (row.at != null) 'at': row.at,
        }
    ];
    settingsMap['deletedOpIds'] = await ledger.deletedOperationIds(s);
    settingsMap['ownerLedger'] = [
      for (final row in await owner.entries(s))
        withUnknown(_ownerEntryMap(row), 'owner_entry', row.id)
    ];
    settingsMap['ftthInAppRenewals'] =
        await settings.appDocumentValue(s, 'ftthInAppRenewals');
    settingsMap['ftthExpiresSnapshot'] =
        await settings.appDocumentValue(s, 'ftthExpiresSnapshot');
    settingsMap['debtServiceExceptions'] = {
      for (final row in await debts.serviceExceptions(s))
        row.exceptionKey: {
          ...?unknown['debt_service_exception|${row.exceptionKey}'],
        },
    };
    // التصحيحات صارت في جدولها؛ تُعرض بالشكل القديم عند وجودها.
    final corrections = await audit.corrections(s);
    if (corrections.isNotEmpty) {
      settingsMap['auditCorrections'] = {
        for (final row in corrections) row.id: jsonDecode(row.rawJson),
      };
    }

    return {
      'version': 1,
      'customers': [
        for (final row in await subscribers.all(s))
          withUnknown(_customerMap(row), 'customer', row.id)
      ],
      'transactions': [for (final row in local) projected(row)],
      'closedPeriods': await _closedPeriods(s, unknown),
      'settings': settingsMap,
    };
  }

  Future<Map<String, Object?>> _intents(ReadSession s,
      Map<String, Map<String, Object?>> unknown) async {
    final intents = await debts.intentsAsMap(s);
    for (final key in intents.keys.toList()) {
      final extra = unknown['debt_intent|$key'];
      if (extra != null) {
        intents[key] = {...extra, ...(intents[key] as Map)};
      }
    }
    return intents;
  }

  Map<String, dynamic> _customerMap(SubscriberRow row) => {
        'id': row.id,
        if (row.portalSubscriptionId != null)
          'portalSubscriptionId': row.portalSubscriptionId,
        if (row.username != null) 'username': row.username,
        if (row.name != null) 'name': row.name,
        if (row.phone != null) 'phone': row.phone,
        'openingDebt': row.openingDebt,
        'ledgerAdjust': row.ledgerAdjust,
        if (row.ledgerVersion > 0) 'ledgerV': row.ledgerVersion,
        'debt': row.legacyDebt,
      };

  Map<String, dynamic> _ownerEntryMap(OwnerEntryRow row) => {
        'id': row.id,
        'kind': row.kind,
        'amount': row.amount,
        if (row.entryDate != null) 'date': row.entryDate,
        if (row.note != null) 'note': row.note,
        if (row.voided != null) 'voided': row.voided,
        if (row.toCard != null) 'toCard': row.toCard,
        if (row.cashAffected != null) 'cashAffected': row.cashAffected,
      };

  Map<String, dynamic> _transactionMap(
    LedgerEntryRow row, {
    PaymentRow? payment,
    ExpenseRow? expense,
    RebateRow? rebate,
  }) {
    final m = <String, dynamic>{
      'id': row.id,
      'opId': row.opId,
      'type': row.rawType,
      'amount': row.amountRaw,
      if (row.subscriberId != null) 'customerId': row.subscriberId,
      if (row.portalSubscriptionId != null) 'subId': row.portalSubscriptionId,
      if (row.description != null) 'description': row.description,
      if (row.category != null) 'category': row.category,
      if (row.fundingAccount != null) 'fundingAccount': row.fundingAccount,
      if (row.archiveCycleId != null) 'archiveCycleId': row.archiveCycleId,
      if (row.archiveSubject != null) 'archiveSubject': row.archiveSubject,
      if (row.priorDebtPayment != null)
        'priorDebtPayment': row.priorDebtPayment == 1,
      if (row.removed) 'removed': true,
      if (row.rebateMonth != null) 'rebateMonth': row.rebateMonth,
      if (row.workKind != null) 'workKind': row.workKind,
      if (row.workMonth != null) 'workMonth': row.workMonth,
      if (row.workRef != null) 'workRef': row.workRef,
      if (row.itemName != null) 'itemName': row.itemName,
      if (row.salePrice != null) 'salePrice': row.salePrice,
      if (row.capitalPart != null) 'capitalPart': row.capitalPart,
      if (row.workExpenseCategory != null)
        'workExpenseCategory': row.workExpenseCategory,
      if (row.workSubscriber != null) 'workSubscriber': row.workSubscriber,
    };
    m.addAll(LegacyPassthrough.readAll(
      row.rawJson,
      entity: 'transaction',
      fields: transactionPassthrough,
    ));
    if (payment != null) {
      if (payment.paymentSubject != null)
        m['paymentSubject'] = payment.paymentSubject;
      if (payment.receivedFrom != null) m['receivedFrom'] = payment.receivedFrom;
      if (payment.collectedBy != null) m['collectedBy'] = payment.collectedBy;
      if (payment.expectedDebt != null) m['expectedDebt'] = payment.expectedDebt;
      if (!m.containsKey('archiveCycleId') && payment.archiveCycleId != null) {
        m['archiveCycleId'] = payment.archiveCycleId;
      }
    }
    if (expense != null) {
      if (!m.containsKey('category') && expense.category != null) {
        m['category'] = expense.category;
      }
      if (expense.vendor != null) m['vendor'] = expense.vendor;
      if (!m.containsKey('fundingAccount') && expense.fundingAccount != null) {
        m['fundingAccount'] = expense.fundingAccount;
      }
    }
    if (rebate != null) m['rebateMonth'] = rebate.rebateMonth;
    return m;
  }

  Future<List<Map<String, dynamic>>> _closedPeriods(
      ReadSession s, Map<String, Map<String, Object?>> unknown) async {
    // قراءة مجمّعة بدل استعلامين لكل دورة (إزالة N+1).
    final periods = await closedPeriods.all(s);
    final debtorsByPeriod = <String, List<Map<String, Object?>>>{};
    for (final row in await s.query('closed_period_debtors',
        orderBy: 'period_id ASC, subscriber_id ASC')) {
      (debtorsByPeriod['${row['period_id']}'] ??= []).add(row);
    }
    final uidsByPeriod = <String, List<String>>{};
    for (final row in await s.query('closed_period_uids',
        orderBy: 'period_id ASC, uid ASC')) {
      (uidsByPeriod['${row['period_id']}'] ??= []).add('${row['uid']}');
    }

    final out = <Map<String, dynamic>>[];
    for (final row in periods) {
      final debtors = debtorsByPeriod[row.id] ?? const <Map<String, Object?>>[];
      final uids = uidsByPeriod[row.id] ?? const <String>[];
      final base = <String, dynamic>{
        'id': row.id,
        if (row.opId != null) 'opId': row.opId,
        if (row.month != null) 'month': row.month,
        if (row.cycleFrom != null) 'cycleFrom': row.cycleFrom,
        if (row.cycleTo != null) 'cycleTo': row.cycleTo,
        if (row.closedAt.isNotEmpty) 'closedAt': row.closedAt,
        for (final entry in <String, double?>{
          'collected': row.collected,
          'expenses': row.expenses,
          'portalFunding': row.portalFunding,
          'activationCosts': row.activationCosts,
          'activationsAmount': row.activationsAmount,
          'priorDebtCollected': row.priorDebtCollected,
          'currentDebtCollected': row.currentDebtCollected,
          'rebateReceived': row.rebateReceived,
          'archivedDebtCollected': row.archivedDebtCollected,
          'netCashFlow': row.netCashFlow,
          'previousDebtCollected': row.previousDebtCollected,
          'subscriptionNetFlow': row.subscriptionNetFlow,
        }.entries)
          if (entry.value != null) entry.key: entry.value,
        if (row.activations != null) 'activations': row.activations,
        if (uids.isNotEmpty) 'uids': uids,
        'ownerDue': row.ownerDue ?? 0,
        'ownerPaid': row.ownerPaid ?? 0,
        if (row.note != null) 'note': row.note,
        'debtTotal': row.debtTotal ?? 0,
      };
      final merged = {...?unknown['closed_period|${row.id}'], ...base};
      if (row.kind == 'legacy') {
        // الشكل القديم كان يحفظ قائمة debts؛ نعيد بناءها من الجدول مع الأسماء.
        merged['debts'] = [
          for (final debtor in debtors)
            {
              'customerId': '${debtor['subscriber_id']}',
              if (debtor['name'] != null) 'name': debtor['name'],
              'debt': debtor['debt'],
            }
        ];
      } else {
        merged['debtors'] = [
          for (final debtor in debtors)
            {
              'id': '${debtor['subscriber_id']}',
              if (debtor['name'] != null) 'name': debtor['name'],
              if (_phoneOf(debtor['raw_json']) case final String phone)
                'phone': phone,
              'debt': debtor['debt'],
            }
        ];
      }
      out.add(merged);
    }
    return out;
  }

  static String? _phoneOf(Object? raw) {
    if (raw is! String || raw.isEmpty) return null;
    try {
      final value = jsonDecode(raw);
      final phone = value is Map ? '${value['phone'] ?? ''}'.trim() : '';
      return phone.isEmpty ? null : phone;
    } catch (_) {
      return null;
    }
  }
}
