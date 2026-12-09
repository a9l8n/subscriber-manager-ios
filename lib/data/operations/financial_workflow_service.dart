import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../finance/owner_workbench.dart';
import '../../services/finance/audit_corrections.dart';
import '../../services/finance/cycle_debt.dart';
import '../../services/finance/finance_engine.dart';
import '../../services/finance/finance_time.dart';
import '../../services/finance/owner_ledger.dart';
import '../finance/financial_revision.dart';
import '../write/financial_write_session.dart';
import '../write/write_errors.dart';
import 'financial_operation_service.dart';

/// مدخلات إقفال فترة مالية (الدورة).
class ClosedPeriodInput {
  const ClosedPeriodInput({
    required this.id,
    required this.opId,
    required this.month,
    required this.cycleFrom,
    required this.cycleTo,
    required this.summary,
    this.debtors = const [],
    this.uids = const {},
    this.ownerDue = 0,
    this.ownerPaid = 0,
    this.note = '',
  });

  final String id;
  final String opId;
  final String month;
  final DateTime cycleFrom;
  final DateTime cycleTo;
  final Map<String, double> summary;
  final List<({String id, String name, double debt, String phone})> debtors;
  final Set<String> uids;
  final double ownerDue;
  final double ownerPaid;
  final String note;
}

/// مسارات مالية عالية المستوى فوق [FinancialOperationService].
///
/// كل مسار:
/// - معرّف عملية ثابت ودائم،
/// - شروط مسبقة داخل نفس المعاملة،
/// - كتابات سجلية ذرية،
/// - بلا أي طلب شبكة.
class FinancialWorkflowService {
  FinancialWorkflowService({required this.db, DateTime Function()? now})
      : _now = now ?? DateTime.now;

  final Database db;
  final DateTime Function() _now;

  FinancialOperationService get _operations =>
      FinancialOperationService(db: db, now: _now);

  OperationRequest _request({
    required String opId,
    required String kind,
    String? subjectId,
    double? amount,
    String? businessKey,
    Map<String, dynamic> payload = const {},
  }) =>
      OperationRequest(
        opId: opId,
        kind: kind,
        subjectId: subjectId,
        amount: amount,
        businessKey: businessKey,
        payload: payload,
      );

  /// تسديد مشترك (كامل أو جزئي) مع تحقق اختياري من الدين المتوقع.
  Future<OperationOutcome> recordPayment({
    required String opId,
    required String subscriberId,
    required double amount,
    double? expectedDebt,
    String note = '',
    String fundingAccount = 'cash',
    bool priorDebt = false,
    String? archiveCycleId,
    String? businessKey,
    DateTime? occurredAt,
  }) {
    if (!amount.isFinite || amount <= 0) {
      throw ArgumentError.value(amount, 'amount');
    }
    return _operations.executeLocal(
      _request(
        opId: opId,
        kind: 'payment',
        subjectId: subscriberId,
        amount: amount,
        businessKey: businessKey,
        payload: {'fundingAccount': fundingAccount, 'priorDebt': priorDebt},
      ),
      (session) async {
        if (expectedDebt != null) {
          await session.requireTotalDebt(subscriberId, expected: expectedDebt);
        }
        final rowUid = await session.insertDebtEntry(
          subjectId: subscriberId,
          rowUid: '$opId:tx',
          opId: opId,
          type: 'income',
          amount: amount,
          fundingAccount: fundingAccount,
          description: note,
          priorDebtPayment: priorDebt ? true : null,
          archiveCycleId: archiveCycleId,
          occurredAt: occurredAt,
        );
        await session.clearPromiseIfPaid(subscriberId);
        return {
          'rowUid': rowUid,
          'balanceAfter': await session.totalDebtFor(subscriberId),
        };
      },
    );
  }

