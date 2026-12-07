// بيانات مالية اصطناعية بالكامل لاختبارات التكافؤ المالي.
//
// القواعد:
// - لا أسماء أو أرقام هواتف أو معرّفات حقيقية، ولا أي اتصال بالشبكة أو بالبوابة.
// - كل باني يُرجع خريطة جديدة في كل استدعاء حتى لا تتلوّث الحالة بين الاختبارات.
// - الأشكال هنا تطابق أشكال الحالة القديمة (customers/transactions/closedPeriods/settings)
//   حتى يمكن استيرادها عبر مسار الاستيراد الحقيقي نفسه.

const String _at = '2026-01-10T10:00:00+03:00';
const String _at2 = '2026-02-05T09:30:00+03:00';

Map<String, dynamic> _customer(
  String id, {
  String portal = '',
  String username = '',
  String name = '',
  String phone = '',
  double opening = 0,
  double adjust = 0,
  int? ledgerV,
  double debt = 0,
}) =>
    {
      'id': id,
      'portalSubscriptionId': portal,
      'username': username,
      'name': name,
      'phone': phone,
      'openingDebt': opening,
      'ledgerAdjust': adjust,
      if (ledgerV != null) 'ledgerV': ledgerV,
      'debt': debt,
    };

Map<String, dynamic> _tx(
  String id,
  String type,
  double amount, {
  String opId = '',
  String customerId = '',
  String subId = '',
  String at = _at,
  String note = '',
  Map<String, dynamic> extra = const {},
}) =>
    {
      'id': id,
      'type': type,
      'amount': amount,
      'createdAt': at,
      if (opId.isNotEmpty) 'opId': opId,
      if (customerId.isNotEmpty) 'customerId': customerId,
      if (subId.isNotEmpty) 'subId': subId,
      if (note.isNotEmpty) 'description': note,
      ...extra,
    };

Map<String, dynamic> _state({
  List<Map<String, dynamic>> customers = const [],
  List<Map<String, dynamic>> transactions = const [],
  List<Map<String, dynamic>> closedPeriods = const [],
  Map<String, dynamic> settings = const {},
}) =>
    {
      'version': 1,
      'customers': customers,
      'transactions': transactions,
      'closedPeriods': closedPeriods,
      'settings': settings,
    };

// ───────── الحالات ─────────

Map<String, dynamic> _empty() => _state();

Map<String, dynamic> _localLedger() => _state(
      customers: [
        _customer('C1',
            portal: 'S1',
            username: 'sub1',
            name: 'مشترك تجريبي 1',
            phone: '0000000001',
            ledgerV: 1),
        _customer('C2',
            portal: 'S2',
            username: 'sub2',
            name: 'مشترك تجريبي 2',
            phone: '0000000002',
            opening: 12000,
            ledgerV: 1),
        _customer('C3',
            username: 'credit1', name: 'مشترك تجريبي 3', ledgerV: 1),
      ],
      transactions: [
        _tx('T1', 'charge', 35000,
            opId: 'op-1', customerId: 'C1', note: 'استحقاق اشتراك'),
        _tx('T2', 'income', 10000,
            opId: 'op-2', customerId: 'C1', note: 'تسديد'),
        _tx('T3', 'waiver', 5000,
            opId: 'op-3', customerId: 'C1', note: 'إعفاء'),
        _tx('T4', 'income', 2000,
            opId: 'op-4', customerId: 'C2', note: 'تسديد جزئي'),
        _tx('T5', 'income', 5000,
            opId: 'op-5', customerId: 'C3', note: 'دفع مقدّم'),
      ],
    );

Map<String, dynamic> _portalOnly() => _state(settings: {
      'ftthHistory': [
        _tx('101', 'charge', 35000, subId: 'S1', note: 'استحقاق بوابة'),
        _tx('102', 'income', 20000, subId: 'S1', note: 'تسديد بوابة'),
        _tx('40', 'income', 3000, subId: 'S2', note: 'قديمة ضمن القاعدة'),
        _tx('60', 'charge', 15000, subId: 'S2', note: 'بعد القاعدة'),
      ],
      'ftthDebtBase': {
        'S1': {'b': 5000, 'c': 100},
        'S2': {'b': 7000, 'c': 50},
      },
      'ftthDebts': {'S1': 20000, 'S2': 10000},
    });

