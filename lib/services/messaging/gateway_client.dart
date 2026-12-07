import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;

import 'package:http/http.dart' as http;

import 'gateway_models.dart';

/// مصدر بيانات الربط (العنوان + المفتاح). التطبيق يحفظ المفتاح في Secure Storage؛
/// الاختبارات تمرّر نسخة بالذاكرة.
abstract class GatewayCredentials {
  Future<Uri?> baseUrl();
  Future<String?> token();

  /// عناوين نفس السيرفر بترتيب الأفضلية (محلي ثم Tailscale، أو آخر ناجح أولاً).
  Future<List<Uri>> candidates();

  /// يُستدعى بعد نجاح طلب عبر هذا العنوان لحفظه كآخر مسار ناجح.
  void markGood(Uri base);
}

class MemoryCredentials implements GatewayCredentials {
  Uri? url;
  String? key;
  MemoryCredentials([this.url, this.key]);
  @override
  Future<Uri?> baseUrl() async => url;
  @override
  Future<String?> token() async => key;
  @override
  Future<List<Uri>> candidates() async => url == null ? const [] : [url!];
  @override
  void markGood(Uri base) {}
}

/// تنظيف المدخلات الملصوقة: مسافات وأسطر ومحارف اتجاه/عرض صفري مخفية وأرقام عربية/فارسية.
/// لا يغيّر أي محرف مرئي آخر، ولا يخفف أي فحص أمني.
class GatewayInput {
  static final RegExp _invisible = RegExp(
      r'[\s\u00A0\u00AD\u061C\u180E\u200B-\u200F\u202A-\u202E\u2060-\u2069\uFEFF]');

  static String _digits(String v) {
    final b = StringBuffer();
    for (final c in v.runes) {
      if (c >= 0x0660 && c <= 0x0669) {
        b.writeCharCode(c - 0x0660 + 0x30);
      } else if (c >= 0x06F0 && c <= 0x06F9) {
        b.writeCharCode(c - 0x06F0 + 0x30);
      } else {
        b.writeCharCode(c);
      }
    }
    return b.toString();
  }

  static String token(String raw) {
    var t = raw.trim();
    t = t.replaceFirst(RegExp(r'^bearer\s+', caseSensitive: false), '');
    t = t.replaceAll(_invisible, '');
    t = t.replaceAll(RegExp('^[\'"“”‘’`]+|[\'"“”‘’`]+\$'), '');
    return _digits(t);
  }

  static String url(String raw) {
    var u = _digits(raw.replaceAll(_invisible, ''));
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }
}

/// رابط الربط الآمن (محتوى QR أو رابط ملصوق): milano://pair?u=<عنوان>&a=<عنوان ثانٍ>&k=<مفتاح>&exp=<unix>
/// رمز مؤقت: يُرفض بعد انتهاء exp. لا يُسجَّل ولا يُحفظ إلا بعد نجاح اختبار الاتصال.
class PairingLink {
  final String url, altUrl, key;
  const PairingLink(this.url, this.altUrl, this.key);

  static PairingLink? parse(String raw, {DateTime? now}) {
    final t = raw.replaceAll(RegExp(r'[\s\u200B-\u200F\u202A-\u202E\uFEFF]'), '');
    final u = Uri.tryParse(t);
    if (u == null || u.scheme != 'milano' || u.host != 'pair') return null;
    final q = u.queryParameters;
    final exp = int.tryParse(q['exp'] ?? '');
    final at = (now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000;
    if (exp == null || exp < at) return null; // منتهي أو بلا صلاحية
    final url = GatewayInput.url(q['u'] ?? '');
    final key = GatewayInput.token(q['k'] ?? '');
    if (url.isEmpty || key.isEmpty) return null;
    final main = Uri.tryParse(url);
    if (main == null || !GatewayClient.isAllowedUrl(main)) return null;
    final alt = GatewayInput.url(q['a'] ?? '');
    final altUri = alt.isEmpty ? null : Uri.tryParse(alt);
    if (alt.isNotEmpty && (altUri == null || !GatewayClient.isAllowedUrl(altUri))) return null;
    return PairingLink(url, alt, key);
  }
}

/// عميل REST مستقل لـ MILANO Connect Gateway.
/// - لا يعيد أي طلب تلقائياً؛ إعادة وضع نفس الرسالة آمنة لأن السيرفر يمنع التكرار بـ idempotencyKey.
/// - بعد انقطاع متكرر يتوقف عن الطلبات مؤقتاً (قاطع دائرة) حتى لا يستنزف البطارية.
/// - لا يسجّل المفتاح ولا نص الرسالة بأي سجل.
class GatewayClient {
  final GatewayCredentials creds;
  final http.Client _http;
  final Duration timeout;
  final DateTime Function() _now;

