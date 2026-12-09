import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../core/trusted_clock.dart';

/// عنوان السيرفر المركزي غير آمن أو غير صالح.
class CentralApiConfigException implements Exception {
  const CentralApiConfigException(this.message);

  final String message;

  @override
  String toString() => 'CentralApiConfigException($message)';
}

/// رمز/مصدر الرمز: الواجهة تخزنه في Secure Storage، والاختبارات بالذاكرة.
abstract interface class CentralTokenStore {
  Future<String?> read();
}

class MemoryTokenStore implements CentralTokenStore {
  MemoryTokenStore([this.token]);

  String? token;

  @override
  Future<String?> read() async => token;
}

/// خطأ API من السيرفر المركزي بشكل موحّد.
class CentralApiException implements Exception {
  const CentralApiException(this.status, this.code, this.message,
      {this.requestId});

  final int status;
  final String code;
  final String message;
  final String? requestId;

  bool get isUnauthorized => status == 401;

  @override
  String toString() => 'CentralApiException($status $code)';
}

/// تعذّر الوصول إلى أي من عناوين السيرفر (لا رد).
class CentralApiUnreachable implements Exception {
  const CentralApiUnreachable(this.message);

  final String message;

  @override
  String toString() => 'CentralApiUnreachable($message)';
}

/// كتابة غادرت الجهاز ولم يصل ردها: ربما نُفِّذت. لا تُعاد تلقائياً على أي
/// عنوان؛ إعادتها بنفس مفتاح التكرار قرار المستدعي.
class CentralApiOutcomeUnknown extends CentralApiUnreachable {
  const CentralApiOutcomeUnknown(super.message);

  @override
  String toString() => 'CentralApiOutcomeUnknown($message)';
}

/// فشل التحقق من هوية السيرفر: الشهادة غير مثبتة أو غابت.
class CentralApiIdentityException implements Exception {
  const CentralApiIdentityException(this.message);

  final String message;

  @override
  String toString() => 'CentralApiIdentityException($message)';
}

/// إعداد السيرفر المركزي: LAN أولاً ثم Tailscale، بلا عنوان غير آمن.
class CentralApiConfig {
  CentralApiConfig(List<Uri> baseUrls)
      : baseUrls = List.unmodifiable(baseUrls) {
    if (baseUrls.isEmpty) {
      throw const CentralApiConfigException('لا يوجد عنوان للسيرفر');
    }
    for (final url in baseUrls) {
      if (!isAllowedUrl(url)) {
        throw CentralApiConfigException(
            'عنوان السيرفر يجب أن يكون HTTPS أو شبكة محلية خاصة: ${url.host}');
      }
    }
  }

  final List<Uri> baseUrls;

  /// HTTPS دائماً، أو http فقط لعنوان محلي/شبكة خاصة. لا كلمات مرور بالرابط.
  static bool isAllowedUrl(Uri url) {
    if (url.userInfo.isNotEmpty) return false;
    if (url.host.isEmpty) return false;
    if (url.scheme == 'https') return true;
    if (url.scheme != 'http') return false;
    final host = url.host;
    if (host == 'localhost' || host.endsWith('.local')) return true;
    final ip = InternetAddress.tryParse(host);
    if (ip == null || ip.type != InternetAddressType.IPv4) return false;
    final b = ip.rawAddress;
    return b[0] == 10 ||
        b[0] == 127 ||
        (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
        (b[0] == 192 && b[1] == 168);
  }
}

typedef CertificateVerifier = bool Function(X509Certificate certificate);

/// عميل الـAPI المركزي (CS3 مستقل عن الواجهات):
/// - عند تمرير [verifyCertificate] لا يُوثق بأي جهة من النظام، فتمر كل شهادة
///   على التثبيت أثناء المصافحة وقبل إرسال أي رمز أو جسم.
/// - HTTP العادي لا يحمل رمزاً ولا جسماً إلا إلى loopback؛ السيرفر المركزي لا
///   يستمع للشبكة بغير TLS أصلاً.
/// - قراءة/كتابة JSON، مفتاح تكرار للكتابة، ولا تسجيل لأي سرّ أو نص رسالة.
class CentralApiClient {
  CentralApiClient({
    required this.config,
    this.tokens,
    this.verifyCertificate,
    this.timeout = const Duration(seconds: 10),
  });

