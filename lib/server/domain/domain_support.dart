import 'package:sqflite/sqflite.dart';

import '../../data/models/ledger_rows.dart';
import '../../data/operations/financial_operation_service.dart';
import '../../data/write/write_errors.dart';
import '../api_server.dart';
import '../api_tokens.dart';
import '../clock.dart';
import '../wa_dispatcher.dart';
import '../wa_gateway.dart';

/// الخدمات المشتركة لمسارات النطاق (CS2): نفس اتصال القاعدة والساعة التي
/// يستخدمها السيرفر، بلا اتصال ثانٍ ولا قاعدة موازية.
class DomainServices {
  const DomainServices({
    required this.db,
    required this.clock,
    this.gateway,
    this.dispatcher,
    this.primary = true,
  });

  final Database db;
  final Clock clock;

  /// بوابة الواتساب عند تهيئتها في بيئة التشغيل؛ غيابها يعني رفض الإرسال.
  final WaGateway? gateway;

  /// خدمة الجدولة الخلفية عند تشغيلها في نفس العملية.
  final WaDispatcher? dispatcher;

  /// هل هذه الحاسبة السيرفر الرئيسي؟ الاحتياطي لا يرسل واتساب.
  final bool primary;
}

/// عدد صحيح من الاستعلام مع حدين: القيمة غير الرقمية خطأ 400، والحدود تقصّ.
int queryInt(
  ApiRequestContext ctx,
  String key, {
  required int fallback,
  required int min,
  required int max,
}) {
  final raw = (ctx.query[key] ?? '').trim();
  if (raw.isEmpty) return fallback;
  final value = int.tryParse(raw);
  if (value == null) {
    throw ApiError.badRequest('القيمة "$key" يجب أن تكون رقماً صحيحاً');
  }
  return value.clamp(min, max);
}

double _amount(Object? value, String key) {
  final amount = value is num ? value.toDouble() : double.tryParse('$value');
  if (amount == null || !amount.isFinite) {
    throw ApiError.badRequest('الحقل "$key" يجب أن يكون رقماً');
  }
  return amount;
}

/// مبلغ مطلوب موجب (أو غير سالب عند [allowZero]).
double requireAmount(Map<String, Object?> body, String key,
    {bool allowZero = false}) {
  final amount = _amount(body[key], key);
  if (amount < 0 || (!allowZero && amount == 0)) {
    throw ApiError.badRequest(allowZero
        ? 'الحقل "$key" لا يقبل قيمة سالبة'
        : 'الحقل "$key" يجب أن يكون أكبر من صفر');
  }
  return amount;
}

double? optionalAmount(Map<String, Object?> body, String key) {
  final value = body[key];
  if (value == null || '$value'.trim().isEmpty) return null;
  final amount = _amount(value, key);
  if (amount < 0) throw ApiError.badRequest('الحقل "$key" لا يقبل قيمة سالبة');
  return amount;
}

DateTime? optionalDate(Map<String, Object?> body, String key) {
  final raw = (body[key] ?? '').toString().trim();
  if (raw.isEmpty) return null;
  final parsed = DateTime.tryParse(raw);
  if (parsed == null)
    throw ApiError.badRequest('الحقل "$key" ليس تاريخاً صالحاً');
  return parsed;
}

/// قيمة منطقية مطلوبة صراحةً: الغياب ليس false ضمنياً في عمليات مالية.
bool requireBool(Map<String, Object?> body, String key) {
  final value = body[key];
  if (value is! bool) {
    throw ApiError.badRequest('الحقل "$key" مطلوب ويجب أن يكون true أو false');
  }
  return value;
}

/// حركة سجل للعرض: القيمة غير الرقمية تبقى كما خزّنها SQLite ولا تصبح صفراً.
Map<String, Object?> ledgerEntryJson(LedgerEntryRow row) => {
      'rowUid': row.rowUid,
      'id': row.id,
      'opId': row.opId,
      'kind': row.kind,
      'type': row.rawType,
      'amount': row.amountOrNull,
      if (row.amountOrNull == null) 'storedAmount': row.amountRaw,
      'occurredAt': row.occurredAtUtc ?? row.occurredAtRaw,
      'subscriberId': row.subscriberId,
      'portalSubscriptionId': row.portalSubscriptionId,
      'source': row.source,
      'description': row.description,
      'fundingAccount': row.fundingAccount,
      'archiveCycleId': row.archiveCycleId,
      'priorDebtPayment':
          row.priorDebtPayment == null ? null : row.priorDebtPayment != 0,
      'rebateMonth': row.rebateMonth,
      'category': row.category,
      'removed': row.removed,
    };