  /// تحصيل دين يعود لدورة سابقة/مؤرشفة: يُوسم بدورة الأصل فلا يُحتسب
  /// إيراد اشتراكات جديداً (نفس تصنيف المحرك لحركات الأرشيف).
  Future<OperationOutcome> collectArchivedDebt({
    required String opId,
    required String subscriberId,
    required double amount,
    required String archiveCycleId,
    double? expectedDebt,
    String note = 'تسديد دين مؤرشف',
    String? fundingAccount,
    String? businessKey,
    DateTime? occurredAt,
    ({FinanceEngine engine, String revision})? allocationSnapshot,
  }) {
    if (!amount.isFinite || amount <= 0) {
      throw ArgumentError.value(amount, 'amount');
    }
    return _operations.executeLocal(
      _request(
        opId: opId,
        kind: 'archived_debt_payment',
        subjectId: subscriberId,
        amount: amount,
        businessKey: businessKey,
        payload: {
          'archiveCycleId': archiveCycleId,
          if (fundingAccount != null) 'fundingAccount': fundingAccount,
        },
      ),
      (session) async {
        if (expectedDebt != null) {
          await session.requireTotalDebt(subscriberId, expected: expectedDebt);
        }
        // المتبقي من دين الدورة المؤرشفة: رصيد المدين ناقص ما حُصّل سابقاً.
        final period = await session.operation.rawQuery(
          'SELECT id FROM closed_periods WHERE id = ? OR cycle_from = ? LIMIT 1',
          [archiveCycleId, archiveCycleId],
        );
        if (period.isEmpty) {
          throw StateError('الدورة المؤرشفة غير موجودة');
        }
        final debtor = await session.operation.rawQuery(
          'SELECT debt FROM closed_period_debtors WHERE period_id = ? AND subscriber_id = ? LIMIT 1',
          ['${period.first['id']}', subscriberId],
        );
        if (debtor.isEmpty) {
          throw StateError('المشترك ليس ضمن مديني هذه الدورة');
        }
        final collectedRows = await session.operation.rawQuery(
          "SELECT COALESCE(SUM(amount), 0) AS s FROM transactions WHERE archive_cycle_id = ? AND archive_subject = ? AND typeof(amount) IN ('integer','real')",
          [archiveCycleId, subscriberId],
        );
        final left = ((debtor.first['debt'] as num).toDouble()) -
            ((collectedRows.first['s'] as num?)?.toDouble() ?? 0);
        final real = await session.totalDebtFor(subscriberId);

        // حدود الدورات المؤرشفة (نفس `_archiveDebtEnds` القديم).
        final ends = <String, DateTime>{};
        for (final p in await session.operation
            .query('closed_periods', orderBy: 'rowid ASC')) {
          if (((p['legacy'] as num?) ?? 0) == 1) continue;
          var isTest = false;
          try {
            final raw = jsonDecode('${p['raw_json'] ?? '{}'}');
            isTest = raw is Map && raw['isTest'] == true;
          } catch (_) {}
          if (isTest) continue;
          final end = DateTime.tryParse('${p['cycle_to'] ?? ''}');
          if (end == null) continue;
          final from = '${p['cycle_from'] ?? ''}'.trim();
          final key = from.isNotEmpty
              ? from
              : '${p['id'] ?? p['month'] ?? ''}';
          ends[key] = end.toUtc();
        }
        final end = ends[archiveCycleId];
        var eligible = real;
        if (end != null) {
          final snapshot = allocationSnapshot;
          if (snapshot == null) {
            throw StateError(
                'لقطة التخصيص مطلوبة لتخصيص دين الدورة المؤرشفة بدقة');
          }
          // التحقق من الإصدار داخل نفس المعاملة: لا تُفوَّض اللقطة القديمة.
          final current = await FinancialRevision.of(session.operation.raw);
          if (current != snapshot.revision) {
            throw StaleAllocationSnapshotException(
                snapshot.revision, current);
          }
          var subject = subscriberId;
          if (subject.startsWith('local:')) {
            final customerId = subject.substring(6);
            final rows = await session.operation.query('subscribers',
                where: 'id = ?', whereArgs: [customerId], limit: 1);
            final portal = rows.isEmpty
                ? ''
                : '${rows.first['portal_subscription_id'] ?? ''}'.trim();
            subject = portal.isEmpty ? customerId : portal;
          }
          // نفس `archiveAllowed`: كثيرات الدين التي نشأت قبل نهاية الدورة فقط.
          eligible = outstandingDebt(snapshot.engine, subject, real, ends)
              .where((lot) => lot.originated?.isBefore(end) ?? true)
              .fold<double>(0, (sum, lot) => sum + lot.remaining);
        }
        final allowed = left.clamp(0.0, eligible).toDouble();
        if (amount > allowed + 0.0001) {
          throw StateError('المبلغ أكبر من المتبقي المسموح (${allowed.round()})');
        }

        final rowUid = await session.insertDebtEntry(
          subjectId: subscriberId,
          rowUid: '$opId:tx',
          opId: opId,
          type: 'income',
          amount: amount,
          archiveCycleId: archiveCycleId,
          archiveSubject: subscriberId,
          fundingAccount: fundingAccount,
          description: note,
          occurredAt: occurredAt,
        );
        await session.clearPromiseIfPaid(subscriberId);
        return {
          'rowUid': rowUid,
          'balanceAfter': await session.totalDebtFor(subscriberId),
        };
      },
    );
  }

