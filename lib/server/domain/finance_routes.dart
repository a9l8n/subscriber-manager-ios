import '../../data/access/read_session.dart';
import '../../data/finance/financial_dashboard.dart';
import '../../data/models/ledger_rows.dart';
import '../../data/operations/financial_operation_service.dart';
import '../../data/operations/financial_workflow_service.dart';
import '../../data/db/unit_of_work.dart';
import '../../data/repositories/owner_repository.dart';
import '../../data/write/financial_write_session.dart';
import '../../services/finance/finance_engine.dart';
import '../../services/finance/finance_time.dart';
import '../api_server.dart';
import '../clock.dart';
import '../permissions.dart';
import 'domain_support.dart';

const OwnerRepository _owner = OwnerRepository();

final RegExp _monthPattern = RegExp(r'^\d{4}-(0[1-9]|1[0-2])$');

/// وصف مالي كامل كأرقام فقط: نفس حقول المحرك والخصومات المحسوبة بلا أي تغيير
/// في المعادلات. يستهلكها السيرفر من `FinanceEngine` نفسه المستخدم في التطبيق.
bool _isDay(String value) {
  final parsed = DateTime.tryParse(value);
  return parsed != null &&
      RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value) &&
      parsed.toIso8601String().startsWith(value);
}

Map<String, Object?> financeSummaryJson(FinSummary s) => {
      'range': {'from': isoStamp(s.range.from), 'to': isoStamp(s.range.to)},
      'payments': s.payments,
      'cashActivations': s.cashActivations,
      'expenses': s.expenses,
      'rebateReceived': s.rebateReceived,
      'fundingByAccount': {
        for (final entry in s.fundingByAccount.entries)
          entry.key.name: entry.value,
      },
      'activationCosts': s.activationCosts,
      'waived': s.waived,
      'newCharges': s.newCharges,
      'priorDebtCollected': s.priorDebtCollected,
      'adjustCharges': s.adjustCharges,
      'adjustWaivers': s.adjustWaivers,
      'rebateAccrued': s.rebateAccrued,
      'unpairedDebtActivation': s.unpairedDebtActivation,
      'unclassifiedPayments': s.unclassifiedPayments,
      'archivedDebtCollected': s.archivedDebtCollected,
      'workLiquidAdjustment': s.workLiquidAdjustment,
      'workCashAdjustment': s.workCashAdjustment,
      'archivedDebtCount': s.archivedDebtCount,
      'previousCollections': [
        for (final item in s.previousCollections)
          {
            'uid': item.tx.uid,
            'subject': item.tx.subject,
            'name': item.tx.name,
            'kind': item.tx.kind.name,
            'amount': item.amount,
          }
      ],
      'counts': {
        'payments': s.paymentsCount,
        'cashActivations': s.cashActivationsCount,
        'debtActivations': s.debtActivationsCount,
        'expenses': s.expensesCount,
        'payers': s.payers,
        'unclassified': s.unclassifiedCount,
        'unpaired': s.unpairedCount,
      },
      // القيم المشتقة من المحرك نفسه (لا يُعاد حساب أي معادلة هنا).
      'derived': {
        'collected': s.collected,
        'netCashFlow': s.netCashFlow,
        'previousDebtCollected': s.previousDebtCollected,
        'cycleSubscriptionReceipts': s.cycleSubscriptionReceipts,
        'subscriptionNetFlow': s.subscriptionNetFlow,
        'cashBoxFlow': s.cashBoxFlow,
        'accrualRevenue': s.accrualRevenue,
        'recognizedCosts': s.recognizedCosts,
        'netProfitAccrual': s.netProfitAccrual,
        'collectedOnCurrent': s.collectedOnCurrent,
        'portalFunding': s.portalFunding,
      },
    };

String _idempotencyKey(ApiRequestContext ctx) => requireIdempotencyKey(ctx);

String _fundingAccount(ApiRequestContext ctx, Map<String, Object?> body) {
  return _optionalFundingAccount(ctx, body) ?? 'cash';
}

String? _optionalFundingAccount(
    ApiRequestContext ctx, Map<String, Object?> body) {
  final value = ctx.optionalString(body, 'fundingAccount');
  if (value == null) return null;
  final known = FinanceAccount.values.map((account) => account.name);
  if (!known.contains(value)) {
    throw ApiError.badRequest(
        'الحقل "fundingAccount" يجب أن يكون أحد: ${known.join(', ')}');
  }
  return value;
}

