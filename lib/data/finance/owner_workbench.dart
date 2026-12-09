import 'dart:convert';

import '../../services/finance/closed_period_compat.dart';
import '../../services/finance/cycle_debt.dart';
import '../../services/finance/finance_backup.dart';
import '../../services/finance/finance_engine.dart';
import '../../services/finance/finance_time.dart';
import '../../services/finance/finance_values.dart';
import '../../services/finance/owner_reconciliation.dart';
import '../../services/finance/smart_workflow.dart';
import '../access/read_session.dart';
import '../adapters/legacy_state_projector.dart';
import '../write/financial_write_session.dart';
import 'current_debtors.dart';
import 'financial_dashboard.dart';

Map<String, dynamic> _map(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : {};

List<Map<String, dynamic>> _list(Object? value) => [
      if (value is List)
        for (final item in value)
          if (item is Map) Map<String, dynamic>.from(item)
    ];

/// مطابقة صناديق المالك وحركات «سير العمل الذكي» على القاعدة المركزية، بنفس
/// خطوات `AppState` وقواعدها ومفاتيح تخزينها. كل نداء داخل معاملة الكتابة نفسها.
class OwnerWorkbench {
  OwnerWorkbench(this.session, {required this.now});

  final FinancialWriteSession session;
  final DateTime Function() now;

  ReadSession get _read => ReadSession.inExecutor(session.operation.raw);

  FinanceEngine? _engine;
  Map<String, dynamic>? _state;

  Future<FinanceEngine> _finance() async =>
      _engine ??= await FinancialDashboard.buildFrom(_read);

  Future<Map<String, dynamic>> _projected() async =>
      _state ??= await const LegacyStateProjector().project(_read);

  Future<Object?> _setting(String key) async {
    final rows = await session.operation
        .query('settings', where: 'key = ?', whereArgs: [key], limit: 1);
    return rows.isEmpty ? null : jsonDecode('${rows.first['value_json']}');
  }

  Future<List<Map<String, dynamic>>> _ownerEntries() async =>
      _list(_map((await _projected())['settings'])['ownerLedger']);

  Future<List<Map<String, dynamic>>> matches() async =>
      _list(await _setting(ownerMatchesKey))
        ..sort((a, b) => '${b['at']}'.compareTo('${a['at']}'));

  Future<List<Map<String, dynamic>>> resetHistory() async =>
      _list(await _setting(financeResetHistoryKey));

  Future<Object?> opening() => _setting(ownerOpeningKey);

  Future<List<Map<String, dynamic>>> _periods() async => [
        for (final p in _list((await _projected())['closedPeriods']))
          normalizeClosedPeriod(p)
      ];

  /// نفس `FinRange.cycle()` دون المتغير العام المشترك.
  Future<FinRange> _openCycle() async {
    var from = FinRange.originWall;
    for (final row in await session.operation.query('closed_periods')) {
      final to = DateTime.tryParse('${row['cycle_to'] ?? ''}')?.toUtc();
      if (DateTime.tryParse('${row['cycle_from'] ?? ''}') != null &&
          to != null &&
          to.isAfter(from)) {
        from = to;
      }
    }
    return FinRange(from, DateTime.utc(9999));
  }

  Future<Map<String, int>?> comparisonInputs() async {
    final engine = await _finance();
    final cycle = await _openCycle();
    final ends = {
      for (final period in await _periods())
        if (readFinanceFlag(period['legacy']) != true &&
            readFinanceFlag(period['isTest']) != true)
          if (DateTime.tryParse('${period['cycleTo'] ?? ''}')
              case final DateTime end)
            ('${period['cycleFrom'] ?? ''}'.isNotEmpty
                ? '${period['cycleFrom']}'
                : '${period['id'] ?? period['month'] ?? ''}'): end.toUtc(),
    };
    final customers = _list((await _projected())['customers']);
    var total = 0.0, archived = 0.0;
    for (final debtor in await const CurrentDebtors().of(_read)) {
      total += debtor.debt;
      var subject = debtor.id;
      if (subject.startsWith('local:')) {
        final customerId = subject.substring(6);
        final customer =
            customers.where((c) => '${c['id']}' == customerId).firstOrNull;
        final portal = '${customer?['portalSubscriptionId'] ?? ''}'.trim();
        subject = portal.isEmpty ? customerId : portal;
      }
      if (FinRange.startsAtOrigin(cycle)) continue;
      for (final lot in outstandingDebt(engine, subject, debtor.debt, ends)) {
        if (lot.originated?.isBefore(cycle.from) ?? true) {
          archived += lot.remaining;
        }
      }
    }
    return readFinanceSnapshot({
      'debt': total,
      'archivedDebt': archived,
      'ownerDue': (await session.ownerSummary()).totalDue,
    });
  }

  Future<Map<BoxAccount, double>> expectedBalances() async {
    final opening = _map(await this.opening());
    final from = BaghdadTime.parse(opening['date']);
    if (from == null) return {};
    final start = opening['time'] == null
        ? BaghdadTime.startOfDay(from)
        : BaghdadTime.parse("${opening['date']}T${opening['time']}") ??
            BaghdadTime.startOfDay(from);
    return expectedBoxAmounts(
      from: start,
      openings: readBoxAmounts(opening['amounts']),
      ownerEntries: await _ownerEntries(),
      transactions: (await _finance()).query(
          range: FinRange(start, BaghdadTime.nowWall(now()))),
    );
  }

  Future<Map<String, dynamic>> _resetScope() async => {
        'match': (await matches()).firstOrNull,
        'opening': await opening(),
        'cycle': await _setting(ownerCycleKey),
        'owner': (await comparisonInputs())?['ownerDue'],
        'ownerEntries':
            FinanceBackup.checksum({'entries': await _ownerEntries()}),
      };

  Future<String> resetRevision() async =>
      FinanceBackup.checksum(await _resetScope());

  Future<void> _save(Map<String, dynamic> patch) async {
    for (final entry in patch.entries) {
      await session.settings.put(entry.key, entry.value);
    }
  }

  Map<String, int> _validated(Map<BoxAccount, double> amounts) {
    if (amounts.isEmpty ||
        amounts.values.any((v) => readWholeDinars(v) == null)) {
      throw StateError('أدخل رصيداً واحداً على الأقل بمبلغ صالح');
    }
    return {for (final e in amounts.entries) e.key.name: e.value.toInt()};
  }

  Future<void> saveOpening(DateTime date, Map<BoxAccount, double> amounts,
      {bool includeTime = false}) async {
    final checked = _validated(amounts);
    final day = DateTime.utc(date.year, date.month, date.day,
        includeTime ? date.hour : 0, includeTime ? date.minute : 0);
    if (day.isAfter(BaghdadTime.nowWall(now()))) {
      throw StateError('حدد تاريخ بداية غير مستقبلي');
    }
    final time = '${day.hour.toString().padLeft(2, '0')}:'
        '${day.minute.toString().padLeft(2, '0')}:00';
    final previous = await opening();
    final current = {
      'date': BaghdadTime.dayKey(day),
      if (includeTime) 'time': time,
      'amounts': checked,
    };
    if (jsonEncode(previous) == jsonEncode(current)) return;
    await _save({
      ownerOpeningKey: current,
      if (previous is Map)
        ownerOpeningHistoryKey: FinanceBackup.mergeOwnerEntries(
            _list(await _setting(ownerOpeningHistoryKey)), [_map(previous)]),
    });
  }

  Future<void> saveMatch(String id, Map<BoxAccount, double> amounts) async {
    final actual = _validated(amounts);
    final history = await matches();
    final previous = history.where((row) => row['id'] == id).firstOrNull;
    if (previous != null) {
      final original = _map(previous['actual']);
      if (original.length != actual.length ||
          actual.entries.any((e) => original[e.key] != e.value)) {
        throw StateError('تختلف الأرصدة عن المطابقة المحفوظة بالمعرّف نفسه');
      }
      return;
    }
    final expected = await expectedBalances();
    final snapshot = await comparisonInputs();
    await _save({
      ownerMatchesKey: [
        ...history,
        {
          'id': id,
          'at': now().toUtc().toIso8601String(),
          'actual': actual,
          if (snapshot != null) 'snapshot': snapshot,
          'expected': {for (final e in expected.entries) e.key.name: e.value},
        },
      ],
    });
  }

  Future<void> reset(
    String id, {
    required String revision,
    Set<BoxAccount> zero = const {},
    bool clearOpening = false,
    bool closeOwnerCycle = false,
    bool carryCapital = false,
    bool carryOwnerDue = false,
    Set<BoxAccount> carryOpenings = const {},
  }) async {
    final audit = await resetHistory();
    if (audit.any((row) => row['id'] == id)) return;
    final before = await _resetScope();
    if (FinanceBackup.checksum(before) != revision) {
      throw StateError('تغيرت البيانات. اعرض المعاينة مرة أخرى.');
    }
    if (zero.isEmpty && !clearOpening && !closeOwnerCycle) {
      throw StateError('حدد البيانات المطلوب إعادة ضبطها.');
    }
    if (!visibleBoxAccounts.toSet().containsAll({...zero, ...carryOpenings}) ||
        (!closeOwnerCycle &&
            (carryCapital || carryOwnerDue || carryOpenings.isNotEmpty)) ||
        (clearOpening && carryOpenings.isNotEmpty)) {
      throw StateError('خيارات الترحيل غير متوافقة.');
    }
    final stamp = now().toUtc().toIso8601String();
    final history = await matches();
    final prior = history.firstOrNull;
    final priorActual = readBoxAmounts(prior?['actual']);
    final summary = await session.ownerSummary();
    final patch = <String, dynamic>{};
    final after = {...before};
    if (zero.isNotEmpty) {
      final record = {
        'id': id,
        'at': stamp,
        'reset': true,
        'actual': {
          for (final account in visibleBoxAccounts)
            if (zero.contains(account))
              account.name: 0
            else if (priorActual[account] case final double amount)
              account.name: amount.toInt(),
        },
      };
      patch[ownerMatchesKey] = [...history, record];
      after['match'] = record;
    }
    if (clearOpening || carryOpenings.isNotEmpty) {
      final actual = <String, int>{};
      final captured = readFinanceSnapshot(prior?['snapshot']);
      final observed =
          DateTime.tryParse('${prior?['measuredAt'] ?? prior?['at']}');
      final expectedNow = await expectedBalances();
      final expectedThen =
          readBoxAmounts(prior?['expected'], calculated: true);
      final instant = now().toUtc();
      if (carryOpenings.isNotEmpty &&
          (observed == null ||
              instant.difference(observed) > const Duration(hours: 24) ||
              captured == null ||
              observed.isAfter(instant) ||
              expectedNow.length != expectedThen.length ||
              expectedNow.entries
                  .any((e) => expectedThen[e.key] != e.value) ||
              jsonEncode(captured) != jsonEncode(await comparisonInputs()) ||
              !carryOpenings.every(priorActual.containsKey))) {
        throw StateError('حدّث المطابقة الفعلية قبل ترحيل الأرصدة.');
      }
      for (final account in carryOpenings) {
        actual[account.name] = priorActual[account]!.toInt();
      }
      final wall = BaghdadTime.nowWall(now());
      final next = actual.isEmpty
          ? null
          : {
              'date': BaghdadTime.dayKey(wall),
              'time': wall.toIso8601String().split('T').last,
              'amounts': actual,
            };
      if (before['opening'] case final Map previous) {
        patch[ownerOpeningHistoryKey] = FinanceBackup.mergeOwnerEntries(
            _list(await _setting(ownerOpeningHistoryKey)), [_map(previous)]);
      }
      patch[ownerOpeningKey] = next;
      after['opening'] = next;
    }
    if (closeOwnerCycle) {
      final ids = (await _ownerEntries()).map((e) => e['id']).toList();
      if (ids.any((v) => v is! String || v.isEmpty) ||
          ids.toSet().length != ids.length) {
        throw StateError(
            'توجد حركات مالك بلا معرّفات موثوقة. لم تُغلق الدورة.');
      }
      final capital = carryCapital ? summary.capitalOutstanding : 0.0;
      final other = carryOwnerDue
          ? summary.totalDue - summary.capitalOutstanding
          : 0.0;
      if (readWholeDinars(capital, signed: true) == null ||
          readWholeDinars(other, signed: true) == null) {
        throw StateError('توجد مبالغ غير صالحة للترحيل بالدينار الكامل.');
      }
      final cycle = {
        'id': id,
        'at': stamp,
        'capital': capital.toInt(),
        'otherDue': other.toInt(),
        'excludedIds': ids,
      };
      patch[ownerCycleKey] = cycle;
      after['cycle'] = cycle;
      after['owner'] = (capital + other).toInt();
    }
    patch[financeResetHistoryKey] = [
      ...audit,
      {
        'id': id,
        'at': stamp,
        'before': before,
        'after': after,
        'checksum': FinanceBackup.checksum(before),
        if (closeOwnerCycle)
          'archivedOwner': {
            'capitalIn': summary.capitalIn,
            'capitalOut': summary.capitalOut,
            'capitalOutstanding': summary.capitalOutstanding,
            'withdrawals': summary.withdrawals,
            'rebateShare': summary.rebateShare,
            'settlements': summary.settlements,
            'totalDue': summary.totalDue,
            'debts': (await comparisonInputs())?['debt'],
          },
      },
    ];
    await _save(patch);
  }

  Future<void> restoreLastReset(String resetId, String id) async {
    final audit = await resetHistory();
    if (audit.any((row) => row['id'] == id)) return;
    final last = audit.lastOrNull;
    final before = _map(last?['before']);
    final after = _map(last?['after']);
    if (last?['id'] != resetId ||
        last?['restoreOf'] != null ||
        last?['checksum'] != FinanceBackup.checksum(before) ||
        FinanceBackup.checksum(after) != await resetRevision()) {
      throw StateError('تغير نطاق التصفير. لا يمكن استرجاعه دون مراجعة.');
    }
    final stamp = now().toUtc().toIso8601String();
    await _save({
      ownerOpeningKey: before['opening'],
      ownerCycleKey: before['cycle'],
      if (jsonEncode(before['match']) != jsonEncode(after['match']))
        ownerMatchesKey: [
          ...await matches(),
          {
            ..._map(before['match']),
            'id': id,
            'at': stamp,
            'measuredAt': _map(before['match'])['measuredAt'] ??
                _map(before['match'])['at'],
            'reset': false,
          },
        ],
      financeResetHistoryKey: [
        ...audit,
        {'id': id, 'at': stamp, 'restoreOf': resetId},
      ],
    });
  }

  /// حركة «سير العمل الذكي» (نفس تحقق `AppState.saveSmartWork`).
  Future<String> saveSmartWork({
    required String id,
    required WorkKind kind,
    required int amount,
    required String month,
    String? account,
    WorkExpenseCategory? expenseCategory,
    String ref = '',
    String item = '',
    int? salePrice,
    int? capitalPart,
    String subscriber = '',
    String note = '',
    bool confirmSimilar = false,
  }) async {
    if (readWholeDinars(amount) == null ||
        (amount == 0 &&
            !{
              WorkKind.planSalary,
              WorkKind.planRent,
              WorkKind.planPower,
              WorkKind.reversal
            }.contains(kind)) ||
        !RegExp(r'^\d{4}-(0[1-9]|1[0-2])$').hasMatch(month)) {
      throw StateError('راجع المبلغ والشهر');
    }
    if (SmartWorkflow.needsAccount(kind) &&
        !{'cash', 'electronic'}.contains(account)) {
      throw StateError('اختر طريقة الدفع أو القبض');
    }
    if (kind == WorkKind.itemBuy &&
        (item.trim().isEmpty ||
            (salePrice != null &&
                (salePrice <= 0 || readWholeDinars(salePrice) == null)))) {
      throw StateError('راجع اسم المادة وسعر البيع');
    }
    final category = kind.acceptsExpenseCategory ? expenseCategory : null;
    final fields = <String, Object?>{
      'workKind': kind.name,
      'workMonth': month,
      'workRef': ref,
      'itemName': item.trim(),
      'salePrice': salePrice,
      'capitalPart': capitalPart,
      if (category != null) 'workExpenseCategory': category.name,
      'workSubscriber': subscriber.trim(),
      'note': note.trim(),
    };
    final engine = await _finance();
    if (kind == WorkKind.reversal) {
      final target = engine.txs
          .where((entry) =>
              entry.rawId == ref &&
              workflowKind(entry.raw) != null &&
              workflowKind(entry.raw) != WorkKind.reversal)
          .firstOrNull;
      final stored = _map(await opening());
      final start = BaghdadTime.parse(stored['time'] == null
          ? stored['date']
          : "${stored['date']}T${stored['time']}");
      final lastMatch =
          BaghdadTime.parse((await matches()).firstOrNull?['at']);
      final cycle = await _openCycle();
      final wall = target?.wall;
      if (wall == null ||
          !cycle.contains(wall) ||
          note.trim().isEmpty ||
          (lastMatch != null && wall.isBefore(lastMatch)) ||
          (start != null && wall.isBefore(start))) {
        throw StateError(
            'اختر حركة قائمة في الدورة المفتوحة وبعد الافتتاحي وآخر جرد واكتب سبب الإلغاء');
      }
    }
    final at = now().toUtc();
    final recent = at.subtract(const Duration(minutes: 2));
    if (!confirmSimilar &&
        kind != WorkKind.reversal &&
        _list((await _projected())['transactions']).any((other) =>
            workflowKind(other) == kind &&
            (other['amount'] as num?) == amount &&
            other['workMonth'] == month &&
            other['fundingAccount'] == account &&
            other['workRef'] == ref &&
            other['itemName'] == item.trim() &&
            other['workExpenseCategory'] == category?.name &&
            (DateTime.tryParse('${other['createdAt']}')?.isAfter(recent) ??
                false))) {
      throw StateError('هاي الحركة تشبه حركة قبل قليل. راجعها قبل تكرارها.');
    }
    // يرفض ما يتجاوز المتاح (راتب، إيجار، أرباح…) قبل الكتابة.
    SmartWorkflow([
      ...engine.txs.map((t) => t.raw),
      {
        ...fields,
        'id': id,
        'type': kind.transactionType,
        'amount': amount,
        'createdAt': at.toIso8601String(),
      },
    ], legacyCapital: (await session.ownerSummary()).capitalOutstanding.toInt());

    return session.ledger.insertEntry(
      rowUid: '$id:tx',
      opId: id,
      id: id,
      type: kind.transactionType,
      amount: amount.toDouble(),
      category: category?.label,
      fundingAccount: account,
      rebateMonth: kind == WorkKind.rebate ? month : null,
      extras: fields,
      occurredAt: at,
    );
  }
}