  /// إضافة دين (استحقاق) على مشترك.
  Future<OperationOutcome> recordCharge({
    required String opId,
    required String subscriberId,
    required double amount,
    String note = '',
    double? expectedDebt,
    String? businessKey,
    DateTime? occurredAt,
  }) {
    if (!amount.isFinite || amount < 0) {
      throw ArgumentError.value(amount, 'amount');
    }
    return _operations.executeLocal(
      _request(
        opId: opId,
        kind: 'charge',
        subjectId: subscriberId,
        amount: amount,
        businessKey: businessKey,
      ),
      (session) async {
        if (expectedDebt != null) {
          await session.requireTotalDebt(subscriberId, expected: expectedDebt);
        }
        final previous = await session.totalDebtFor(subscriberId);
        final rowUid = await session.insertDebtEntry(
          subjectId: subscriberId,
          rowUid: '$opId:tx',
          opId: opId,
          type: 'charge',
          amount: amount,
          description: note,
          extras: {'debtSubject': subscriberId, 'previousDebt': previous},
          occurredAt: occurredAt,
        );
        await session.debts.putOperation(
          opKey: opId,
          subscriberId: subscriberId,
          added: amount,
        );
        return {
          'rowUid': rowUid,
          'balanceAfter': await session.totalDebtFor(subscriberId),
        };
      },
    );
  }

  /// تفعيل/تجديد: استحقاق + قبض (إن مدفوع) + تكلفة البوابة، بمعرّفات مشتقة ثابتة.
  Future<OperationOutcome> recordActivation({
    required String opId,
    required String subscriptionId,
    required double amount,
    required bool paid,
    double? portalCost,
    String chargeNote = '',
    String? payNote,
    String? username,
    String? businessKey,
    DateTime? occurredAt,
    Future<void> Function(FinancialWriteSession session)? afterEffects,
  }) {
    if (!amount.isFinite || amount < 0) {
      throw ArgumentError.value(amount, 'amount');
    }
    return _operations.executeLocal(
      _request(
        opId: opId,
        kind: 'activation',
        subjectId: subscriptionId,
        amount: amount,
        businessKey: businessKey,
        payload: {'paid': paid, if (portalCost != null) 'portalCost': portalCost},
      ),
      (session) async {
        final at = occurredAt;
        final localId = await session.localCustomerIdFor(subscriptionId,
                username: username) ??
            subscriptionId;
        final previous = await session.totalDebtFor(subscriptionId,
            username: username);
        final chargeId = '$opId|charge';
        final payId = '$opId|pay';
        final costId = '$opId|portal-cost';

        await session.insertDebtEntry(
          subjectId: subscriptionId,
          username: username,
          rowUid: '$chargeId:tx',
          opId: chargeId,
          type: 'charge',
          amount: amount,
          description: chargeNote,
          extras: {
            'activationSubject': subscriptionId,
            'activationPaid': paid,
            'activationPreviousDebt': previous,
          },
          occurredAt: at,
        );
        if (paid) {
          await session.insertDebtEntry(
            subjectId: subscriptionId,
            username: username,
            rowUid: '$payId:tx',
            opId: payId,
            type: 'income',
            amount: amount,
            description: payNote ?? chargeNote,
            occurredAt: at,
          );
        }
        if (portalCost != null && portalCost > 0) {
          await session.ledger.insertEntry(
            rowUid: '$costId:tx',
            opId: costId,
            type: 'activation_cost',
            amount: portalCost,
            subscriberId: localId,
            description: chargeNote,
            extras: {'activationOpId': opId, 'costSource': 'portalQuote'},
            occurredAt: at,
          );
        }
        await afterEffects?.call(session);
        return {
          'previousDebt': previous,
          'balanceAfter': await session.totalDebtFor(subscriptionId,
              username: username),
        };
      },
    );
  }

  /// مصروف تشغيلي، أو تعبئة رصيد البوابة (ليست مصروفاً تشغيلياً في المحرك).
  Future<OperationOutcome> recordExpense({
    required String opId,
    required double amount,
    required String category,
    String note = '',
    String fundingAccount = 'cash',
    String? businessKey,
    DateTime? occurredAt,
  }) {
    if (!amount.isFinite || amount <= 0) {
      throw ArgumentError.value(amount, 'amount');
    }
    final isPortalFunding = category == 'شراء الرصيد';
    return _operations.executeLocal(
      _request(
        opId: opId,
        kind: isPortalFunding ? 'portal_funding' : 'expense',
        amount: amount,
        businessKey: businessKey,
        payload: {'category': category, 'fundingAccount': fundingAccount},
      ),
      (session) async {
        final rowUid = await session.ledger.insertEntry(
          rowUid: '$opId:tx',
          opId: opId,
          type: 'expense',
          amount: amount,
          category: category,
          description: note,
          fundingAccount: isPortalFunding ? fundingAccount : null,
          occurredAt: occurredAt,
        );
        return {'rowUid': rowUid};
      },
    );
  }