void _rejectClientOperationId(Map<String, Object?> body) {
  if (body.containsKey('operationId')) {
    throw ApiError.badRequest(
        'معرّف العملية يُشتق على السيرفر من مفتاح التكرار ولا يُرسل من العميل');
  }
}

Future<ApiResult> _runWrite(
  ApiRequestContext ctx,
  DomainServices services,
  Future<OperationOutcome> Function(FinancialWorkflowService workflow, String opId)
      run,
) async {
  final body = ctx.requireObjectBody();
  _rejectClientOperationId(body);
  final key = _idempotencyKey(ctx);
  final opId = await ApiOperationId.derive(
      deviceId: ctx.requireAuth.deviceId, idempotencyKey: key);
  final workflow =
      FinancialWorkflowService(db: services.db, now: services.clock);
  try {
    return operationResult(await run(workflow, opId));
  } on ApiError {
    rethrow;
  } catch (error) {
    throw writeErrorToApi(error);
  }
}

/// مسارات المالية على الـAPI المركزي:
/// - قراءة الملخص من نفس محرك المالية، وسطور الترحيل والديون ودفتر المالك كما هي.
/// - كتابة الدفعات والاستحقاقات عبر `FinancialWorkflowService` نفسه (بلا معادلة
///   جديدة)، بمعرّف عملية دائم مشتق ومفتاح تكرار إلزامي.
List<ApiRoute> financeRoutes(DomainServices services) {
  final dashboard = FinancialDashboard(services.db);

  return [
    ApiRoute(
      method: 'GET',
      path: '/api/v1/finance/summary',
      permission: Permission.financeRead,
      handler: (ctx) async {
        final requested = (ctx.query['month'] ?? '').trim();
        // بلا شهر صريح: الدورة المفتوحة الحالية (من آخر إقفال حساب) كما تعرضها
        // الشاشات، لا الشهر التقويمي الذي قد يضم عمليات دورة مقفولة.
        if (requested.isEmpty) {
          final closed = await ReadSession.run(services.db, (session) async {
            final rows = await session.query('closed_periods');
            DateTime? last;
            for (final row in rows) {
              final to = DateTime.tryParse('${row['cycle_to'] ?? ''}')?.toUtc();
              if (to != null && (last == null || to.isAfter(last))) last = to;
            }
            return last;
          });
          final open = FinRange(closed ?? FinRange.originWall, DateTime.utc(9999));
          final summary = await dashboard.summary(open);
          return ApiResult(200, {
            'month':
                BaghdadTime.monthKey(BaghdadTime.nowWall(services.clock())),
            'cycleFrom': open.from.toIso8601String(),
            ...financeSummaryJson(summary),
          });
        }
        final month = requested;
        if (!_monthPattern.hasMatch(month)) {
          throw ApiError.badRequest('الحقل "month" يجب أن يكون بصيغة yyyy-MM');
        }
        final summary = await dashboard.monthSummary(month);
        return ApiResult(200, {
          'month': month,
          ...financeSummaryJson(summary),
        });
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/finance/debts',
      permission: Permission.financeRead,
      handler: (ctx) async {
        final limit = queryInt(ctx, 'limit', fallback: 50, min: 1, max: 200);
        final offset =
            queryInt(ctx, 'offset', fallback: 0, min: 0, max: 1 << 30);
        return ReadSession.run(services.db, (session) async {
          final total = await session.count('debt_mirror');
          final rows = await session.rawQuery(
            '''
            SELECT d.subscription_id, d.amount, p.policy,
              (SELECT s.id FROM subscribers s
                WHERE s.portal_subscription_id = d.subscription_id OR s.id = d.subscription_id
                ORDER BY (s.id = d.subscription_id) DESC, s.legacy_seq ASC LIMIT 1) AS subscriber_id,
              (SELECT s.name FROM subscribers s
                WHERE s.portal_subscription_id = d.subscription_id OR s.id = d.subscription_id
                ORDER BY (s.id = d.subscription_id) DESC, s.legacy_seq ASC LIMIT 1) AS name,
              (SELECT s.username FROM subscribers s
                WHERE s.portal_subscription_id = d.subscription_id OR s.id = d.subscription_id
                ORDER BY (s.id = d.subscription_id) DESC, s.legacy_seq ASC LIMIT 1) AS username
            FROM debt_mirror d
            LEFT JOIN debt_merge_policy p ON p.subscription_id = d.subscription_id
            ORDER BY d.subscription_id ASC LIMIT ? OFFSET ?
            ''',
            [limit, offset],
          );
          return ApiResult(200, {
            'items': [
              for (final row in rows)
                {
                  'subscriptionId': row['subscription_id'],
                  'amount': row['amount'],
                  'mergePolicy': row['policy'],
                  'subscriber': row['subscriber_id'] == null
                      ? null
                      : {
                          'id': row['subscriber_id'],
                          'name': row['name'],
                          'username': row['username'],
                        },
                }
            ],
            'total': total,
            'limit': limit,
            'offset': offset,
          });
        });
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/finance/owner',
      // دفتر المالك بيانات مالك حساسة: للمالك/مدير السيرفر فقط.
      permission: Permission.serverAdmin,
      handler: (ctx) async {
        final limit = queryInt(ctx, 'limit', fallback: 100, min: 1, max: 500);
        final offset =
            queryInt(ctx, 'offset', fallback: 0, min: 0, max: 1 << 30);
        final summary = await UnitOfWork(services.db)
            .run((txn) => FinancialWriteSession(txn).ownerSummary());
        return ReadSession.run(services.db, (session) async {
          final all = await _owner.entries(session);
          final documents = await _owner.documents(session);
          return ApiResult(200, {
            'entries': [
              for (final entry in all.skip(offset).take(limit))
                {
                  'id': entry.id,
                  'kind': entry.kind,
                  'amount': entry.amount,
                  'entryDate': entry.entryDate,
                  'note': entry.note,
                  'voided': entry.voided,
                  'toCard': entry.toCard,
                  'cashAffected': entry.cashAffected,
                }
            ],
            'total': all.length,
            'limit': limit,
            'offset': offset,
            'documents': documents,
            'summary': {
              'capitalIn': summary.capitalIn,
              'capitalOut': summary.capitalOut,
              'capitalOutstanding': summary.capitalOutstanding,
              'withdrawals': summary.withdrawals,
              'rebateShare': summary.rebateShare,
              'settlements': summary.settlements,
              'totalDue': summary.totalDue,
            },
          });
        });
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/finance/operations',
      permission: Permission.financeRead,
      handler: (ctx) async {
        final limit = queryInt(ctx, 'limit', fallback: 50, min: 1, max: 200);
        final offset =
            queryInt(ctx, 'offset', fallback: 0, min: 0, max: 1 << 30);
        final clauses = <String>[];
        final args = <Object?>[];
        final subscriberId = (ctx.query['subscriberId'] ?? '').trim();
        if (subscriberId.isNotEmpty) {
          clauses.add('(subscriber_id = ? OR portal_subscription_id = ?)');
          args.addAll([subscriberId, subscriberId]);
        }
        final kind = (ctx.query['kind'] ?? '').trim();
        if (kind.isNotEmpty) {
          clauses.add('kind = ?');
          args.add(kind);
        }
        final source = (ctx.query['source'] ?? '').trim();
        if (source.isNotEmpty) {
          if (source != 'local' && source != 'portal') {
            throw ApiError.badRequest(
                'الحقل "source" يجب أن يكون local أو portal');
          }
          clauses.add('source = ?');
          args.add(source);
        }
        final where = clauses.isEmpty ? null : clauses.join(' AND ');
        return ReadSession.run(services.db, (session) async {
          final total = await session.count('transactions',
              where: where, whereArgs: args);
          final rows = await session.query(
            'transactions',
            where: where,
            whereArgs: args,
            orderBy: 'legacy_seq DESC, row_uid DESC',
            limit: limit,
            offset: offset,
          );
          return ApiResult(200, {
            'items': [
              for (final row in rows) ledgerEntryJson(LedgerEntryRow(row))
            ],
            'total': total,
            'limit': limit,
            'offset': offset,
          });
        });
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/finance/payments',
      permission: Permission.financeWrite,
      idempotent: true,
      handler: (ctx) => _runWrite(ctx, services, (workflow, opId) {
        final body = ctx.requireObjectBody();
        return workflow.recordPayment(
          opId: opId,
          subscriberId: ctx.requireString(body, 'subscriberId'),
          amount: requireAmount(body, 'amount'),
          expectedDebt: optionalAmount(body, 'expectedDebt'),
          note: ctx.optionalString(body, 'note') ?? '',
          fundingAccount: _fundingAccount(ctx, body),
          priorDebt: body['priorDebt'] == true,
          businessKey: ctx.optionalString(body, 'businessKey'),
          occurredAt: optionalDate(body, 'occurredAt'),
        );
      }),
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/finance/charges',
      permission: Permission.financeWrite,
      idempotent: true,
      handler: (ctx) => _runWrite(ctx, services, (workflow, opId) {
        final body = ctx.requireObjectBody();
        return workflow.recordCharge(
          opId: opId,
          subscriberId: ctx.requireString(body, 'subscriberId'),
          amount: requireAmount(body, 'amount', allowZero: true),
          note: ctx.optionalString(body, 'note') ?? '',
          expectedDebt: optionalAmount(body, 'expectedDebt'),
          businessKey: ctx.optionalString(body, 'businessKey'),
          occurredAt: optionalDate(body, 'occurredAt'),
        );
      }),
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/finance/activations',
      permission: Permission.financeWrite,
      idempotent: true,
      handler: (ctx) => _runWrite(ctx, services, (workflow, opId) {
        final body = ctx.requireObjectBody();
        return workflow.recordActivation(
          opId: opId,
          subscriptionId: ctx.requireString(body, 'subscriptionId'),
          amount: requireAmount(body, 'amount', allowZero: true),
          paid: requireBool(body, 'paid'),
          portalCost: optionalAmount(body, 'portalCost'),
          chargeNote: ctx.optionalString(body, 'chargeNote') ?? '',
          payNote: ctx.optionalString(body, 'payNote'),
          username: ctx.optionalString(body, 'username'),
          businessKey: ctx.optionalString(body, 'businessKey'),
          occurredAt: optionalDate(body, 'occurredAt'),
        );
      }),
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/finance/expenses',
      permission: Permission.financeWrite,
      idempotent: true,
      handler: (ctx) => _runWrite(ctx, services, (workflow, opId) {
        final body = ctx.requireObjectBody();
        return workflow.recordExpense(
          opId: opId,
          amount: requireAmount(body, 'amount'),
          category: ctx.requireString(body, 'category'),
          note: ctx.optionalString(body, 'note') ?? '',
          fundingAccount: _fundingAccount(ctx, body),
          businessKey: ctx.optionalString(body, 'businessKey'),
          occurredAt: optionalDate(body, 'occurredAt'),
        );
      }),
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/finance/rebates',
      permission: Permission.financeWrite,
      idempotent: true,
      handler: (ctx) => _runWrite(ctx, services, (workflow, opId) {
        final body = ctx.requireObjectBody();
        final forMonth = ctx.requireString(body, 'forMonth');
        if (!_monthPattern.hasMatch(forMonth)) {
          throw ApiError.badRequest('الحقل "forMonth" يجب أن يكون بصيغة yyyy-MM');
        }
        return workflow.recordRebate(
          opId: opId,
          amount: requireAmount(body, 'amount'),
          forMonth: forMonth,
          note: ctx.optionalString(body, 'note') ?? '',
          fundingAccount: _optionalFundingAccount(ctx, body),
          businessKey: ctx.optionalString(body, 'businessKey'),
          occurredAt: optionalDate(body, 'occurredAt'),
        );
      }),
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/finance/owner-entries',
      permission: Permission.serverAdmin,
      idempotent: true,
      handler: (ctx) => _runWrite(ctx, services, (workflow, opId) async {
        final body = ctx.requireObjectBody();
        final date = ctx.requireString(body, 'date');
        if (DateTime.tryParse(date) == null) {
          throw ApiError.badRequest('الحقل "date" ليس تاريخاً صالحاً');
        }
        try {
          return await workflow.recordOwnerEntry(
            opId: opId,
            kind: ctx.requireString(body, 'kind'),
            amount: requireAmount(body, 'amount'),
            date: date,
            note: ctx.optionalString(body, 'note') ?? '',
            cashAffected: body.containsKey('cashAffected')
                ? requireBool(body, 'cashAffected')
                : true,
            businessKey: ctx.optionalString(body, 'businessKey'),
          );
        } on StateError catch (error) {
          throw ApiError.badRequest('${error.message}');
        }
      }),
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/finance/archived-debt-collections',
      permission: Permission.financeWrite,
      idempotent: true,
      handler: (ctx) => _runWrite(ctx, services, (workflow, opId) async {
        final body = ctx.requireObjectBody();
        // لقطة التخصيص من نفس المحرك، ويُتحقق من إصدارها داخل معاملة الكتابة.
        final snapshot = await dashboard.snapshot();
        return workflow.collectArchivedDebt(
          opId: opId,
          subscriberId: ctx.requireString(body, 'subscriberId'),
          amount: requireAmount(body, 'amount'),
          archiveCycleId: ctx.requireString(body, 'archiveCycleId'),
          expectedDebt: optionalAmount(body, 'expectedDebt'),
          note: ctx.optionalString(body, 'note') ?? 'تسديد دين مؤرشف',
          fundingAccount: _optionalFundingAccount(ctx, body),
          businessKey: ctx.optionalString(body, 'businessKey'),
          occurredAt: optionalDate(body, 'occurredAt'),
          allocationSnapshot: snapshot,
        );
      }),
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/finance/owner-entries/:id/void',
      permission: Permission.serverAdmin,
      idempotent: true,
      handler: (ctx) => _runWrite(ctx, services, (workflow, opId) {
        final body = ctx.requireObjectBody();
        return workflow.voidOwnerEntry(
          opId: opId,
          entryId: ctx.pathParams['id'] ?? '',
          reason: ctx.requireString(body, 'reason'),
        );
      }),
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/finance/credit-settlements',
      permission: Permission.financeWrite,
      idempotent: true,
      handler: (ctx) => _runWrite(ctx, services, (workflow, opId) {
        final body = ctx.requireObjectBody();
        return workflow.settleCredit(
          opId: opId,
          customerId: ctx.requireString(body, 'customerId'),
          amount: requireAmount(body, 'amount'),
        );
      }),
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/finance/promises',
      permission: Permission.financeRead,
      handler: (ctx) async {
        final all = await UnitOfWork(services.db)
            .run((txn) => FinancialWriteSession(txn).debtPromises());
        return ApiResult(200, {
          'items': [
            for (final entry in all.entries)
              if (entry.value case final Map value)
                {
                  'subscriberId': entry.key,
                  'date': value['d'],
                  'name': value['n'],
                }
          ],
        });
      },
    ),
    ApiRoute(
      method: 'PUT',
      path: '/api/v1/finance/promises/:id',
      permission: Permission.financeWrite,
      idempotent: true,
      handler: (ctx) async {
        final body = ctx.requireObjectBody();
        final id = (ctx.pathParams['id'] ?? '').trim();
        final day = ctx.optionalString(body, 'date');
        if (id.isEmpty) throw ApiError.badRequest('معرّف المشترك مطلوب');
        if (day != null && !_isDay(day)) {
          throw ApiError.badRequest(
              'الحقل "date" يجب أن يكون بصيغة yyyy-MM-dd');
        }
        final name = ctx.optionalString(body, 'name') ?? '';
        await UnitOfWork(services.db).run((txn) =>
            FinancialWriteSession(txn).setDebtPromise(id, day, name));
        return ApiResult(200, {'subscriberId': id, 'date': day});
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/finance/reversals',
      permission: Permission.financeWrite,
      idempotent: true,
      handler: (ctx) => _runWrite(ctx, services, (workflow, opId) {
        final body = ctx.requireObjectBody();
        return workflow.reverseOperation(
          opId: opId,
          targetRowUid: ctx.requireString(body, 'targetRowUid'),
          reason: ctx.requireString(body, 'reason'),
          businessKey: ctx.optionalString(body, 'businessKey'),
        );
      }),
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/finance/owner-settlements',
      permission: Permission.serverAdmin,
      idempotent: true,
      handler: (ctx) => _runWrite(ctx, services, (workflow, opId) {
        final body = ctx.requireObjectBody();
        final amount = optionalAmount(body, 'amount');
        final full = body.containsKey('full') ? requireBool(body, 'full') : false;
        if (!full && amount == null) {
          throw ApiError.badRequest(
              'حدد "amount" أو اجعل "full" صحيحاً لتسديد كل المستحق');
        }
        return workflow.settleOwner(
          opId: opId,
          amount: amount,
          full: full,
          date: ctx.optionalString(body, 'date'),
          alreadyDeducted: body['alreadyDeducted'] == true,
          note: ctx.optionalString(body, 'note') ?? '',
          businessKey: ctx.optionalString(body, 'businessKey'),
        );
      }),
    ),
  ];
}
