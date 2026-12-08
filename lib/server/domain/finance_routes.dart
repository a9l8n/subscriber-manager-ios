import '../../data/access/read_session.dart';
import '../../data/finance/financial_dashboard.dart';
import '../../data/operations/financial_operation_service.dart';
import '../../data/operations/financial_workflow_service.dart';
import '../../data/repositories/owner_repository.dart';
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

String _idempotencyKey(ApiRequestContext ctx) {
  final key = (ctx.header('idempotency-key') ?? '').trim();
  if (key.isEmpty) {
    throw ApiError.badRequest('ترويسة Idempotency-Key مطلوبة لهذه العملية');
  }
  return key;
}

String _fundingAccount(ApiRequestContext ctx, Map<String, Object?> body) {
  final value = ctx.optionalString(body, 'fundingAccount') ?? 'cash';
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
        final month = requested.isEmpty
            ? BaghdadTime.monthKey(BaghdadTime.nowWall(services.clock()))
            : requested;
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
  ];
}
