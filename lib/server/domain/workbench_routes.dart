import '../../data/db/unit_of_work.dart';
import '../../data/operations/financial_operation_service.dart';
import '../../data/operations/financial_workflow_service.dart';
import '../../data/finance/owner_workbench.dart';
import '../../data/write/financial_write_session.dart';
import '../../services/finance/owner_reconciliation.dart';
import '../../services/finance/smart_workflow.dart';
import '../api_server.dart';
import '../permissions.dart';
import 'domain_support.dart';

Set<BoxAccount> _accounts(Object? raw) {
  if (raw == null) return {};
  if (raw is! List) throw ApiError.badRequest('قائمة الصناديق غير صالحة');
  return {for (final name in raw) _account('$name')};
}

BoxAccount _account(String name) =>
    BoxAccount.values.where((a) => a.name == name).firstOrNull ??
    (throw ApiError.badRequest('صندوق غير معروف: $name'));

Map<BoxAccount, double> _amounts(Object? raw) {
  if (raw is! Map) throw ApiError.badRequest('الحقل "amounts" مطلوب');
  return {
    for (final entry in raw.entries)
      _account('${entry.key}'): entry.value is num
          ? (entry.value as num).toDouble()
          : (throw ApiError.badRequest('مبلغ غير صالح'))
  };
}

int? _whole(Map<String, Object?> body, String field) {
  final value = body[field];
  if (value == null) return null;
  if (value is int) return value;
  throw ApiError.badRequest('الحقل "$field" يجب أن يكون عدداً صحيحاً');
}

