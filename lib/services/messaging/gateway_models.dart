/// نماذج عقد MILANO Connect Gateway (v1 مقترح — يُطابَق مع برنامج الويندوز قبل التفعيل).
/// المرحلة الأولى: التطبيق يحسب القواعد ويزامن الرسائل والبيانات؛ السيرفر يدير الطابور والإرسال.
/// هذه ليست تشغيلاً مستقلاً كاملاً.
/// كل التواريخ UTC ISO 8601 على السلك، وتُعرض بتوقيت بغداد في الواجهة.
enum MessageStatus {
  scheduled, queued, held, sending, sent, delivered, read, failed, cancelled,
  simulated, unknown;

  static MessageStatus parse(Object? v) => MessageStatus.values.firstWhere(
      (s) => s.name == '$v',
      orElse: () => MessageStatus.unknown);

  /// قابلة للإلغاء من التطبيق
  /// held = موقوفة لأن بيانات المشترك قديمة أو تغيّرت (لا تُرسل حتى تُحدَّث أو تُلغى).
  bool get cancellable => this == scheduled || this == queued || this == held;

  /// إعادة المحاولة اليدوية مسموحة فقط لما ثبت فشله؛ unknown لا يُعاد أبداً تلقائياً.
  bool get retryable => this == failed;

  bool get done => this == sent || this == delivered || this == read;
}

enum WaSessionState {
  connected, qrRequired, disconnected, restricted, unknown;

  static WaSessionState parse(Object? v) => switch ('$v') {
        'connected' => connected,
        'qr_required' => qrRequired,
        'disconnected' => disconnected,
        'restricted' => restricted,
        _ => unknown,
      };
}

/// أنواع الأحداث المالية/المرتبطة بالاشتراك: التحقق من الحداثة والموافقة إلزامي ولا يُتجاوز.
const financialEventTypes = <String>{
  'expiry3d', 'expiry1d', 'expiryDay', 'afterExpiry', 'debtReminder', 'debtAdded',
  'debtPartial', 'debtPaid', 'archivedDebtPaid', 'renewal', 'extension', 'activation',
  'promiseDue', 'serviceSuspended', 'serviceResumed',
};

/// رسائل عامة: تحتاج موافقة صريحة (granted) تشمل هذا النوع.
const broadcastEventTypes = <String>{'broadcast'};

/// كل الأنواع التي يمكن أن يوافق عليها المشترك.
const consentableEventTypes = <String>{
  ...financialEventTypes, 'outage', 'restored', 'broadcast', 'notice',
};

/// موافقة المشترك على المراسلات: الحالة، الأنواع، التاريخ، المصدر.
/// - granted: إرسال تلقائي مسموح فقط للأنواع المذكورة في [types].
/// - unknown: تجهيز للمراجعة والإرسال اليدوي فقط (لا يمر عبر السيرفر).
/// - denied: ممنوع الإرسال من النظام (ومنه إلغاء الموافقة في أي وقت).
class Consent {
  final String status; // granted | denied | unknown
  final Set<String> types;
  final DateTime? at;
  final String source;

  const Consent({this.status = 'unknown', this.types = const {}, this.at, this.source = ''});

  static const unknown = Consent();

  bool allowsAuto(String eventType) => status == 'granted' && types.contains(eventType);

  Map<String, dynamic> toJson() => {
        'status': status,
        'types': types.toList()..sort(),
        'at': at?.toUtc().toIso8601String(),
        'source': source,
      };

  factory Consent.fromJson(Object? v) {
    if (v is String) return Consent(status: v);
    if (v is! Map) return unknown;
    return Consent(
      status: '${v['status'] ?? 'unknown'}',
      types: {for (final t in (v['types'] is List ? v['types'] as List : const [])) '$t'},
      at: DateTime.tryParse('${v['at']}')?.toUtc(),
      source: '${v['source'] ?? ''}',
    );
  }
}

/// أحداث تعتمد على بيانات البوابة (الانتهاء/الحالة) لا على السجل المحلي وحده.
const portalDependentEventTypes = <String>{
  'expiry3d', 'expiry1d', 'expiryDay', 'afterExpiry', 'renewal', 'extension',
  'activation', 'serviceSuspended', 'serviceResumed',
};

DateTime? _ts(Object? v) =>
    v == null ? null : DateTime.tryParse('$v')?.toUtc();
Map<String, dynamic> _m(Object? v) =>
    v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