/// مفتاح التكرار الإلزامي لمسار معلَّم idempotent (طبقة الـAPI تتحقق منه أيضاً).
String requireIdempotencyKey(ApiRequestContext ctx) {
  final key = (ctx.header('idempotency-key') ?? '').trim();
  if (key.isEmpty) {
    throw ApiError.badRequest('ترويسة Idempotency-Key مطلوبة لهذه العملية');
  }
  return key;
}

/// معرّف العملية المالية الدائم للطلبات الآتية من الـAPI.
///
/// مشتق حتمياً من (الجهاز، مفتاح التكرار) ببادئة العمليات الجديدة `op1_`،
/// فلا يستطيع العميل حقن معرّف تاريخي، ونفس الطلب يعطي نفس المعرّف حتى لو
/// فُقد صف التكرار المؤقت.
abstract final class ApiOperationId {
  static Future<String> derive({
    required String deviceId,
    required String idempotencyKey,
  }) async {
    final digest = await ApiTokens.hash(
        'milano-api-operation\n$deviceId\n$idempotencyKey');
    return 'op1_api_${digest.substring(0, 32)}';
  }
}

/// يحوّل أخطاء الكتابة المعروفة إلى أخطاء API واضحة، ويترك غيرها للخادم
/// (500 برسالة عامة بلا تفاصيل داخلية).
ApiError writeErrorToApi(Object error) {
  if (error is ArgumentError) {
    final name = error.name;
    return ApiError.badRequest(
        name == null ? 'قيمة غير صالحة في الطلب' : 'قيمة غير صالحة: $name');
  }
  if (error is StaleBalanceException) {
    return ApiError(409, 'stale_balance',
        'تغيّر رصيد المشترك منذ القراءة. أعد القراءة ثم حاول مجدداً.');
  }
  if (error is AmbiguousSubscriberException) {
    return ApiError(409, 'ambiguous_subscriber',
        'هوية المشترك تطابق أكثر من عميل محلي؛ راجع البيانات قبل المحاولة.');
  }
  if (error is HistoricalOperationConflict) {
    return ApiError(
        409, 'operation_conflict', 'معرّف العملية يتعارض مع سجل تاريخي محفوظ.');
  }
  if (error is SemanticDuplicateException) {
    return ApiError(409, 'semantic_duplicate',
        'العملية التجارية مسجلة مسبقاً بمعرّف عملية آخر.');
  }
  if (error is OperationPayloadConflict) {
    return ApiError(
        409, 'operation_conflict', 'نفس معرّف العملية مستخدم ببيانات مختلفة.');
  }
  if (error is StaleAllocationSnapshotException) {
    return ApiError(409, 'stale_snapshot',
        'تغيّرت القاعدة المالية منذ بناء اللقطة؛ أعد المحاولة.');
  }
  if (error is StaleWriteException) {
    return ApiError(409, 'stale_write',
        'تغيّر الصف منذ قراءته. أعد القراءة ثم حاول مجدداً.');
  }
  if (error is StateError) {
    // رسائل StateError في الكتابة المالية عربية من قواعد النظام نفسه.
    final reason = error.message.toString().trim();
    return ApiError(409, 'operation_rejected',
        reason.isEmpty ? 'تعذّر تنفيذ العملية على الحالة الحالية للبيانات.' : reason);
  }
  throw error;
}

/// نتيجة عملية مالية موحّدة للـAPI: النجاح معرّف ومنتيجة، والباقي أخطاء صريحة.
ApiResult operationResult(OperationOutcome outcome) {
  switch (outcome.state) {
    case OperationState.committed:
      return ApiResult(200, {
        'operationId': outcome.opId,
        'state': 'committed',
        'result': outcome.result,
      });
    case OperationState.needsReview:
      throw const ApiError(409, 'needs_review',
          'العملية تحتاج مراجعة يدوية ولم تُعتمد تلقائياً.');
    case OperationState.pending:
      throw const ApiError(409, 'operation_pending',
          'العملية قيد التنفيذ؛ لا تُعاد تلقائياً حتى تُحسم.');
    case OperationState.failed:
      throw const ApiError(
          422, 'operation_failed', 'لم تُنفَّذ العملية المالية.');
  }
}
