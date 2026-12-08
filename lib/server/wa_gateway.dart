import '../services/messaging/gateway_client.dart';
import '../services/messaging/gateway_models.dart';

/// إعداد ربط السيرفر المركزي ببوابة MILANO Connect.
///
/// العنوان والمفتاح من بيئة التشغيل فقط، ولا يُسجَّل أي منهما. لا يوجد
/// تجاوز للتحقق: `GatewayClient.isAllowedUrl` يرفض ما ليس HTTPS أو شبكة
/// محلية خاصة، و`GatewayClient` نفسه لا يخفف التحقق عند فشل الشهادة.
class WaGatewayConfig {
  const WaGatewayConfig({required this.baseUrl, required this.token});

  final Uri baseUrl;
  final String token;

  static WaGatewayConfig? fromEnvironment(Map<String, String> environment) {
    final rawUrl = (environment['MILANO_GATEWAY_URL'] ?? '').trim();
    final rawToken = (environment['MILANO_GATEWAY_TOKEN'] ?? '').trim();
    if (rawUrl.isEmpty || rawToken.isEmpty) return null;
    final url = Uri.tryParse(rawUrl);
    if (url == null || !GatewayClient.isAllowedUrl(url)) {
      throw const FormatException(
          'MILANO_GATEWAY_URL يجب أن يكون HTTPS أو عنوان شبكة محلية خاصة');
    }
    return WaGatewayConfig(baseUrl: url, token: rawToken);
  }
}

/// نتيجة استلام البوابة: الاستلام ليس دليل إرسال.
class WaGatewayAck {
  const WaGatewayAck({
    required this.idempotencyKey,
    required this.duplicate,
    required this.status,
    this.gatewayId,
  });

  final String idempotencyKey;
  final bool duplicate;
  final String status;
  final String? gatewayId;
}

/// حالة رسالة كما تعرضها قائمة البوابة: بلا نص الرسالة وبلا رقم الهاتف.
class WaGatewayMessage {
  const WaGatewayMessage({
    required this.idempotencyKey,
    required this.status,
    this.gatewayId,
    this.holdReason,
    this.errorCode,
  });

  final String idempotencyKey;

  /// حالة العقد: queued/scheduled/held/sending/sent/delivered/read/failed/
  /// cancelled/simulated/unknown.
  final String status;
  final String? gatewayId;
  final String? holdReason;
  final String? errorCode;
}

class WaGatewayPage {
  const WaGatewayPage(this.items, this.nextCursor);

  final List<WaGatewayMessage> items;
  final String? nextCursor;
}

/// واجهة ضيقة فوق عقد البوابة الموثق، ليمكن اختبار السيرفر ببوابة وهمية.
///
/// [queryMessages] قراءة فقط لتسوية حالات الطابور مع البوابة؛ لا تحمل نصاً
/// ولا هاتفاً، ولا تغيّر أي شيء لدى البوابة.
abstract interface class WaGateway {
  Future<WaGatewayAck> enqueue(OutgoingMessage message);
  Future<WaGatewayPage> queryMessages({String? since, int limit = 200});
}

/// مزامنة بيانات المشتركين للبوابة (`/api/v1/sync/subscribers`)، منفصلة عن
/// [WaGateway] لأن الإرسال لا يحتاجها.
abstract interface class WaSubscriberSync {
  Future<SyncResult> syncSubscribers(
      String batchId, List<SubscriberSnapshot> changes);
}

/// التنفيذ الحقيقي عبر `GatewayClient` المستخدم نفسه في التطبيق.
class ConnectWaGateway implements WaGateway, WaSubscriberSync {
  ConnectWaGateway(this.config, {GatewayClient? client})
      : _client = client ??
            GatewayClient(MemoryCredentials(config.baseUrl, config.token));

  final WaGatewayConfig config;
  final GatewayClient _client;

  @override
  Future<WaGatewayAck> enqueue(OutgoingMessage message) async {
    final outcomes = await _client.enqueue([message]);
    if (outcomes.isEmpty) {
      throw const GatewayServerError('البوابة لم ترد بنتيجة للرسالة');
    }
    final outcome = outcomes.first;
    if (outcome.idempotencyKey != message.idempotencyKey) {
      throw const GatewayServerError('رد البوابة لا يطابق مفتاح الرسالة');
    }
    return WaGatewayAck(
      idempotencyKey: outcome.idempotencyKey,
      duplicate: outcome.result == EnqueueResult.duplicate,
      status: outcome.status.name,
      gatewayId: outcome.id,
    );
  }

  @override
  Future<SyncResult> syncSubscribers(
          String batchId, List<SubscriberSnapshot> changes) =>
      _client.syncSubscribers(batchId, changes);

  @override
  Future<WaGatewayPage> queryMessages({String? since, int limit = 200}) async {
    final page = await _client.messages(since: since, limit: limit);
    return WaGatewayPage(
      [
        for (final message in page.items)
          WaGatewayMessage(
            idempotencyKey: message.idempotencyKey,
            status: message.status.name,
            gatewayId: message.id,
            holdReason: message.holdReason,
            errorCode: message.errorCode,
          ),
      ],
      page.nextCursor,
    );
  }
}
