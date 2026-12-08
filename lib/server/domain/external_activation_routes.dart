import '../../data/operations/external_activation_service.dart';
import '../../data/operations/financial_operation_service.dart';
import '../api_server.dart';
import '../permissions.dart';
import 'domain_support.dart';

/// CS4: مراجعة التفعيلات الخارجية القادمة من الشركة.
///
/// التأكيد debt/paid يمر بمسار التفعيل المالي نفسه (لا معادلة جديدة)،
/// وcompany_enabled يغلق التنبيه بلا أي أثر مالي.
List<ApiRoute> externalActivationRoutes(DomainServices services) {
  ExternalActivationService service() =>
      ExternalActivationService(db: services.db, now: services.clock);

  Map<String, Object?> json(Map<String, Object?> row) => {
        'id': row['id'],
        'portalSubscriptionId': row['portal_subscription_id'],
        'subscriberId': row['subscriber_id'],
        'oldExpires': row['old_expires'],
        'newExpires': row['new_expires'],
        'detectedAt': row['detected_at'],
        'status': row['status'],
        'amount': row['amount'],
        'opId': row['op_id'],
        'resolvedAt': row['resolved_at'],
        'note': row['note'],
        'revision': row['revision'],
      };

  Map<String, Object?> outcomeJson(
      ({OperationOutcome outcome, Map<String, Object?> row}) result) {
    if (result.outcome.state != OperationState.committed) {
      throw ApiError(409, 'operation_pending',
          'التفعيل لم يُعتمد بعد؛ لا يُعاد تلقائياً حتى يُحسم.');
    }
    return {
      'operationId': result.outcome.opId,
      'state': result.outcome.state.name,
      'activation': json(result.row),
    };
  }

  return [
    ApiRoute(
      method: 'GET',
      path: '/api/v1/finance/external-activations',
      permission: Permission.financeRead,
      handler: (ctx) async {
        final status = (ctx.query['status'] ?? '').trim();
        final limit = queryInt(ctx, 'limit', fallback: 100, min: 1, max: 500);
        final offset = queryInt(ctx, 'offset', fallback: 0, min: 0, max: 1 << 30);
        final page = await service().activations(
            status: status.isEmpty ? null : status, limit: limit, offset: offset);
        return ApiResult(200, {
          'items': [for (final row in page.items) json(row)],
          'total': page.total,
          'limit': limit,
          'offset': offset,
        });
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/finance/external-activations/detect',
      permission: Permission.financeWrite,
      idempotent: true,
      handler: (ctx) async {
        requireIdempotencyKey(ctx);
        try {
          final created = await service().detectFromPortal();
          return ApiResult(200, {
            'created': [for (final row in created) json(row)],
            'count': created.length,
          });
        } catch (error) {
          throw writeErrorToApi(error);
        }
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/finance/external-activations/:id/confirm',
      permission: Permission.financeWrite,
      idempotent: true,
      handler: (ctx) async {
        final id = (ctx.pathParams['id'] ?? '').trim();
        if (id.isEmpty) throw ApiError.badRequest('معرّف التفعيل مطلوب');
        final body = ctx.requireObjectBody();
        final decision = ExternalActivationDecision.tryParse(
            ctx.optionalString(body, 'decision'));
        if (decision == null) {
          throw ApiError.badRequest(
              'الحقل "decision" يجب أن يكون debt أو paid أو company_enabled');
        }
        final revision = body['expectedRevision'];
        if (revision is! int || revision < 0) {
          throw ApiError.badRequest(
              'الحقل "expectedRevision" مطلوب ويجب أن يكون رقماً غير سالب');
        }
        final opId = await ApiOperationId.derive(
            deviceId: ctx.requireAuth.deviceId,
            idempotencyKey: requireIdempotencyKey(ctx));
        try {
          final result = await service().confirm(
            id: id,
            opId: opId,
            decision: decision,
            expectedRevision: revision,
            amount: optionalAmount(body, 'amount') ?? 0,
            note: ctx.optionalString(body, 'note') ?? '',
          );
          return ApiResult(200, outcomeJson(result));
        } catch (error) {
          throw writeErrorToApi(error);
        }
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/finance/external-activations/:id/dismiss',
      permission: Permission.financeWrite,
      idempotent: true,
      handler: (ctx) async {
        final id = (ctx.pathParams['id'] ?? '').trim();
        if (id.isEmpty) throw ApiError.badRequest('معرّف التفعيل مطلوب');
        requireIdempotencyKey(ctx);
        final body = ctx.requireObjectBody();
        final revision = body['expectedRevision'];
        if (revision is! int || revision < 0) {
          throw ApiError.badRequest(
              'الحقل "expectedRevision" مطلوب ويجب أن يكون رقماً غير سالب');
        }
        try {
          final row = await service().dismiss(id,
              expectedRevision: revision,
              note: ctx.optionalString(body, 'note') ?? '');
          return ApiResult(200, json(row));
        } catch (error) {
          throw writeErrorToApi(error);
        }
      },
    ),
  ];
}