  static final _rng = Random();
  int _failures = 0;
  DateTime? _openUntil;

  GatewayClient(this.creds,
      {http.Client? client,
      this.timeout = const Duration(seconds: 8),
      DateTime Function()? now})
      : _http = client ?? http.Client(),
        _now = now ?? DateTime.now;

  /// متى يُسمح بالمحاولة التالية بعد انقطاع (null = مسموح الآن).
  DateTime? get backoffUntil => _openUntil;

  /// HTTPS دائماً، و http فقط لعناوين الشبكة المحلية الخاصة (كما يسمح iOS).
  static bool isAllowedUrl(Uri u) {
    if (u.scheme == 'https') return u.host.isNotEmpty;
    if (u.scheme != 'http') return false;
    final h = u.host;
    if (h == 'localhost' || h.endsWith('.local')) return true;
    final ip = InternetAddress.tryParse(h);
    if (ip == null || ip.type != InternetAddressType.IPv4) return false;
    final b = ip.rawAddress;
    return b[0] == 10 ||
        b[0] == 127 ||
        (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
        (b[0] == 192 && b[1] == 168);
  }

  Future<Map<String, dynamic>> _send(String method, String path,
      {Map<String, String>? query, Object? body}) async {
    final bases = await creds.candidates();
    final rawToken = await creds.token();
    final token = rawToken == null ? null : GatewayInput.token(rawToken);
    if (bases.isEmpty || token == null || token.isEmpty) {
      throw const GatewayNotConfigured();
    }
    for (final b in bases) {
      if (!isAllowedUrl(b)) {
        throw const GatewayInsecureUrl(
            'استعمل HTTPS (مثلاً عبر Tailscale) أو عنوان شبكة محلية');
      }
    }
    final open = _openUntil;
    if (open != null && _now().isBefore(open)) {
      throw const GatewayOffline('السيرفر منقطع؛ ننتظر قبل المحاولة');
    }
    http.Response? res;
    GatewayOffline? lastFail;
    Uri? used;
    for (final base in bases) {
      final basePath = base.path.endsWith('/')
          ? base.path.substring(0, base.path.length - 1)
          : base.path;
      final uri = base.replace(
          path: '$basePath$path',
          queryParameters: (query?.isEmpty ?? true) ? null : query);
      final req = http.Request(method, uri)
        ..headers['Authorization'] = 'Bearer $token'
        ..headers['Accept'] = 'application/json';
      if (body != null) {
        req.headers['Content-Type'] = 'application/json; charset=utf-8';
        req.body = jsonEncode(body);
      }
      // الانتقال لمسار آخر فقط إن لم يتأسس الاتصال أصلاً (آمن)، أو لطلب قراءة.
      // المهلة بعد الإرسال لا تُعاد على مسار ثانٍ للكتابة: السيرفر قد يكون استلم.
      var connectLevel = false;
      try {
        res = await http.Response.fromStream(await _http.send(req).timeout(timeout))
            .timeout(timeout);
        used = base;
        break;
      } on TimeoutException {
        lastFail = const GatewayOffline('ما رد السيرفر خلال المهلة');
        if (method != 'GET') break;
      } on SocketException {
        connectLevel = true;
        lastFail = const GatewayOffline('ما نكدر نوصل للسيرفر');
      } on HandshakeException {
        // شهادة غير موثوقة/اسم لا يطابق: لا نخفف التحقق، ولا نعتبره خطأ مفتاح.
        connectLevel = true;
        lastFail = const GatewayOffline(
            'تعذّر التحقق من شهادة HTTPS للسيرفر. تأكد من العنوان وTailscale');
      } on http.ClientException {
        lastFail = const GatewayOffline('انقطع الاتصال بالسيرفر');
        if (method != 'GET') break;
      } on FormatException {
        throw const GatewayAuthFailed();
      }
      if (!connectLevel && method != 'GET') break;
    }
    if (res == null) {
      _tripped();
      throw lastFail ?? const GatewayOffline('ما نكدر نوصل للسيرفر');
    }
    if (used != null) creds.markGood(used);
    _failures = 0;
    _openUntil = null;
    Map<String, dynamic> data = const {};
    if (res.body.isNotEmpty) {
      try {
        final d = jsonDecode(utf8.decode(res.bodyBytes));
        if (d is Map) data = Map<String, dynamic>.from(d);
      } catch (_) {
        if (res.statusCode < 300) throw const GatewayServerError('رد غير مفهوم من السيرفر');
      }
    }
    final err = data['error'] is Map
        ? Map<String, dynamic>.from(data['error'] as Map)
        : const <String, dynamic>{};
    final msg = '${err['message'] ?? ''}';
    switch (res.statusCode) {
      case >= 200 && < 300:
        return data;
      case 401 || 403:
        throw const GatewayAuthFailed();
      case 409:
        throw GatewayConflict(msg);
      case 422 || 400:
        throw GatewayInvalid(msg);
      case 423:
        throw const GatewayPaused();
      case 503:
        throw const GatewayWaUnavailable();
      default:
        throw GatewayServerError('خطأ من السيرفر (${res.statusCode})');
    }
  }

  void _tripped() {
    _failures++;
    final secs = [5, 15, 30, 60, 120, 300][(_failures - 1).clamp(0, 5)];
    // Jitter ±20% حتى لا تتزامن المحاولات.
    final jitter = 0.8 + _rng.nextDouble() * 0.4;
    _openUntil = _now().add(Duration(milliseconds: (secs * 1000 * jitter).round()));
  }

  Future<GatewayStatus> status() async =>
      GatewayStatus.fromJson(await _send('GET', '/api/v1/status'));

  Future<List<EnqueueOutcome>> enqueue(List<OutgoingMessage> messages) async {
    if (messages.isEmpty) return const [];
    if (messages.length > 200) {
      throw const GatewayInvalid('أكثر من 200 رسالة بالدفعة');
    }
    for (final m in messages) {
      final v = m.violation;
      if (v != null) throw GatewayInvalid('${m.idempotencyKey}: $v');
    }
    final keys = messages.map((m) => m.idempotencyKey).toSet();
    if (keys.length != messages.length) {
      throw const GatewayInvalid('مفتاح منع تكرار مكرر داخل نفس الدفعة');
    }
    final j = await _send('POST', '/api/v1/messages',
        body: {'messages': [for (final m in messages) m.toJson()]});
    final items = j['results'] is List ? j['results'] as List : const [];
    return [
      for (final it in items.whereType<Map>())
        EnqueueOutcome(
          '${it['idempotencyKey'] ?? ''}',
          it['id']?.toString(),
          '${it['result']}' == 'duplicate' ? EnqueueResult.duplicate : EnqueueResult.created,
          MessageStatus.parse(it['status']),
        )
    ];
  }

  Future<MessagePage> messages(
      {String? since,
      MessageStatus? status,
      String? subscriberId,
      String? eventType,
      int limit = 100}) async {
    final j = await _send('GET', '/api/v1/messages', query: {
      if (since != null) 'since': since,
      if (status != null) 'status': status.name,
      if (subscriberId != null) 'subscriberId': subscriberId,
      if (eventType != null) 'eventType': eventType,
      'limit': '${limit.clamp(1, 200)}',
    });
    final items = j['items'] is List ? j['items'] as List : const [];
    return MessagePage([
      for (final it in items.whereType<Map>())
        GatewayMessage.fromJson(Map<String, dynamic>.from(it))
    ], j['nextCursor']?.toString());
  }

  /// إعادة محاولة يدوية لرسالة ثبت فشلها (`failed` فقط) — تُستدعى فقط إذا السيرفر يعلن capability `retry`.
  Future<void> retry(String id) =>
      _send('POST', '/api/v1/messages/${Uri.encodeComponent(id)}/retry');

  /// «إعادة الربط»: يلغي مهلة قاطع الدائرة حتى تُجرَّب المحاولة التالية فوراً.
  void resetBackoff() {
    _failures = 0;
    _openUntil = null;
  }

  Future<void> cancel(String id) =>
      _send('POST', '/api/v1/messages/${Uri.encodeComponent(id)}/cancel');

  /// إلغاء الرسائل المعلّقة لمشترك (أساسي بالعقد، يُستدعى بعد كل تسديد/تجديد).
  /// [requestId] ثابت لنفس العملية، فإعادة الطلب من الـ Outbox لا تُنفَّذ مرتين.
  Future<int> cancelFor({
    required String requestId,
    required String subscriberId,
    required List<String> eventTypes,
    required String reason,
    String? sourceOpId,
  }) async {
    final j = await _send('POST', '/api/v1/messages/cancel-by', body: {
      'requestId': requestId,
      'subscriberId': subscriberId,
      'eventTypes': eventTypes,
      'reason': reason,
      if (sourceOpId != null) 'sourceOpId': sourceOpId,
    });
    return (j['cancelled'] as num?)?.toInt() ?? 0;
  }

  /// مزامنة تفاضلية للمشتركين: فقط ما تغيّر، برقم مراجعة لكل مشترك.
  Future<SyncResult> syncSubscribers(String batchId, List<SubscriberSnapshot> changes) =>
      syncSubscribersRaw(batchId, [for (final c in changes) c.toJson()]);

  Future<SyncResult> syncSubscribersRaw(
      String batchId, List<Map<String, dynamic>> changes) async {
    final j = await _send('POST', '/api/v1/sync/subscribers',
        body: {'batchId': batchId, 'changes': changes});
    return _syncResult(j, 'subscriberId');
  }

  /// القواعد أو القوالب كمجموعة كاملة بإصدار؛ 409 إذا تغيّرت على السيرفر عن [baseVersion].
  Future<int> putDocument(String kind, int baseVersion, List<Map<String, dynamic>> items) async {
    final j = await _send('PUT', '/api/v1/sync/$kind',
        body: {'baseVersion': baseVersion, 'items': items});
    return (j['version'] as num?)?.toInt() ?? baseVersion + 1;
  }

  SyncResult _syncResult(Map<String, dynamic> j, String idKey) {
    List list(Object? v) => v is List ? v : const [];
    return SyncResult(
      [for (final a in list(j['accepted']).whereType<Map>()) '${a[idKey]}'],
      [
        for (final c in list(j['conflicts']).whereType<Map>())
          SyncConflict('${c[idKey]}', (c['serverRevision'] as num?)?.toInt() ?? 0,
              '${c['reason'] ?? ''}', DateTime.tryParse('${c['serverSourceUpdatedAt']}')?.toUtc())
      ],
      j['watermark']?.toString(),
    );
  }

  Future<void> pause(String reason) =>
      _send('POST', '/api/v1/control/pause', body: {'reason': reason});

  Future<void> resume() => _send('POST', '/api/v1/control/resume');
}