class GatewayStatus {
  final String serverName, serverVersion;
  final DateTime? serverTime, lastActivityAt;
  final WaSessionState whatsapp;
  final bool paused;
  final String? pauseReason;
  final Map<MessageStatus, int> counts;
  final Set<String> capabilities;

  /// آخر مزامنة بيانات استلمها السيرفر، وأحدث وقت تحديث لبيانات المشتركين لديه.
  final DateTime? lastSyncAt, dataSourceUpdatedAt;

  /// بعد هذه المدة يعتبر السيرفر بيانات المشترك قديمة ويوقف الرسائل المتأثرة.
  final int maxStalenessMinutes;

  const GatewayStatus({
    this.lastSyncAt,
    this.dataSourceUpdatedAt,
    this.maxStalenessMinutes = 0,
    required this.serverName,
    required this.serverVersion,
    required this.whatsapp,
    required this.paused,
    required this.counts,
    required this.capabilities,
    this.pauseReason,
    this.serverTime,
    this.lastActivityAt,
  });

  factory GatewayStatus.fromJson(Map<String, dynamic> j) {
    final server = _m(j['server']);
    final sending = _m(j['sending']);
    final queue = _m(j['queue']);
    final sync = _m(j['sync']);
    return GatewayStatus(
      lastSyncAt: _ts(sync['lastSyncAt']),
      dataSourceUpdatedAt: _ts(sync['sourceUpdatedAt']),
      maxStalenessMinutes: (sync['maxStalenessMinutes'] as num?)?.toInt() ?? 0,
      serverName: '${server['name'] ?? ''}',
      serverVersion: '${server['version'] ?? ''}',
      serverTime: _ts(server['time']),
      whatsapp: WaSessionState.parse(_m(j['whatsapp'])['state']),
      paused: sending['paused'] == true,
      pauseReason: sending['reason']?.toString(),
      counts: {
        for (final s in MessageStatus.values)
          if (queue[s.name] is num) s: (queue[s.name] as num).toInt()
      },
      capabilities: {
        for (final c in (j['capabilities'] is List ? j['capabilities'] as List : const []))
          '$c'
      },
      lastActivityAt: _ts(j['lastActivityAt']),
    );
  }

  bool supports(String capability) => capabilities.contains(capability);

  /// الإرسال الآلي ممكن فقط بجلسة متصلة وبدون إيقاف.
  bool get canSend => whatsapp == WaSessionState.connected && !paused;
}

/// رسالة يضعها التطبيق بالطابور.
class OutgoingMessage {
  final String idempotencyKey, subscriberId, phone, text, eventType;
  final String ruleId, eventId;
  final DateTime scheduledAt, expiresAt;

  /// وقت آخر تحديث لبيانات المشترك التي بُني عليها النص (ليس صلاحية الرسالة).
  final DateTime sourceUpdatedAt;

  /// رقم مراجعة بيانات المشترك وقت البناء؛ السيرفر يوقف الرسالة (held) إذا صار عنده رقم أحدث.
  final int subscriberRevision;

  /// يجب على السيرفر التحقق من حداثة بيانات المشترك قبل الإرسال، وإيقافها عند تعذر التحقق.
  final bool validationRequired;

  /// محاكاة: تمر بكل المراحل ولا تُرسل أبداً (الحالة simulated النهائية).
  /// مفتاحها يبدأ بـ `dry:` فلا يمكن أن تتحول لرسالة حقيقية بنفس المفتاح.
  final bool dryRun;

  /// أقصى عمر مسموح لبيانات المشترك عند الإرسال (حسب نوع القاعدة).
  final int maxDataAgeMinutes;

  /// يجب أن تكون بيانات البوابة نفسها (الانتهاء/الحالة) حديثة، لا مجرد المزامنة.
  final bool requiresPortalData;

  const OutgoingMessage({
    required this.idempotencyKey,
    required this.subscriberId,
    required this.phone,
    required this.text,
    required this.eventType,
    required this.ruleId,
    required this.eventId,
    required this.scheduledAt,
    required this.expiresAt,
    required this.sourceUpdatedAt,
    required this.subscriberRevision,
    this.validationRequired = true,
    this.dryRun = false,
    this.maxDataAgeMinutes = 720,
    this.requiresPortalData = false,
  });

  bool get isFinancial => financialEventTypes.contains(eventType);