  final CentralApiConfig config;
  final CentralTokenStore? tokens;
  final CertificateVerifier? verifyCertificate;
  final Duration timeout;

  Uri? _lastGood;

  Uri? get lastGood => _lastGood;

  /// الترتيب: آخر عنوان ناجح أولاً، ثم بقية العناوين بترتيب الإعداد (LAN ثم Tailscale).
  List<Uri> get candidates {
    final last = _lastGood;
    if (last == null) return config.baseUrls;
    return [last, ...config.baseUrls.where((u) => u != last)];
  }

  Future<Map<String, dynamic>> get(String path, {Map<String, String>? query}) =>
      _request('GET', path, query: query);

  Future<Map<String, dynamic>> post(String path,
          {Object? body, String? idempotencyKey}) =>
      _request('POST', path, body: body, idempotencyKey: idempotencyKey);

  Future<Map<String, dynamic>> put(String path,
          {Object? body, String? idempotencyKey}) =>
      _request('PUT', path, body: body, idempotencyKey: idempotencyKey);

  Future<Map<String, dynamic>> patch(String path,
          {Object? body, String? idempotencyKey}) =>
      _request('PATCH', path, body: body, idempotencyKey: idempotencyKey);

  /// تجديد جلسة الجهاز بسرّه المحفوظ (يُضبط من [CentralRepositories]). يعيد true
  /// إن صدر رمز جديد. يستدعيه العميل وحده عند 401 فتستمر الشاشات بلا مطالبة.
  Future<bool> Function()? sessionRenewer;
  Future<bool>? _renewFlight;
  int renewAttempts = 0;

  Future<bool> _renewOnce() {
    final running = _renewFlight;
    if (running != null) return running;
    renewAttempts++;
    late final Future<bool> flight;
    flight = (sessionRenewer!)().whenComplete(() {
      if (identical(_renewFlight, flight)) _renewFlight = null;
    });
    return _renewFlight = flight;
  }