  /// راجع الشركة لشهر محاسبي.
  Future<OperationOutcome> recordRebate({
    required String opId,
    required double amount,
    required String forMonth,
    String note = '',
    String? fundingAccount,
    String? businessKey,
    DateTime? occurredAt,
  }) {
    if (!amount.isFinite || amount <= 0) {
      throw ArgumentError.value(amount, 'amount');
    }
    return _operations.executeLocal(
      _request(
        opId: opId,
        kind: 'rebate',
        amount: amount,
        businessKey: businessKey,
        payload: {'forMonth': forMonth},
      ),
      (session) async {
        final rowUid = await session.ledger.insertEntry(
          rowUid: '$opId:tx',
          opId: opId,
          type: 'rebate',
          amount: amount,
          rebateMonth: forMonth,
          fundingAccount: fundingAccount,
          description: note.trim().isEmpty ? 'راجع الشركة' : note.trim(),
          occurredAt: occurredAt,
        );
        return {'rowUid': rowUid};
      },
    );
  }

  /// حركة دفتر المالك (رأس مال، مسحوبات، تحويلات، حصة راجع...).
  Future<OperationOutcome> recordOwnerEntry({
    required String opId,
    required String kind,
    required double amount,
    required String date,
    String note = '',
    bool cashAffected = true,
    String? businessKey,
  }) {
    final error = OwnerLedger.validate(kind, amount);
    if (error != null) throw StateError(error);
    if (const {'settlement', 'rebateShare', 'paidOnBehalf'}.contains(kind) &&
        note.trim().isEmpty) {
      throw StateError('وثّق الحركة بملاحظة تتضمن سببها ومرجعها');
    }
    return _operations.executeLocal(
      _request(
        opId: opId,
        kind: 'owner_entry',
        amount: amount,
        businessKey: businessKey,
        payload: {'ownerKind': kind, 'date': date, 'cashAffected': cashAffected},
      ),
      (session) async {
        // المرجع نفسه مرتين = احتساب المصروف مرتين في مستحق المالك.
        if (kind == 'paidOnBehalf') {
          final same = await session.operation.query('owner_entries',
              where: 'kind = ? AND amount = ? AND entry_date = ? AND note = ?',
              whereArgs: [kind, amount.toInt(), date, note.trim()]);
          if (same.any((row) => row['voided'] == null)) {
            throw StateError('سبق تسجيل هذا المصروف بالمرجع نفسه');
          }
        }
        await session.owner.insertEntry(
          id: opId,
          kind: kind,
          amount: amount.toInt().toDouble(),
          date: date,
          note: note.trim(),
          cashAffected: cashAffected ? null : false,
        );
        return {'ownerEntry': opId};
      },
    );
  }

  /// تسديد حساب المالك (كامل أو جزئي) بتسوية دائمة.
  Future<OperationOutcome> settleOwner({
    required String opId,
    double? amount,
    bool full = false,
    String? date,
    bool alreadyDeducted = false,
    String note = '',
    String? businessKey,
  }) {
    return _operations.executeLocal(
      _request(
        opId: opId,
        kind: 'owner_settlement',
        amount: amount,
        businessKey: businessKey,
        payload: {'full': full, 'alreadyDeducted': alreadyDeducted},
      ),
      (session) async {
        final due = (await session.ownerSummary()).totalDue;
        if (due <= 0) throw StateError('لا يوجد مبلغ مستحق للمالك');
        final pay = full ? due : amount;
        if (pay == null || pay <= 0) throw StateError('المبلغ غير صالح');
        if (pay > due + 0.0001) throw StateError('المبلغ أكبر من المستحق للمالك');
        await session.owner.insertEntry(
          id: opId,
          kind: 'settlement',
          amount: pay.toInt().toDouble(),
          date: date ?? BaghdadTime.dayKey(BaghdadTime.nowWall(_now())),
          note: note.trim().isEmpty
              ? (full ? 'تسديد كامل حساب المالك' : 'تسديد جزئي لحساب المالك')
              : note.trim(),
          // دفعة خرجت من الصندوق سابقاً: لا تُخصم مرة ثانية.
          cashAffected: alreadyDeducted ? false : null,
        );
        return {'remainingDue': (await session.ownerSummary()).totalDue};
      },
    );
  }

