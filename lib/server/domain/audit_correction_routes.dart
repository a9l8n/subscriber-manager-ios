import 'package:sqflite/sqflite.dart';

import '../../data/access/read_session.dart';
import '../../data/operations/financial_workflow_service.dart';
import '../../services/finance/audit_corrections.dart';
import '../api_server.dart';
import '../audit_log.dart';
import '../permissions.dart';
import 'domain_support.dart';

/// يخطط تصحيح التدقيق من القاعدة نفسها (دالة نقية `planAuditCorrections`)
/// بلا أي كتابة. كل الشروط يجب أن تطابق وإلا فلا يُنفَّذ شيء إطلاقاً.
Future<({CorrectionPlan plan, bool applied})> _plan(Database db) =>
    ReadSession.run(db, (session) async {
      final customers =
          await session.query('subscribers', orderBy: 'legacy_seq ASC, id ASC');
      final transactions = await session.query('transactions',
          orderBy: 'legacy_seq ASC, row_uid ASC');
      final corrections = await session.query('audit_corrections');
      final applied = {for (final row in corrections) '${row['id']}'};
      final plan = planAuditCorrections(
        customers: [
          for (final c in customers)
            {
              'id': c['id'],
              'portalSubscriptionId': c['portal_subscription_id'],
              'openingDebt': c['opening_debt'],
              'ledgerV': c['ledger_version'],
              'ledgerAdjust': c['ledger_adjust'],
              'debt': c['legacy_debt'],
            }
        ],
        transactions: [
          for (final t in transactions)
            {
              'id': t['id'],
              'opId': t['op_id'],
              'type': t['raw_type'],
              'amount': t['amount'],
              'customerId': t['subscriber_id'],
              'voided': ((t['removed'] as num?) ?? 0) != 0,
            }
        ],
        applied: applied,
      );
      return (plan: plan, applied: applied.contains(auditCorrectionId));
    });

Map<String, Object?> _planJson(CorrectionPlan plan, {required bool applied}) =>
    {
      'id': auditCorrectionId,
      'applied': applied,
      'ok': plan.ok,
      'conflicts': plan.conflicts,
      'before': plan.before,
      if (plan.after.isNotEmpty) 'after': plan.after,
      'addCharges': plan.addCharges,
      'reclassify': plan.reclassify,
    };

/// تصحيح التدقيق المحاسبي لمرة واحدة (CS2):
/// - القراءة تعرض الخطة فقط ولا تكتب.
/// - التطبيق ذرّي عبر `FinancialWorkflowService.applyAuditCorrection` نفسه،
///   بصلاحية مالك السيرفر، ومفتاح تكرار إلزامي، وتدقيق دائم.
List<ApiRoute> auditCorrectionRoutes(DomainServices services) => [
      ApiRoute(
        method: 'GET',
        path: '/api/v1/finance/audit-corrections',
        permission: Permission.serverAdmin,
        handler: (ctx) async {
          final result = await _plan(services.db);
          return ApiResult(
              200, _planJson(result.plan, applied: result.applied));
        },
      ),
      ApiRoute(
        method: 'POST',
        path: '/api/v1/finance/audit-corrections',
        permission: Permission.serverAdmin,
        idempotent: true,
        handler: (ctx) async {
          requireIdempotencyKey(ctx);
          final body =
              ctx.body == null ? <String, Object?>{} : ctx.requireObjectBody();
          final occurredAt =
              optionalDate(body, 'occurredAt') ?? services.clock();
          final result = await _plan(services.db);
          if (result.applied) {
            throw const ApiError(
                409, 'already_applied', 'طُبّق هذا التصحيح مسبقاً');
          }
          final plan = result.plan;
          if (!plan.ok) {
            throw ApiError(
                409,
                'correction_conflict',
                plan.conflicts.isEmpty
                    ? 'الخطة لا تحوي أي تصحيح قابل للتطبيق'
                    : plan.conflicts.join(' | '));
          }
          if (plan.reclassify.length != 1) {
            throw const ApiError(409, 'correction_conflict',
                'الخطة الحالية ليست تصحيح إعادة تصنيف واحداً قابلاً للتطبيق');
          }
          final workflow =
              FinancialWorkflowService(db: services.db, now: services.clock);
          try {
            final outcome = await workflow.applyAuditCorrection(
              plan: plan,
              occurredAt: occurredAt,
            );
            final api = operationResult(outcome);
            await AuditLog(services.db, clock: services.clock).append(
              action: 'finance.audit-correction',
              outcome: 'success',
              actor: ctx.requireAuth.deviceId,
              resource: 'audit:$auditCorrectionId',
              detail: {
                'correctionId': auditCorrectionId,
                'operationId': outcome.opId,
                'charges': plan.addCharges.length,
                'reclassified': plan.reclassify.length,
              },
              requestId: ctx.requestId,
            );
            return api;
          } on ApiError {
            rethrow;
          } catch (error) {
            throw writeErrorToApi(error);
          }
        },
      ),
    ];
