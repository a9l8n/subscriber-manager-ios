/// نماذج عقد MILANO Connect Gateway (v1 مقترح — يُطابَق مع برنامج الويندوز قبل التفعيل).
/// كل التواريخ UTC ISO 8601 على السلك، وتُعرض بتوقيت بغداد في الواجهة.
enum MessageStatus {
  scheduled, queued, sending, sent, delivered, read, failed, cancelled, unknown;

  static MessageStatus parse(Object? v) => MessageStatus.values.firstWhere(
      (s) => s.name == '$v',
      orElse: () => MessageStatus.unknown);

  /// قابلة للإلغاء من التطبيق
  bool get cancellable => this == scheduled || this == queued;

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

  const GatewayStatus({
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
    return GatewayStatus(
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
  final DateTime scheduledAt, expiresAt, factsAsOf;

  const OutgoingMessage({
    required this.idempotencyKey,
    required this.subscriberId,
    required this.phone,
    required this.text,
    required this.eventType,
    required this.scheduledAt,
    required this.expiresAt,
    required this.factsAsOf,
  });

  Map<String, dynamic> toJson() => {
        'idempotencyKey': idempotencyKey,
        'subscriberId': subscriberId,
        'phone': phone,
        'text': text,
        'eventType': eventType,
        'scheduledAt': scheduledAt.toUtc().toIso8601String(),
        'expiresAt': expiresAt.toUtc().toIso8601String(),
        'factsAsOf': factsAsOf.toUtc().toIso8601String(),
      };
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
  final String? errorCode, errorMessage;

  const GatewayMessage({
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
