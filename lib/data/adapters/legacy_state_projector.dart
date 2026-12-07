import 'dart:convert';

import '../access/read_session.dart';
import '../models/ledger_rows.dart';
import '../models/owner_rows.dart';
import '../models/subscriber_rows.dart';
import '../repositories/closed_period_repository.dart';
import '../repositories/debt_repository.dart';
import '../repositories/ledger_repository.dart';
import '../repositories/owner_repository.dart';
import '../repositories/settings_repository.dart';
import '../repositories/subscriber_repository.dart';
import 'legacy_passthrough.dart';

/// يُعيد بناء خرائط الحالة القديمة (customers/transactions/closedPeriods/settings)
/// من الجداول العلائقية، بنفس الأشكال التي يتوقعها المحرك المالي القائم.
///
/// للقراءة فقط. يُستعمل حالياً في اختبارات التكافؤ فقط، ولا يُربط بـ AppState أو الواجهة.
class LegacyStateProjector {
  const LegacyStateProjector({
    this.settings = const SettingsRepository(),
    this.subscribers = const SubscriberRepository(),
    this.ledger = const LedgerRepository(),
    this.debts = const DebtRepository(),
    this.owner = const OwnerRepository(),
    this.closedPeriods = const ClosedPeriodRepository(),
  });

  final SettingsRepository settings;
  final SubscriberRepository subscribers;
  final LedgerRepository ledger;
  final DebtRepository debts;
  final OwnerRepository owner;
  final ClosedPeriodRepository closedPeriods;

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

    final payments = await ledger.payments(s);
    final expenses = await ledger.expenses(s);
    final rebates = await ledger.rebates(s);

    final local = await ledger.localTransactions(s);
    final portal = await ledger.portalHistory(s);

    Map<String, dynamic> projected(LedgerEntryRow row) => _transactionMap(
          row,
          payment: payments[row.rowUid],
          expense: expenses[row.rowUid],
          rebate: rebates[row.rowUid],
        );

    settingsMap['ftthHistory'] = [for (final row in portal) projected(row)];
    settingsMap['ftthDebts'] = await debts.mirrorAsMap(s);
    settingsMap['ftthDebtBase'] = await debts.basisAsMap(s);
    settingsMap['debtMergePolicy'] = await debts.mergePolicyAsMap(s);
    settingsMap['debtIntents'] = await debts.intentsAsMap(s);
    settingsMap['debtOps'] = await debts.operationsAsMap(s);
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
      for (final row in await owner.entries(s)) _ownerEntryMap(row)
    ];
    settingsMap['ftthInAppRenewals'] =
        await settings.appDocumentValue(s, 'ftthInAppRenewals');
    settingsMap['ftthExpiresSnapshot'] =
        await settings.appDocumentValue(s, 'ftthExpiresSnapshot');

    return {
      'version': 1,
      'customers': [
        for (final row in await subscribers.all(s)) _customerMap(row)
      ],
      'transactions': [for (final row in local) projected(row)],
      'closedPeriods': await _closedPeriods(s),
      'settings': settingsMap,
    };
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

  Future<List<Map<String, dynamic>>> _closedPeriods(ReadSession s) async {
    final out = <Map<String, dynamic>>[];
    for (final row in await closedPeriods.all(s)) {
      if (row.kind == 'legacy') {
        // سجل تاريخي غامض: يُحفظ ويُعاد حرفياً كما كان (immutable legacy document).
        final decoded = jsonDecode(row.rawJson);
        if (decoded is Map) {
          out.add(Map<String, dynamic>.from(decoded));
        }
        continue;
      }
      final map = <String, dynamic>{
        'id': row.id,
        if (row.opId != null) 'opId': row.opId,
        if (row.month != null) 'month': row.month,
        if (row.cycleFrom != null) 'cycleFrom': row.cycleFrom,
        if (row.cycleTo != null) 'cycleTo': row.cycleTo,
        'closedAt': row.closedAt,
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
        'uids': await closedPeriods.uids(s, row.id),
        'ownerDue': row.ownerDue ?? 0,
        'ownerPaid': row.ownerPaid ?? 0,
        'note': row.note ?? '',
        'debtors': [
          for (final debtor in await closedPeriods.debtors(s, row.id))
            {
              'id': debtor.subscriberId,
              'debt': debtor.debt,
            }
        ],
        'debtTotal': row.debtTotal ?? 0,
      };
      out.add(map);
    }
    return out;
  }
}
