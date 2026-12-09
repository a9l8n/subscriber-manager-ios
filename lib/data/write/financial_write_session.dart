import 'dart:convert';

import '../../services/debt_ledger.dart';
import '../../services/finance/owner_ledger.dart';
import '../../services/finance/owner_reconciliation.dart' show ownerCycleKey;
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

  /// مخزنا الدين منفصلان كما في التطبيق: حركات العميل `local` وسجل البوابة `portal`.
  Future<List<LedgerEntry>> _entries(
      String column, String value, String source) async {
    final rows = await operation.rawQuery(
      '''
      SELECT id, raw_type, amount
      FROM transactions
      WHERE $column = ? AND source = ? AND raw_type IN (?, ?, ?)
      ORDER BY legacy_seq ASC, row_uid ASC
      ''',
      [value, source, ..._ledgerTypes],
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
    final entries = await _entries('subscriber_id', subscriberId, 'local');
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
            'portal_subscription_id', subscriptionId, 'portal'))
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

  /// عميل محلي واحد مطابق: بصيغة `local:<id>`، أو باشتراك البوابة أو المعرّف،
  /// ثم باسم المستخدم (نفس `_matchConfirmed` في التطبيق؛ الاسم وحده لا يكفي).
  /// تعدد المطابقة بالمعرّف يُرفض، وتعدد اسم المستخدم لا يربط أحداً.
  Future<String?> localCustomerIdFor(String subjectId,
      {String? username}) async {
    if (subjectId.startsWith('local:')) {
      final local = await operation.rawQuery(
          'SELECT id FROM subscribers WHERE id = ?', [subjectId.substring(6)]);
      return local.isEmpty ? null : '${local.first['id']}';
    }
    final rows = await operation.rawQuery(
      'SELECT DISTINCT id FROM subscribers '
      'WHERE portal_subscription_id = ? OR id = ? ORDER BY id ASC',
      [subjectId, subjectId],
    );
    if (rows.length > 1) {
      throw AmbiguousSubscriberException(
          subjectId, [for (final row in rows) '${row['id']}']);
    }
    if (rows.isNotEmpty) return '${rows.first['id']}';

    var user = (username ?? '').trim();
    if (user.isEmpty) {
      final portal = await operation.rawQuery(
          'SELECT username FROM portal_subscriptions WHERE subscription_id = ?',
          [subjectId]);
      user = portal.isEmpty ? '' : '${portal.first['username'] ?? ''}'.trim();
    }
    user = user.toLowerCase();
    if (user.isEmpty || user == 'null') return null;
    final byUser = await operation.rawQuery(
        'SELECT id FROM subscribers WHERE lower(trim(username)) = ? LIMIT 2',
        [user]);
    return byUser.length == 1 ? '${byUser.first['id']}' : null;
  }

  /// حركة دين أو قبض بنفس اختيار المخزن في التطبيق: على العميل المطابق، وإلا في
  /// سجل البوابة بمعرّف رقمي أحدث من حد قصّ القاعدة (وإلا لا تدخل الرصيد).
  Future<String> insertDebtEntry({
    required String subjectId,
    required String rowUid,
    required String opId,
    required String type,
    required double amount,
    String? username,
    String? description,
    String? fundingAccount,
    String? archiveCycleId,
    String? archiveSubject,
    bool? priorDebtPayment,
    Map<String, Object?> extras = const {},
    DateTime? occurredAt,
  }) async {
    final customerId =
        await localCustomerIdFor(subjectId, username: username);
    if (customerId == null && subjectId.startsWith('local:')) {
      throw StateError('العميل المحلي غير موجود');
    }
    final portal = customerId == null;
    return ledger.insertEntry(
      rowUid: rowUid,
      opId: opId,
      type: type,
      amount: amount,
      id: portal ? await nextPortalEntryId(subjectId) : '',
      source: portal ? 'portal' : 'local',
      subscriberId: customerId,
      portalSubscriptionId: portal ? subjectId : null,
      description: description,
      fundingAccount: fundingAccount,
      archiveCycleId: archiveCycleId,
      archiveSubject: archiveSubject,
      priorDebtPayment: priorDebtPayment,
      extras: {if (portal) 'subId': subjectId, ...extras},
      occurredAt: occurredAt,
    );
  }

  Future<String> nextPortalEntryId(String subscriptionId) async {
    final basis = await operation.rawQuery(
        'SELECT cutoff_id FROM debt_basis WHERE subscription_id = ?',
        [subscriptionId]);
    final latest = await operation.rawQuery(
        'SELECT MAX(CAST(id AS INTEGER)) AS n FROM transactions '
        "WHERE source = 'portal' AND portal_subscription_id = ?",
        [subscriptionId]);
    var next = DateTime.now().microsecondsSinceEpoch;
    for (final floor in [
      basis.isEmpty ? 0 : (basis.first['cutoff_id'] as num).toInt(),
      (latest.first['n'] as num?)?.toInt() ?? 0,
    ]) {
      if (next <= floor) next = floor + 1;
    }
    return '$next';
  }

  /// إجمالي الدين المعروض (مخزن البوابة + العميل المحلي بسياسة الدمج).
  Future<double> totalDebtFor(String subjectId, {String? username}) async {
    final customerId =
        await localCustomerIdFor(subjectId, username: username);
    var customer = 0.0;
    if (customerId != null) {
      try {
        customer = await customerBalance(customerId);
      } on StateError {
        customer = 0;
      }
    }
    // مخزن البوابة مفتاحه الاشتراك، حتى لو طُلب الرصيد بمعرّف العميل المحلي.
    var portalKey = subjectId;
    if (customerId != null && customerId == subjectId) {
      final linked = await operation.rawQuery(
          'SELECT portal_subscription_id FROM subscribers WHERE id = ?',
          [customerId]);
      final pid = linked.isEmpty
          ? ''
          : '${linked.first['portal_subscription_id'] ?? ''}'.trim();
      if (pid.isNotEmpty) portalKey = pid;
    }
    final portal = await portalBalance(portalKey);
    final policyRows = await operation.rawQuery(
      'SELECT policy FROM debt_merge_policy WHERE subscription_id = ? LIMIT 1',
      [portalKey],
    );
    final policy = policyRows.isEmpty ? null : '${policyRows.first['policy']}';
    return DebtLedger.totalWithPolicy(
        portal: portal, customer: customer, policy: policy);
  }

  /// مجموع المخزنين بلا قصّ ولا سياسة دمج (نفس `AppState._rawDebt`).
  Future<double> rawDebtFor(String subjectId, {String? username}) async {
    final customerId =
        await localCustomerIdFor(subjectId, username: username);
    var portalKey = subjectId;
    if (customerId != null && customerId == subjectId) {
      final linked = await operation.rawQuery(
          'SELECT portal_subscription_id FROM subscribers WHERE id = ?',
          [customerId]);
      final pid = linked.isEmpty
          ? ''
          : '${linked.first['portal_subscription_id'] ?? ''}'.trim();
      if (pid.isNotEmpty) portalKey = pid;
    }
    return await portalBalance(portalKey) +
        (customerId == null ? 0 : await customerBalance(customerId));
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

  Future<Map<String, Object?>> _settingMap(String key) async {
    final rows = await operation.query('settings',
        where: 'key = ?', whereArgs: [key], limit: 1);
    if (rows.isEmpty) return {};
    final value = jsonDecode('${rows.first['value_json']}');
    return value is Map ? Map<String, Object?>.from(value) : {};
  }

  /// وعود التسديد: المعرّف → `{d: yyyy-MM-dd, n: الاسم}` (نفس مفتاح التطبيق).
  Future<Map<String, Object?>> debtPromises() => _settingMap('debtPromises');

  /// [day] فارغ يلغي الوعد.
  Future<void> setDebtPromise(
      String subjectId, String? day, String name) async {
    final all = await debtPromises();
    if (day == null) {
      if (all.remove(subjectId) == null) return;
    } else {
      all[subjectId] = {'d': day, 'n': name};
    }
    await settings.put('debtPromises', all);
  }

  /// يلغي الوعد إذا صار الدين صفراً (كالتطبيق).
  Future<void> clearPromiseIfPaid(String subjectId) async {
    if (!(await debtPromises()).containsKey(subjectId)) return;
    if (await totalDebtFor(subjectId) <= 0.0001) {
      await setDebtPromise(subjectId, null, '');
    }
  }

  /// ملخص المالك من الحركات المخزّنة (نفس OwnerLedger القائم، مع استثناء ما
  /// أُقفل بدورة المالك وترحيل رصيده كما في `AppState.ownerSummary`).
  Future<OwnerSummary> ownerSummary() async {
    final cycle = await _settingMap(ownerCycleKey);
    final excluded = cycle['excludedIds'];
    final closed =
        excluded is List ? excluded.whereType<String>().toSet() : <String>{};
    double carried(Object? value) => value is num
        ? value.toDouble()
        : double.tryParse('${value ?? ''}') ?? 0;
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
        if (!closed.contains('${row['id'] ?? ''}'))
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
    ],
        carriedCapital: carried(cycle['capital']),
        carriedOtherDue: carried(cycle['otherDue']));
  }
}