  /// الحركة المستهدفة بمعرّف الصف، أو بصيغة `id:<المصدر>:<المعرّف>` كما تراها
  /// واجهات التطبيق (المعرّف مع مصدره local/portal)؛ تعدد المطابقة يُرفض.
  Future<Map<String, Object?>> _targetRow(
      FinancialWriteSession session, String target) async {
    final byId = RegExp(r'^id:(local|portal):(.+)$').firstMatch(target);
    final rows = byId == null
        ? await session.operation.query('transactions',
            where: 'row_uid = ?', whereArgs: [target], limit: 2)
        : await session.operation.query('transactions',
            where: 'id = ? AND source = ?',
            whereArgs: [byId.group(2), byId.group(1)],
            limit: 2);
    if (rows.isEmpty) throw StateError('الحركة الأصلية غير موجودة');
    if (rows.length > 1) throw StateError('المعرّف يطابق أكثر من حركة');
    return rows.first;
  }

  /// إلغاء حركة مالك: تبقى في السجل موسومة، وملاحظتها الأصلية محفوظة.
  Future<OperationOutcome> voidOwnerEntry({
    required String opId,
    required String entryId,
    required String reason,
  }) {
    if (reason.trim().isEmpty) throw ArgumentError('سبب الإلغاء مطلوب');
    return _operations.executeLocal(
      _request(
        opId: opId,
        kind: 'owner_void',
        subjectId: entryId,
        payload: {'reason': reason.trim()},
      ),
      (session) async {
        final rows = await session.operation.query('owner_entries',
            where: 'id = ?', whereArgs: [entryId], limit: 1);
        if (rows.isEmpty) throw StateError('حركة المالك غير موجودة');
        if (rows.first['voided'] != null &&
            '${rows.first['voided']}' != 'false') {
          throw StateError('الحركة ملغاة مسبقاً');
        }
        await session.operation.update(
          'owner_entries',
          {
            'voided': 'true',
            'revision': ((rows.first['revision'] as num?) ?? 0).toInt() + 1,
          },
          where: 'id = ?',
          whereArgs: [entryId],
        );
        await session.audit.addCorrection(
          opId,
          jsonEncode({
            'kind': 'owner_void',
            'entryId': entryId,
            'reason': reason.trim(),
            'at': _now().toUtc().toIso8601String(),
          }),
          appliedAt: _now().toUtc().toIso8601String(),
        );
        return {'remainingDue': (await session.ownerSummary()).totalDue};
      },
    );
  }

  /// تسوية رصيد دائن لعميل (نفس `AppState.settleCreditCustomer`): دين يقابل
  /// ما دفعه زيادة، ولا يتجاوز الرصيد الدائن.
  Future<OperationOutcome> settleCredit({
    required String opId,
    required String customerId,
    required double amount,
  }) {
    if (!amount.isFinite || amount <= 0) {
      throw ArgumentError.value(amount, 'amount');
    }
    return _operations.executeLocal(
      _request(
        opId: opId,
        kind: 'credit_settlement',
        subjectId: customerId,
        amount: amount,
      ),
      (session) async {
        if (-await session.customerBalance(customerId) + 0.5 < amount) {
          throw StateError('لا يوجد رصيد دائن بهذا المبلغ');
        }
        final rowUid = await session.insertDebtEntry(
          subjectId: 'local:$customerId',
          rowUid: '$opId:tx',
          opId: opId,
          type: 'charge',
          amount: amount,
          description: 'تسوية رصيد دائن (استحقاق مفقود)',
          extras: {'creditSettlementSubject': customerId},
        );
        return {
          'rowUid': rowUid,
          'balanceAfter': await session.customerBalance(customerId),
        };
      },
    );
  }

  /// عملية على مطابقة المالك أو سير العمل الذكي، بمعرّف دائم ومعاملة واحدة.
  Future<OperationOutcome> ownerWorkbench({
    required String opId,
    required String kind,
    required Map<String, Object?> payload,
    required Future<void> Function(OwnerWorkbench bench) run,
  }) =>
      _operations.executeLocal(
        _request(opId: opId, kind: kind, payload: payload),
        (session) async {
          await run(OwnerWorkbench(session, now: _now));
          return {'id': opId};
        },
      );