  /// مخالفات تمنع وضع الرسالة بالطابور (تُفحص محلياً قبل أي طلب).
  String? get violation {
    if (isFinancial && !validationRequired) {
      return 'التحقق من الحداثة والموافقة إلزامي للرسائل المالية';
    }
    if (validationRequired && maxDataAgeMinutes <= 0) return 'حد عمر البيانات غير صالح';
    if (dryRun != idempotencyKey.startsWith('dry:')) {
      return 'مفتاح المحاكاة يجب أن يبدأ بـ dry: والحقيقي لا';
    }
    if (portalDependentEventTypes.contains(eventType) && !requiresPortalData) {
      return 'هذا النوع يعتمد على بيانات البوابة';
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
        'idempotencyKey': idempotencyKey,
        'subscriberId': subscriberId,
        'phone': phone,
        'text': text,
        'eventType': eventType,
        'ruleId': ruleId,
        'eventId': eventId,
        'scheduledAt': scheduledAt.toUtc().toIso8601String(),
        'expiresAt': expiresAt.toUtc().toIso8601String(),
        'sourceUpdatedAt': sourceUpdatedAt.toUtc().toIso8601String(),
        'subscriberRevision': subscriberRevision,
        'validationRequired': validationRequired,
        'dryRun': dryRun,
        'maxDataAgeMinutes': maxDataAgeMinutes,
        'requiresPortalData': requiresPortalData,
      };

  static OutgoingMessage fromJson(Map<String, dynamic> j) => OutgoingMessage(
        idempotencyKey: '${j['idempotencyKey']}',
        subscriberId: '${j['subscriberId']}',
        phone: '${j['phone']}',
        text: '${j['text']}',
        eventType: '${j['eventType']}',
        ruleId: '${j['ruleId']}',
        eventId: '${j['eventId']}',
        scheduledAt: DateTime.parse('${j['scheduledAt']}'),
        expiresAt: DateTime.parse('${j['expiresAt']}'),
        sourceUpdatedAt: DateTime.parse('${j['sourceUpdatedAt']}'),
        subscriberRevision: (j['subscriberRevision'] as num).toInt(),
        validationRequired: j['validationRequired'] != false,
        dryRun: j['dryRun'] == true,
        maxDataAgeMinutes: (j['maxDataAgeMinutes'] as num?)?.toInt() ?? 720,
        requiresPortalData: j['requiresPortalData'] == true,
      );
}

/// بيانات المشترك الدنيا للمزامنة التفاضلية (لا بيانات مالية غير ضرورية).
class SubscriberSnapshot {
  final String subscriberId, name, phone;
  final int revision;
  final DateTime sourceUpdatedAt;
  final DateTime? expiresAt;

  /// متى جُلبت بيانات هذا المشترك من البوابة فعلاً (قد تكون أقدم من المزامنة).
  final DateTime? portalDataAsOf;

  /// الدين الحالي فقط (لا الأرشيف ولا الحركات) — يُرسل عند الحاجة لقاعدة دين.
  final double? currentDebt;

  final Consent consent;
  final bool messagingStopped;
  final bool deleted;

  const SubscriberSnapshot({
    required this.subscriberId,
    required this.revision,
    required this.sourceUpdatedAt,
    this.name = '',
    this.phone = '',
    this.expiresAt,
    this.portalDataAsOf,
    this.currentDebt,
    this.consent = Consent.unknown,
    this.messagingStopped = false,
    this.deleted = false,
  });