Map<String, dynamic> _mixedOverlap() => _state(
      customers: [
        _customer('C1',
            portal: 'S1', username: 'sub1', opening: 30000, ledgerV: 1),
      ],
      settings: {
        'ftthHistory': [
          _tx('201', 'charge', 30000, subId: 'S1', note: 'دين بوابة'),
        ],
      },
    );

Map<String, dynamic> _mergePolicyCustomer() => _state(
      customers: [
        _customer('C1',
            portal: 'S1', username: 'sub1', opening: 30000, ledgerV: 1),
      ],
      settings: {
        'ftthHistory': [
          _tx('201', 'charge', 30000, subId: 'S1', note: 'دين بوابة'),
        ],
        'debtMergePolicy': {'S1': 'customer'},
      },
    );

Map<String, dynamic> _duplicatesAndConflicts() => _state(
      customers: [
        _customer('C1', portal: 'S1', username: 'sub1', ledgerV: 1),
      ],
      transactions: [
        _tx('T20', 'income', 5000,
            opId: 'same-op', customerId: 'C1', note: 'مكررة عبر المخزنين'),
        _tx('X1', 'income', 1000, customerId: 'C1'),
        _tx('X2', 'income', 2000, customerId: 'C1'),
      ],
      settings: {
        'ftthHistory': [
          _tx('T20', 'income', 5000,
              opId: 'same-op', subId: 'S1', note: 'مكررة عبر المخزنين'),
          _tx('X1', 'income', 1000, subId: 'S1'),
          _tx('X2', 'income', 3000, subId: 'S1'),
        ],
      },
    );

Map<String, dynamic> _noIdRows() => _state(
      customers: [
        _customer('C1', portal: 'S1', username: 'sub1', ledgerV: 1),
      ],
      transactions: [
        _tx('', 'income', 1000,
            customerId: 'C1', note: 'بلا معرّف', at: _at),
        _tx('', 'income', 1000,
            customerId: 'C1', note: 'بلا معرّف', at: _at),
        _tx('', 'charge', 500,
            opId: 'op-legit', customerId: 'C1', at: _at),
      ],
    );

Map<String, dynamic> _orphanPortal() => _state(settings: {
      'ftthHistory': [
        _tx('300', 'charge', 7000,
            subId: 'local:C9', note: 'حركة بوابة بمعرّف محلي'),
      ],
    });

Map<String, dynamic> _adjustments() => _state(
      customers: [
        _customer('C1', portal: 'S1', username: 'sub1', ledgerV: 1),
      ],
      transactions: [
        _tx('A1', 'charge', 1000,
            opId: 'adj-c', customerId: 'C1', note: 'تعديل الدين'),
        _tx('A2', 'waiver', 500,
            opId: 'adj-w', customerId: 'C1', note: 'تعديل الدين'),
        _tx('A3', 'charge', 2000,
            opId: 'ord-c', customerId: 'C1', note: 'استحقاق عادي'),
        _tx('A4', 'waiver', 300,
            opId: 'ord-w', customerId: 'C1', note: 'إعفاء عادي'),
      ],
    );

Map<String, dynamic> _activationPaired() => _state(
      customers: [
        _customer('C1', portal: 'S1', username: 'sub1', ledgerV: 1),
      ],
      transactions: [
        _tx('AC1', 'charge', 25000,
            opId: 'ac-charge',
            customerId: 'C1',
            at: '2026-01-10T10:00:00+03:00',
            note: 'إضافة دين مقترنة'),
        _tx('AC2', 'activation_debt', 25000,
            opId: 'ac-act',
            customerId: 'C1',
            at: '2026-01-10T10:03:00+03:00',
            note: 'تفعيل بدين'),
      ],
    );