  /// تعديل الدين إلى قيمة محددة (نفس `AppState.setDebt`): قيد فرق واحد في
  /// مخزن المشترك، ولا يُعدَّل أي قيد سابق.
  Future<OperationOutcome> adjustDebt({
    required String opId,
    required String subscriberId,
    required double target,
    String note = '',
    double? expectedDebt,
  }) {
    if (!target.isFinite) throw ArgumentError.value(target, 'target');
    final wanted = target < 0 ? 0.0 : target;
    return _operations.executeLocal(
      _request(
        opId: opId,
        kind: 'debt_adjustment',
        subjectId: subscriberId,
        amount: wanted,
      ),
      (session) async {
        if (expectedDebt != null) {
          await session.requireTotalDebt(subscriberId, expected: expectedDebt);
        }
        final diff = wanted - await session.rawDebtFor(subscriberId);
        if (diff.abs() > 0.0001) {
          await session.insertDebtEntry(
            subjectId: subscriberId,
            rowUid: '$opId:tx',
            opId: opId,
            type: diff > 0 ? 'charge' : 'waiver',
            amount: diff.abs(),
            description: note.trim().isEmpty ? 'تعديل الدين' : note.trim(),
            extras: {
              'adjustmentSubject': subscriberId,
              'targetDebt': wanted,
            },
          );
        }
        await session.clearPromiseIfPaid(subscriberId);
        return {'balanceAfter': await session.totalDebtFor(subscriberId)};
      },
    );
  }

  /// إلغاء مصروف أو تمويل بوابة أو راجع (نظير `deleteExpense`/`deleteRebate`):
  /// يُسجَّل شاهد حذف يستبعده المحرك، والصف الأصلي يبقى في السجل.
  Future<OperationOutcome> removeEntry({
    required String opId,
    required String targetRowUid,
    required String reason,
  }) {
    if (reason.trim().isEmpty) throw ArgumentError('سبب الإلغاء مطلوب');
    return _operations.executeLocal(
      _request(
        opId: opId,
        kind: 'removal',
        subjectId: targetRowUid,
        payload: {'reason': reason.trim()},
      ),
      (session) async {
        final target = await _targetRow(session, targetRowUid);
        if (!const {'expense', 'portalFunding', 'rebate'}
                .contains('${target['kind']}') ||
            '${target['work_kind'] ?? ''}'.isNotEmpty) {
          throw StateError(
              'هذا المسار للمصروف وتمويل البوابة والراجع المسجّل خارج سير العمل');
        }
        final ids = [
          for (final value in [target['id'], target['op_id']])
            if ('${value ?? ''}'.trim().isNotEmpty) '$value'.trim()
        ];
        if (ids.isEmpty) throw StateError('حركة بلا معرّف لا تُلغى آلياً');
        for (final id in ids) {
          final seen = await session.operation.query('deleted_operation_ids',
              where: 'value = ?', whereArgs: [id], limit: 1);
          if (seen.isNotEmpty) throw StateError('الحركة ملغاة مسبقاً');
        }
        final at = _now().toUtc().toIso8601String();
        await session.operation.insert('deleted_operations', {
          'row_uid': '$opId:del',
          'deleted_id': target['id'],
          'op_id': target['op_id'],
          'source': 'local',
          'at': at,
          'raw_json': jsonEncode({
            'id': target['id'],
            'opId': target['op_id'],
            'type': target['raw_type'],
            'amount': target['amount'],
            'source': 'local',
            'deletedAt': at,
            'reason': reason.trim(),
          }),
        });
        for (final id in ids.toSet()) {
          await session.operation
              .insert('deleted_operation_ids', {'value': id});
        }
        return {'targetRowUid': targetRowUid};
      },
    );
  }