  /// 401 على مسار غير مصادقة: تجديد واحد مشترك ثم إعادة الطلب مرة واحدة. فشل
  /// الشبكة أثناء التجديد لا يمسح شيئاً (الجهاز يبقى مقترناً)؛ والرفض النهائي من
  /// السيرفر وحده يترك الـ401 يصل للواجهة (يلزم اقتران جديد).
  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
    String? idempotencyKey,
  }) async {
    try {
      return await _requestOnce(method, path,
          query: query, body: body, idempotencyKey: idempotencyKey);
    } on CentralApiException catch (error) {
      if (error.status != 401 ||
          sessionRenewer == null ||
          path.startsWith('/api/v1/auth/')) {
        rethrow;
      }
      bool renewed;
      try {
        renewed = await _renewOnce();
      } on CentralApiException {
        throw error; // رفض نهائي: يصل الـ401 الأصلي للواجهة
      }
      if (!renewed) throw error;
      return _requestOnce(method, path,
          query: query, body: body, idempotencyKey: idempotencyKey);
    }
  }

  Future<Map<String, dynamic>> _requestOnce(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
    String? idempotencyKey,
  }) async {
    final token = await tokens?.read();
    final payload = body == null ? null : jsonEncode(body);
    final isRead = method == 'GET';
    final carriesSecrets =
        (token != null && token.isNotEmpty) || payload != null;
    final verifier = verifyCertificate;
    CentralApiUnreachable? lastError;
    var blockedInsecure = false;
    for (final base in candidates) {
      if (base.scheme != 'https' && carriesSecrets && !_isLoopback(base.host)) {
        blockedInsecure = true;
        continue;
      }
      final basePath = base.path.endsWith('/')
          ? base.path.substring(0, base.path.length - 1)
          : base.path;
      final uri = base.replace(
          path: '$basePath$path',
          queryParameters: (query?.isEmpty ?? true) ? null : query);
      final client = HttpClient(
          context: verifier == null
              ? null
              : SecurityContext(withTrustedRoots: false))
        ..connectionTimeout = timeout;
      if (verifier != null) {
        client.badCertificateCallback =
            (certificate, host, port) => verifier(certificate);
      }
      // بعد هذه العلامة قد يكون الطلب وصل للسيرفر.
      var sent = false;
      void failed(String message) {
        if (sent && !isRead) throw CentralApiOutcomeUnknown(message);
        lastError = CentralApiUnreachable(message);
      }

      try {
        final request = await client.openUrl(method, uri).timeout(timeout);
        sent = true;
        request.headers.set('Accept', 'application/json');
        if (token != null && token.isNotEmpty) {
          request.headers.set('Authorization', 'Bearer $token');
        }
        if (idempotencyKey != null) {
          request.headers.set('Idempotency-Key', idempotencyKey);
        }
        if (payload != null) {
          request.headers.contentType =
              ContentType('application', 'json', charset: 'utf-8');
          request.add(utf8.encode(payload));
        }
        final response = await request.close().timeout(timeout);
        if (verifier != null && base.scheme == 'https') {
          final certificate = response.certificate;
          if (certificate == null || !verifier(certificate)) {
            throw const CentralApiIdentityException(
                'شهادة السيرفر المركزي غير مثبتة');
          }
        }
        final text = utf8.decode(await response
            .fold<List<int>>(<int>[], (a, c) => a..addAll(c))
            .timeout(timeout));
        _lastGood = base;
        return _decode(response.statusCode, text);
      } on SocketException catch (error) {
        failed('تعذّر الوصول للسيرفر: ${error.message}');
      } on HttpException {
        failed('انقطع الاتصال بالسيرفر قبل اكتمال الرد');
      } on TimeoutException {
        failed('لم يرد السيرفر ضمن المهلة');
      } on HandshakeException {
        // لا نخفف التحقق ولا نجرّب عنواناً آخر بشهادة غير موثوقة.
        throw const CentralApiIdentityException(
            'تعذّر التحقق من شهادة السيرفر المركزي');
      } finally {
        client.close(force: true);
      }
    }
    if (lastError == null && blockedInsecure) {
      throw const CentralApiIdentityException(
          'لا يُرسل رمز أو بيانات عبر HTTP غير مشفّر؛ استخدم عنوان HTTPS');
    }
    throw lastError ?? const CentralApiUnreachable('تعذّر الوصول للسيرفر');
  }

  static bool _isLoopback(String host) =>
      host == 'localhost' ||
      (InternetAddress.tryParse(host)?.isLoopback ?? false);

  Map<String, dynamic> _decode(int status, String text) {
    Map<String, dynamic> json = const {};
    if (text.isNotEmpty) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is Map) json = Map<String, dynamic>.from(decoded);
      } on FormatException {
        throw CentralApiException(
            status, 'invalid_response', 'رد غير مفهوم من السيرفر');
      }
    }
    final requestId = json['requestId']?.toString();
    TrustedClock.observeServer(json['serverTime']);
    if (status < 200 || status >= 300) {
      final error = json['error'] is Map
          ? Map<String, dynamic>.from(json['error'] as Map)
          : const <String, dynamic>{};
      throw CentralApiException(
        status,
        '${error['code'] ?? 'server_error'}',
        '${error['message'] ?? 'خطأ من السيرفر'}',
        requestId: requestId,
      );
    }
    final data = json['data'];
    if (data is Map) return Map<String, dynamic>.from(data);
    return {'value': data};
  }
}