Map<String, dynamic> _activationUnpaired() => _state(
      customers: [
        _customer('C1', portal: 'S1', username: 'sub1', ledgerV: 1),
      ],
      transactions: [
        _tx('AU1', 'activation_debt', 25000,
            opId: 'au-act', customerId: 'C1', note: 'تفعيل بدين بلا إضافة'),
        _tx('AU2', 'charge', 20000,
            opId: 'au-charge', customerId: 'C1', note: 'مبلغ مختلف'),
      ],
    );

Map<String, dynamic> _archivedDebtAndRebate() => _state(
      customers: [
        _customer('C1', portal: 'S1', username: 'sub1', ledgerV: 1),
      ],
      transactions: [
        _tx('AR1', 'income', 15000,
            opId: 'ar-pay',
            customerId: 'C1',
            note: 'تسديد دين مؤرشف',
            extra: {
              'archiveCycleId': 'cycle-2026-01-01',
              'archiveSubject': 'S1',
            }),
        _tx('AR2', 'income', 5000,
            opId: 'ar-pay2', customerId: 'C1', note: 'تسديد عادي'),
        _tx('R1', 'rebate', 10000,
            opId: 'reb-1',
            customerId: 'C1',
            at: _at2,
            note: 'راجع الشركة',
            extra: {'rebateMonth': '2026-01'}),
        _tx('R2', 'rebate', 5000,
            opId: 'reb-2',
            customerId: 'C1',
            at: _at2,
            note: 'راجع الشركة',
            extra: {'rebateMonth': '2026-02'}),
      ],
    );

Map<String, dynamic> _closedPeriods() => _state(
      customers: [
        _customer('C1', portal: 'S1', username: 'sub1', ledgerV: 1),
      ],
      transactions: [
        _tx('CP1', 'income', 10000,
            opId: 'cp-pay', customerId: 'C1', at: '2026-01-15T12:00:00+03:00'),
      ],
      closedPeriods: [
        {
          'id': 'cycle-2026-01-01T00:00:00.000Z',
          'opId': 'cycle-op-1',
          'month': '2026-01',
          'cycleFrom': '2026-01-01T00:00:00.000Z',
          'cycleTo': '2026-02-01T00:00:00.000Z',
          'closedAt': '2026-02-01T00:00:01.000Z',
          'collected': 10000,
          'expenses': 2000,
          'portalFunding': 1000,
          'activationCosts': 500,
          'activations': 2,
          'activationsAmount': 70000,
          'priorDebtCollected': 3000,
          'currentDebtCollected': 7000,
          'rebateReceived': 500,
          'archivedDebtCollected': 1000,
          'netCashFlow': 6500,
          'previousDebtCollected': 4000,
          'subscriptionNetFlow': 7000,
          'uids': ['cp-pay', 'cp-other'],
          'ownerDue': 5000,
          'ownerPaid': 4000,
          'note': 'إقفال تجريبي',
          'debtors': [
            {'id': 'S1', 'name': 'مشترك تجريبي 1', 'debt': 20000},
          ],
          'debtTotal': 20000,
        },
        {
          'id': 'legacy-period-1',
          'label': 'حساب قديم تجريبي',
          'from': '2025-12-01',
          'to': '2025-12-20',
          'summary': {
            'income': 7000,
            'expense': 300,
            'net': 6700,
            'debt': 25000,
          },
          'debts': [
            {'customerId': 'C1', 'name': 'مشترك تجريبي 1', 'debt': 25000},
          ],
        },
      ],
    );