  /// عكس عملية سابقة بشكل تدقيقي: لا يُحذف ولا يُعدَّل أي صف تاريخي.
  ///
  /// يُضاف قيد تعويضي من نوع معاكس بملاحظة «تعديل الدين» (يستثنيه المحرك من
  /// الإيراد المحاسبي عبر `isAdjustment`)، مع سجل تصحيح دائم. الأصل يبقى كما هو.
  Future<OperationOutcome> reverseOperation({
    required String opId,
    required String targetRowUid,
    required String reason,
    String? businessKey,
  }) {
    if (reason.trim().isEmpty) {
      throw ArgumentError('سبب العكس مطلوب');
    }
    return _operations.executeLocal(
      _request(
        opId: opId,
        kind: 'reversal',
        subjectId: targetRowUid,
        businessKey: businessKey,
      ),
      (session) async {
        final target = await _targetRow(session, targetRowUid);
        // الحركة تُعكس مرة واحدة فقط؛ الفحص داخل معاملة الكتابة نفسها.
        final reversed = await session.operation.rawQuery(
          'SELECT 1 FROM audit_corrections WHERE instr(raw_json, ?) > 0 '
          'AND instr(raw_json, ?) > 0 LIMIT 1',
          ['"kind":"reversal"', '"targetRowUid":${jsonEncode(targetRowUid)}'],
        );
        if (reversed.isNotEmpty) throw StateError('هذه الحركة معكوسة مسبقاً');
        final targetId = '${target['id'] ?? ''}';
        final targetOp = '${target['op_id'] ?? ''}';
        final targetKind = '${target['kind'] ?? ''}';
        final amount = (target['amount'] as num?)?.toDouble();
        if (amount == null || !amount.isFinite) {
          throw StateError('الحركة الأصلية بمبلغ غير صالح');
        }
        final compensation = switch (targetKind) {
          'payment' || 'cashActivation' || 'archivedDebt' => 'charge',
          'charge' => 'waiver',
          'waiver' => 'charge',
          _ => throw UnsupportedError(
              'لا يمكن عكس نوع الحركة $targetKind آلياً؛ استخدم تصحيحاً صريحاً'),
        };
        final reference = targetOp.isNotEmpty ? targetOp : targetId;
        final portalRow = '${target['source']}' == 'portal';
        await session.ledger.insertEntry(
          rowUid: '$opId:tx',
          opId: opId,
          type: compensation,
          amount: amount,
          // التعويض في مخزن الأصل نفسه، وإلا لا يغيّر رصيده.
          source: portalRow ? 'portal' : 'local',
          id: portalRow
              ? await session
                  .nextPortalEntryId('${target['portal_subscription_id']}')
              : '',
          subscriberId: '${target['subscriber_id'] ?? ''}'.isEmpty
              ? null
              : '${target['subscriber_id']}',
          portalSubscriptionId:
              '${target['portal_subscription_id'] ?? ''}'.isEmpty
                  ? null
                  : '${target['portal_subscription_id']}',
          description: 'تعديل الدين: عكس $reference — ${reason.trim()}',
          occurredAt: _now(),
        );
        await session.audit.addCorrection(
          opId,
          jsonEncode({
            'kind': 'reversal',
            'targetRowUid': targetRowUid,
            'targetId': targetId,
            'targetOpId': targetOp,
            'targetKind': targetKind,
            'compensation': compensation,
            'amount': amount,
            'reason': reason.trim(),
            'at': _now().toUtc().toIso8601String(),
          }),
          appliedAt: _now().toUtc().toIso8601String(),
        );
        return {'targetRowUid': targetRowUid, 'reversalOpId': opId};
      },
    );
  }

  /// تطبيق تصحيح التدقيق المؤكد ذرّياً:
  /// - إضافة الاستحقاقات الناقصة بمعرّفات مشتقة ثابتة،
  /// - إعادة تصنيف الحركة الأصلية (لا حذفها) مع الحفاظ على نسختها في سجل التصحيح،
  /// - سجل تدقيق دائم يمنع التطبيق المزدوج.
  Future<OperationOutcome> applyAuditCorrection({
    required CorrectionPlan plan,
    required DateTime occurredAt,
  }) {
    if (!plan.ok) throw StateError(plan.conflicts.join(' | '));
    final correction = plan.reclassify.single;
    return _operations.executeLocal(
      _request(
        opId: auditCorrectionId,
        kind: 'audit_correction',
        businessKey: 'audit:$auditCorrectionId',
      ),
      (session) async {
        final already = await session.operation.query('audit_corrections',
            where: 'id = ?', whereArgs: [auditCorrectionId], limit: 1);
        if (already.isNotEmpty) {
          throw StateError('طُبّق هذا التصحيح مسبقاً');
        }
        final targets = await session.operation.query(
          'transactions',
          where: 'id = ? AND subscriber_id = ? AND raw_type = ?',
          whereArgs: [
            '${correction['txId']}',
            '${correction['customerId']}',
            '${correction['from']}',
          ],
          limit: 1,
        );
        if (targets.isEmpty) {
          throw StateError('الحركة المستهدفة غير موجودة أو تغيّر نوعها');
        }
        final target = targets.first;
        final stamp = occurredAt.toUtc().toIso8601String();

        var index = 0;
        for (final charge in plan.addCharges) {
          await session.ledger.insertEntry(
            rowUid: '$auditCorrectionId:charge:$index',
            opId: '$auditCorrectionId:${charge['customerId']}',
            type: 'charge',
            amount: (charge['amount'] as num).toDouble(),
            subscriberId: '${charge['customerId']}',
            description: '${charge['note'] ?? ''}',
            extras: {
              'auditCorrection': auditCorrectionId,
              'sourceReceiptId': charge['receiptId'],
            },
            occurredAt: occurredAt,
          );
          index++;
        }

        await session.ledger.reclassifyTransaction(
          '${target['row_uid']}',
          expectedRawType: '${correction['from']}',
          newRawType: '${correction['to']}',
          description: 'قبض فعلي (كان مسجلاً إسقاطاً بالخطأ)',
        );

        await session.audit.addCorrection(
          auditCorrectionId,
          jsonEncode({
            'at': stamp,
            'before': plan.before,
            'after': plan.after,
            'original': jsonDecode('${target['raw_json']}'),
          }),
          appliedAt: stamp,
        );
        return {'applied': auditCorrectionId};
      },
    );
  }