/// مطابقة صناديق المالك (للمدير) وحركات «سير العمل الذكي» وتعديل الدين.
List<ApiRoute> workbenchRoutes(DomainServices services) {
  Future<ApiResult> write(
    ApiRequestContext ctx,
    Future<OperationOutcome> Function(FinancialWorkflowService workflow,
            String opId, Map<String, Object?> body)
        run,
  ) async {
    final body = ctx.requireObjectBody();
    final key = requireIdempotencyKey(ctx);
    final opId = await ApiOperationId.derive(
        deviceId: ctx.requireAuth.deviceId, idempotencyKey: key);
    try {
      return operationResult(await run(
          FinancialWorkflowService(db: services.db, now: services.clock),
          opId,
          body));
    } on ApiError {
      rethrow;
    } catch (error) {
      if (error is StateError) throw ApiError.badRequest(error.message);
      throw writeErrorToApi(error);
    }
  }

  ApiRoute owner(
          String path,
          String kind,
          Future<void> Function(OwnerWorkbench bench, String opId,
                  Map<String, Object?> body)
              run) =>
      ApiRoute(
        method: 'POST',
        path: path,
        permission: Permission.serverAdmin,
        idempotent: true,
        handler: (ctx) => write(
            ctx,
            (workflow, opId, body) => workflow.ownerWorkbench(
                  opId: opId,
                  kind: kind,
                  payload: body,
                  run: (bench) => run(bench, opId, body),
                )),
      );

  return [
    ApiRoute(
      method: 'GET',
      path: '/api/v1/finance/reconciliation',
      permission: Permission.serverAdmin,
      handler: (ctx) => UnitOfWork(services.db).run((txn) async {
        final bench =
            OwnerWorkbench(FinancialWriteSession(txn), now: services.clock);
        final expected = await bench.expectedBalances();
        return ApiResult(200, {
          'opening': await bench.opening(),
          'matches': await bench.matches(),
          'resetHistory': await bench.resetHistory(),
          'expected': {for (final e in expected.entries) e.key.name: e.value},
          'inputs': await bench.comparisonInputs(),
          'resetRevision': await bench.resetRevision(),
        });
      }),
    ),
    owner('/api/v1/finance/reconciliation/opening', 'owner_opening',
        (bench, opId, body) {
      final date = DateTime.tryParse('${body['date']}');
      if (date == null) throw ApiError.badRequest('الحقل "date" مطلوب');
      return bench.saveOpening(date, _amounts(body['amounts']),
          includeTime: body['includeTime'] == true);
    }),
    owner('/api/v1/finance/reconciliation/matches', 'owner_match',
        (bench, opId, body) =>
            bench.saveMatch(opId, _amounts(body['amounts']))),
    owner('/api/v1/finance/reconciliation/reset', 'owner_reset',
        (bench, opId, body) => bench.reset(
              opId,
              revision: '${body['revision']}',
              zero: _accounts(body['zero']),
              clearOpening: body['clearOpening'] == true,
              closeOwnerCycle: body['closeOwnerCycle'] == true,
              carryCapital: body['carryCapital'] == true,
              carryOwnerDue: body['carryOwnerDue'] == true,
              carryOpenings: _accounts(body['carryOpenings']),
            )),
    owner('/api/v1/finance/reconciliation/restore', 'owner_reset_restore',
        (bench, opId, body) =>
            bench.restoreLastReset('${body['resetId']}', opId)),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/finance/smart-work',
      permission: Permission.financeWrite,
      idempotent: true,
      handler: (ctx) => write(ctx, (workflow, opId, body) {
        final kind = WorkKind.values
            .where((k) => k.name == body['kind'])
            .firstOrNull;
        if (kind == null) throw ApiError.badRequest('نوع الحركة غير معروف');
        final amount = _whole(body, 'amount');
        if (amount == null) throw ApiError.badRequest('الحقل "amount" مطلوب');
        return workflow.ownerWorkbench(
          opId: opId,
          kind: 'smart_work',
          payload: body,
          run: (bench) => bench.saveSmartWork(
            id: opId,
            kind: kind,
            amount: amount,
            month: ctx.requireString(body, 'month'),
            account: ctx.optionalString(body, 'account'),
            expenseCategory:
                WorkExpenseCategory.fromStored(body['expenseCategory']),
            ref: ctx.optionalString(body, 'ref') ?? '',
            item: ctx.optionalString(body, 'item') ?? '',
            salePrice: _whole(body, 'salePrice'),
            capitalPart: _whole(body, 'capitalPart'),
            subscriber: ctx.optionalString(body, 'subscriber') ?? '',
            note: ctx.optionalString(body, 'note') ?? '',
            confirmSimilar: body['confirmSimilar'] == true,
          ),
        );
      }),
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/finance/debt-adjustments',
      permission: Permission.financeWrite,
      idempotent: true,
      handler: (ctx) => write(ctx, (workflow, opId, body) {
        final target = optionalAmount(body, 'target');
        if (target == null) throw ApiError.badRequest('الحقل "target" مطلوب');
        return workflow.adjustDebt(
          opId: opId,
          subscriberId: ctx.requireString(body, 'subscriberId'),
          target: target,
          note: ctx.optionalString(body, 'note') ?? '',
          expectedDebt: optionalAmount(body, 'expectedDebt'),
        );
      }),
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/finance/removals',
      permission: Permission.financeWrite,
      idempotent: true,
      handler: (ctx) => write(
          ctx,
          (workflow, opId, body) => workflow.removeEntry(
                opId: opId,
                targetRowUid: ctx.requireString(body, 'targetRowUid'),
                reason: ctx.requireString(body, 'reason'),
              )),
    ),
    ApiRoute(
      method: 'PUT',
      path: '/api/v1/finance/merge-policy/:id',
      permission: Permission.financeWrite,
      idempotent: true,
      handler: (ctx) async {
        final body = ctx.requireObjectBody();
        final id = (ctx.pathParams['id'] ?? '').trim();
        final policy = ctx.optionalString(body, 'policy');
        if (id.isEmpty) throw ApiError.badRequest('معرّف الاشتراك مطلوب');
        // كالتطبيق: 'customer' يعتمد رصيد العميل وحده، وغيره يلغي الاستثناء.
        await UnitOfWork(services.db).run((txn) async {
          if (policy == 'customer') {
            await FinancialWriteSession(txn).debts.putMergePolicy(id, 'customer');
          } else {
            await txn.delete('debt_merge_policy',
                where: 'subscription_id = ?', whereArgs: [id]);
          }
        });
        return ApiResult(200, {
          'subscriptionId': id,
          'policy': policy == 'customer' ? 'customer' : null,
        });
      },
    ),
  ];
}