Map<String, dynamic> _ownerAndIntents() => _state(
      customers: [
        _customer('C1', portal: 'S1', username: 'sub1', ledgerV: 1),
      ],
      settings: {
        'ownerLedger': [
          {'id': 'O1', 'kind': 'openingCash', 'amount': 50000},
          {'id': 'O2', 'kind': 'capitalIn', 'amount': 100000},
          {'id': 'O3', 'kind': 'withdrawal', 'amount': 20000},
          {'id': 'O4', 'kind': 'cashToCard', 'amount': 5000},
          {'id': 'O5', 'kind': 'capitalIn', 'amount': 99999, 'voided': true},
        ],
        'debtIntents': {
          'int-pending': {
            'id': 'S1',
            'amount': 25000,
            'status': 'pending',
            'at': '2026-01-10T10:00:00.000Z',
          },
          'int-review': {
            'id': 'S1',
            'amount': 30000,
            'status': 'review',
            'reason': 'مراجعة تجريبية',
            'at': '2026-01-11T10:00:00.000Z',
          },
          'int-recovered': {
            'id': 'S1',
            'amount': 15000,
            'status': 'recovered',
            'source': 'manual',
            'at': '2026-01-12T10:00:00.000Z',
          },
          'int-dismissed': {
            'id': 'S1',
            'amount': 9000,
            'status': 'dismissed',
            'reason': 'أُغلقت تجريبياً',
            'at': '2026-01-13T10:00:00.000Z',
          },
        },
      },
    );

Map<String, dynamic> _tombstones() => _state(
      customers: [
        _customer('C1', portal: 'S1', username: 'sub1', ledgerV: 1),
      ],
      transactions: [
        _tx('T30', 'income', 5000, customerId: 'C1', note: 'محذوفة معتمدة'),
        _tx('T31', 'charge', 7000, customerId: 'C1', note: 'محذوفة بالمعرّف'),
        _tx('T32', 'income', 2000, customerId: 'C1', note: 'باقية'),
      ],
      settings: {
        'deletedOps': [
          {'id': 'T30', 'opId': 'op-del', 'source': 'local'},
        ],
        'deletedOpIds': ['T31'],
      },
    );

Map<String, dynamic> _settingsAndFlags() => _state(
      customers: [
        _customer('C1', portal: 'S1', username: 'sub1', ledgerV: 1),
      ],
      transactions: [
        _tx('SF1', 'income', 4000, opId: 'sf-pay', customerId: 'C1'),
      ],
      settings: {
        'prices': {'Basic': 35000, 'Plus': 50000},
        'defaultPlanPrice': 35000,
        'messageTemplates': {'debtPayment': 'واصلنا {amount} د.ع'},
        'subscriptionPeriod': 'calendarMonth',
        'rebatePerActivationIqd': 2500,
        'ftthInAppRenewals': {'S1': '2026-01-10T10:00:00.000Z'},
        'suspendedSubscriptionIds': ['S1'],
        'debtPromises': {
          'S1': {'d': '2026-01-20', 'n': 'مشترك تجريبي 1'},
        },
        'ticketSnapshot': {
          'TKT-1': {'s': 'open', 'u': '2026-01-10T10:00:00.000Z'},
        },
        'auditCorrections': {
          'audit-2026-12-03-v1': {
            'at': '2026-01-10T10:00:00.000Z',
            'before': {'S1': 1000},
            'after': {'S1': 2000},
          },
        },
      },
    );

/// اسم الحالة → باني حالة جديدة. الترتيب ثابت لثبات الملفات الذهبية.
final Map<String, Map<String, dynamic> Function()> financialFixtures = {
  'empty': _empty,
  'local_ledger': _localLedger,
  'portal_only': _portalOnly,
  'mixed_overlap': _mixedOverlap,
  'merge_policy_customer': _mergePolicyCustomer,
  'duplicates_and_conflicts': _duplicatesAndConflicts,
  'no_id_rows': _noIdRows,
  'orphan_portal': _orphanPortal,
  'adjustments': _adjustments,
  'activation_paired': _activationPaired,
  'activation_unpaired': _activationUnpaired,
  'archived_debt_and_rebate': _archivedDebtAndRebate,
  'closed_periods': _closedPeriods,
  'owner_and_intents': _ownerAndIntents,
  'tombstones': _tombstones,
  'settings_and_flags': _settingsAndFlags,
};