  /// إقفال دورة مالية: سجل تاريخي غير قابل للتعديل، مع مدينيها ولقطة عملياتها.
  ///
  /// [expectedRevision]: إصدار البيانات المالية الذي حُسب منه الملخص؛ تغيّره قبل
  /// الكتابة يرفض الإقفال.
  Future<OperationOutcome> recordClosedPeriod(ClosedPeriodInput input,
      {String? expectedRevision}) {
    if (input.id.trim().isEmpty || input.opId.trim().isEmpty) {
      throw ArgumentError('معرّف الدورة والعمليات مطلوبان');
    }
    if (!input.cycleTo.isAfter(input.cycleFrom)) {
      throw ArgumentError('نهاية الدورة يجب أن تكون بعد بدايتها');
    }
    final debtorTotal =
        input.debtors.fold<double>(0, (sum, d) => sum + d.debt);
    final declaredTotal = input.summary['debtTotal'];
    if (declaredTotal != null && (declaredTotal - debtorTotal).abs() > 0.0001) {
      throw ArgumentError('مجموع المدينين لا يطابق debtTotal');
    }
    return _operations.executeLocal(
      _request(
        opId: input.opId,
        kind: 'closed_period',
        subjectId: input.id,
      ),
      (session) async {
        if (expectedRevision != null) {
          final current = await FinancialRevision.of(session.operation.raw);
          if (current != expectedRevision) {
            throw StaleAllocationSnapshotException(expectedRevision, current);
          }
        }
        final existing = await session.operation.query('closed_periods',
            where: 'id = ? OR op_id = ?',
            whereArgs: [input.id, input.opId],
            limit: 1);
        if (existing.isNotEmpty) {
          throw StateError('الدورة مقفلة مسبقاً');
        }
        const summaryColumns = {
          'collected', 'expenses', 'portalFunding', 'activationCosts',
          'activations', 'activationsAmount', 'priorDebtCollected',
          'currentDebtCollected', 'rebateReceived', 'archivedDebtCollected',
          'netCashFlow', 'previousDebtCollected', 'subscriptionNetFlow',
        };
        final summary = <String, Object?>{};
        for (final entry in input.summary.entries) {
          if (entry.key == 'debtTotal') continue; // يُحسب من المدينين
          if (!summaryColumns.contains(entry.key)) {
            throw ArgumentError('حقل ملخص غير معروف: ${entry.key}');
          }
          summary[_snake(entry.key)] = entry.value;
        }
        await session.closedPeriods.insertPeriod({
          'id': input.id,
          'op_id': input.opId,
          'kind': 'cycle',
          'month': input.month,
          'cycle_from': input.cycleFrom.toUtc().toIso8601String(),
          'cycle_to': input.cycleTo.toUtc().toIso8601String(),
          'closed_at': _now().toUtc().toIso8601String(),
          ...summary,
          'owner_due': input.ownerDue,
          'owner_paid': input.ownerPaid,
          'note': input.note.trim(),
          'debt_total': debtorTotal,
          'raw_json': jsonEncode({
            'id': input.id,
            'opId': input.opId,
            'month': input.month,
            'cycleFrom': input.cycleFrom.toUtc().toIso8601String(),
            'cycleTo': input.cycleTo.toUtc().toIso8601String(),
            'summary': input.summary,
            'ownerDue': input.ownerDue,
            'ownerPaid': input.ownerPaid,
            'note': input.note,
          }),
        });
        for (final debtor in input.debtors) {
          await session.closedPeriods.addDebtor(
            periodId: input.id,
            subscriberId: debtor.id,
            debt: debtor.debt,
            name: debtor.name,
            phone: debtor.phone,
          );
        }
        for (final uid in input.uids) {
          await session.closedPeriods.addUid(input.id, uid);
        }
        return {'periodId': input.id};
      },
    );
  }
}

String _snake(String camel) => camel.replaceAllMapped(
    RegExp('[A-Z]'), (m) => '_${m.group(0)!.toLowerCase()}');