  Map<String, dynamic> toJson() => deleted
      ? {'subscriberId': subscriberId, 'revision': revision, 'deleted': true,
          'sourceUpdatedAt': sourceUpdatedAt.toUtc().toIso8601String()}
      : {
          'subscriberId': subscriberId,
          'revision': revision,
          'sourceUpdatedAt': sourceUpdatedAt.toUtc().toIso8601String(),
          'data': {
            'name': name,
            'phone': phone,
            'expiresAt': expiresAt?.toUtc().toIso8601String(),
            'portalDataAsOf': portalDataAsOf?.toUtc().toIso8601String(),
            if (currentDebt != null) 'currentDebt': currentDebt,
            'consent': consent.toJson(),
            'messagingStopped': messagingStopped,
          },
        };
}

class SyncConflict {
  final String id, reason;
  final int serverRevision;
  final DateTime? serverSourceUpdatedAt;
  const SyncConflict(this.id, this.serverRevision, this.reason,
      [this.serverSourceUpdatedAt]);
}

enum ConflictAction { resendNewer, refreshFromSource }

/// حل تعارض المراجعة بلا رفع عشوائي للرقم: نقارن مصدر البيانات أولاً.
/// - بيانات التطبيق أحدث فعلاً من نسخة السيرفر → إعادة الإرسال بمراجعة أكبر من مراجعة السيرفر.
/// - غير ذلك (السيرفر مساوٍ أو أحدث أو وقته مجهول) → لا إرسال؛ يُحدَّث المشترك من مصدره (البوابة)
///   ثم تُبنى لقطة جديدة.
({ConflictAction action, int revision}) resolveConflict(
    SubscriberSnapshot local, SyncConflict c) {
  final server = c.serverSourceUpdatedAt;
  if (server != null && local.sourceUpdatedAt.isAfter(server)) {
    return (action: ConflictAction.resendNewer, revision: c.serverRevision + 1);
  }
  return (action: ConflictAction.refreshFromSource, revision: local.revision);
}

class SyncResult {
  final List<String> accepted;
  final List<SyncConflict> conflicts;
  final String? watermark;
  const SyncResult(this.accepted, this.conflicts, this.watermark);
}

enum EnqueueResult { created, duplicate }

class EnqueueOutcome {
  final String idempotencyKey;
  final String? id;
  final EnqueueResult result;
  final MessageStatus status;
  const EnqueueOutcome(this.idempotencyKey, this.id, this.result, this.status);
}

/// حالة رسالة كما يرجّعها السيرفر (بلا النص للخصوصية).
class GatewayMessage {
  final String id, idempotencyKey, subscriberId, eventType;
  final MessageStatus status;
  final DateTime? scheduledAt, expiresAt, createdAt, updatedAt, sentAt, deliveredAt, readAt;
  final String? errorCode, errorMessage, holdReason;
  final String ruleId, eventId;

  const GatewayMessage({
    this.ruleId = '',
    this.eventId = '',
    this.holdReason,
    required this.id,
    required this.idempotencyKey,
    required this.subscriberId,
    required this.eventType,
    required this.status,
    this.scheduledAt,
    this.expiresAt,
    this.createdAt,
    this.updatedAt,
    this.sentAt,
    this.deliveredAt,
    this.readAt,
    this.errorCode,
    this.errorMessage,
  });

  factory GatewayMessage.fromJson(Map<String, dynamic> j) {
    final err = _m(j['error']);
    return GatewayMessage(
      id: '${j['id'] ?? ''}',
      idempotencyKey: '${j['idempotencyKey'] ?? ''}',
      subscriberId: '${j['subscriberId'] ?? ''}',
      eventType: '${j['eventType'] ?? ''}',
      status: MessageStatus.parse(j['status']),
      scheduledAt: _ts(j['scheduledAt']),
      expiresAt: _ts(j['expiresAt']),
      createdAt: _ts(j['createdAt']),
      updatedAt: _ts(j['updatedAt']),
      sentAt: _ts(j['sentAt']),
      deliveredAt: _ts(j['deliveredAt']),
      readAt: _ts(j['readAt']),
      errorCode: err['code']?.toString(),
      errorMessage: err['message']?.toString(),
      ruleId: '${j['ruleId'] ?? ''}',
      eventId: '${j['eventId'] ?? ''}',
      holdReason: j['holdReason']?.toString(),
    );
  }
}

class MessagePage {
  final List<GatewayMessage> items;
  final String? nextCursor;
  const MessagePage(this.items, this.nextCursor);
}

/// أخطاء العميل — الواجهة تعرض كل نوع بوضوح، ولا تتحول تلقائياً للإرسال اليدوي.
sealed class GatewayError implements Exception {
  final String message;
  const GatewayError(this.message);
  @override
  String toString() => '$runtimeType: $message';
}

class GatewayNotConfigured extends GatewayError {
  const GatewayNotConfigured() : super('ما مضبوط عنوان أو مفتاح الربط');
}

class GatewayInsecureUrl extends GatewayError {
  const GatewayInsecureUrl(super.m);
}

class GatewayAuthFailed extends GatewayError {
  const GatewayAuthFailed() : super('مفتاح الربط مرفوض');
}

class GatewayOffline extends GatewayError {
  const GatewayOffline(super.m);
}

class GatewayPaused extends GatewayError {
  const GatewayPaused() : super('الإرسال موقوف بالسيرفر');
}

class GatewayWaUnavailable extends GatewayError {
  const GatewayWaUnavailable() : super('جلسة واتساب غير متصلة');
}

class GatewayConflict extends GatewayError {
  const GatewayConflict(super.m);
}

class GatewayInvalid extends GatewayError {
  const GatewayInvalid(super.m);
}

class GatewayUnsupported extends GatewayError {
  const GatewayUnsupported(String cap) : super('السيرفر ما يدعم: $cap');
}

class GatewayServerError extends GatewayError {
  const GatewayServerError(super.m);
}
