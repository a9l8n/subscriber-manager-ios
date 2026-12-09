import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:http/http.dart' as http;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'app_state.dart';
import 'smart/signal_cache.dart';

/// عميل لوحة المشروع الوطني (admin.ftth.iq) — مبني على طلبات التقطناها من اللوحة.
/// ملاحظة: API غير موثق رسمياً، قد يتغير. تحقق دائماً من الأخطاء.
class FtthApiException implements Exception {
  final int? status;
  final String message;

  /// من ترويسة Retry-After (إن وُجدت) لاحترام حدود المعدل.
  final Duration? retryAfter;
  FtthApiException(this.message, [this.status, this.retryAfter]);
  @override
  String toString() => 'FtthApiException($status): $message';
}

/// عرض سعر التجديد/التمديد (من calculate-price) قبل التنفيذ
class RenewQuote {
  final String subscriptionId, bundleId, planName;
  final List<Map<String, String>> services;
  final int commitment, salesType;
  final bool extend; // true = تمديد (مشترك فعّال)، false = تجديد (منتهٍ)
  final double price, tax, total;
  final List<int> periods; // فترات الالتزام المتاحة بالأشهر
  const RenewQuote({
    required this.subscriptionId,
    required this.bundleId,
    required this.planName,
    required this.services,
    required this.commitment,
    required this.salesType,
    required this.extend,
    required this.price,
    required this.tax,
    required this.total,
    required this.periods,
  });
}

/// حالة جلسة بوابة FTTH كما يراها كل التطبيق (مصدر واحد للواجهات).
enum PortalSessionState {
  /// لم تُفحص بعد (بداية التشغيل).
  unknown,

  /// لا حساب مربوط: الدخول يكون مرة واحدة عند تأسيس المكتب.
  unlinked,

  /// جلسة صالحة (أو قابلة للتجديد تلقائياً).
  active,

  /// التجديد جارٍ الآن (طلب واحد مشترك).
  refreshing,

  /// انقطاع شبكة/خطأ مؤقت بالبوابة: الحساب يبقى مربوطاً ويُعاد التجديد تلقائياً.
  offline,

  /// رفضت البوابة بيانات الدخول المحفوظة (كلمة مرور تغيّرت/حساب مقفل): المصادقة
  /// من جديد مطلوبة، ولا إعادة محاولة تلقائية حتى لا يُقفل الحساب.
  needsReauth,

  /// الوضع المركزي: السيرفر يملك جلسة البوابة، والجهاز لا يحمل بيانات اعتمادها.
  serverManaged,
}

class FtthApi {
  /// عدد طلبات الشبكة منذ فتح التطبيق (للتشخيص)
  static int requests = 0;
  /// عدد عمليات التجديد/التمديد الجارية الآن (يمنع الفحص من المنافسة معها على الشبكة).
  static int changesActive = 0;
  final Map<String, Future<void>> _changeFlights = {};
  final Map<String, DateTime> _changeDone = {};
  static const _host = 'https://admin.ftth.iq';
  // معرّف التطبيق الذي ترسله اللوحة في كل طلب (X-Client-App)
  static const _clientApp = '53d57a7f-3f89-4e9d-873b-3d071bc6dd9f';

  final _storage = const FlutterSecureStorage();
  final http.Client _http;
  String? _accessToken;
  DateTime? _expiresAt;
  int _sessionRevision = 0;
  Future<void>? _reloginFlight;

  /// حالة الجلسة الموحّدة (تستمع لها الواجهة بدل أي نافذة دخول خاصة بكل قسم).
  final ValueNotifier<PortalSessionState> sessionState =
      ValueNotifier(PortalSessionState.unknown);
  bool _needsReauth = false;
  DateTime? _lastAuthAt;
  int _netFailures = 0;
  DateTime? _retryNotBefore;
  Object? _lastTransientError;

  /// مهلة الانتظار قبل إعادة محاولة التجديد بعد فشل شبكة (تتصاعد وتُقيَّد بدقيقة).
  /// تُحقن بالاختبارات.
  final Duration Function(int failures) reloginBackoff;

  static Duration defaultBackoff(int failures) => Duration(
      seconds: const [3, 10, 30, 60][(failures - 1).clamp(0, 3)]);

  static const _twoFactorMessage = 'الحساب يتطلب مصادقة ثنائية (غير مدعومة بعد)';

  FtthApi(
      {http.Client? client,
      this.persistCredentials = true,
      this.reloginBackoff = defaultBackoff})
      : _http = client ?? http.Client();

  /// الوضع المركزي: السيرفر وحده يملك جلسة البوابة. يُضبط من AppState؛ وعندها لا
  /// يدخل هذا الجهاز للبوابة ولا يقرأ بيانات اعتمادها ولا يطلب تسجيل دخول.
  bool Function() isServerManaged = _never;
  static bool _never() => false;

  static FtthApiException get _serverManagedError => FtthApiException(
      'الجلسة تُدار من السيرفر المركزي؛ هذا الجهاز لا يدخل للبوابة مباشرة', 403);

  void _setState(PortalSessionState s) {
    if (sessionState.value != s) sessionState.value = s;
  }

  /// false = جلسة تحقق عابرة (دخول على السيرفر المركزي): لا تحفظ بيانات
  /// الدخول، ولا تستعير المحفوظة لحساب آخر، ولا تمسحها.
  final bool persistCredentials;

  /// يغلق اتصال جلسة عابرة بعد استعمالها.
  void close() => _http.close();

  Map<String, String> get _baseHeaders => {
        'Accept': 'application/json',
        'X-Client-App': _clientApp,
        'X-User-Role': '0', // Contractor
      };

  // ---------- المصادقة ----------
  /// تسجيل الدخول. يحفظ بيانات الدخول مشفّرة على الجهاز لإعادة الدخول تلقائياً.
  Future<void> login(String username, String password) async {
    if (isServerManaged()) throw _serverManagedError;
    final revision = ++_sessionRevision;
    _reloginFlight = null;
    await _authenticate(username, password, revision);
    if (!persistCredentials) return;
    await _storage.write(key: 'ftth_user', value: username);
    if (revision != _sessionRevision) return;
    await _storage.write(key: 'ftth_pass', value: password);
    await _storeToken(revision);
  }

  /// يعتمد رمز جلسة تحقق **عابرة** نجحت للتو، بلا تسجيل دخول ثانٍ. بيانات
  /// الدخول تُحفظ كما يحفظها [login] لإعادة الدخول عند انتهاء الجلسة.
  Future<void> adoptSession(
      FtthApi verified, String username, String password) async {
    final token = verified._accessToken;
    if (verified.persistCredentials || token == null) {
      throw StateError('لا توجد جلسة تحقق عابرة لاعتمادها');
    }
    final revision = ++_sessionRevision;
    _reloginFlight = null;
    _accessToken = token;
    _expiresAt = verified._expiresAt;
    _markAuthenticated();
    if (!persistCredentials) return;
    await _storage.write(key: 'ftth_user', value: username);
    if (revision != _sessionRevision) return;
    await _storage.write(key: 'ftth_pass', value: password);
    await _storeToken(revision);
  }

  void _markAuthenticated() {
    _needsReauth = false;
    _netFailures = 0;
    _retryNotBefore = null;
    _lastTransientError = null;
    _setState(PortalSessionState.active);
  }

  /// الرمز الحالي يُحفظ بالتخزين الآمن نفسه: يبقى صالحاً بعد إغلاق التطبيق فلا
  /// يلزم دخول جديد على البوابة عند كل تشغيل ما دام لم ينتهِ.
  Future<void> _storeToken(int revision) async {
    final token = _accessToken, at = _expiresAt;
    if (!persistCredentials || token == null || at == null) return;
    try {
      if (revision != _sessionRevision) return;
      await _storage.write(key: 'ftth_token', value: token);
      await _storage.write(
          key: 'ftth_token_exp', value: at.toUtc().toIso8601String());
    } catch (_) {}
  }

  Future<void> _loadStoredToken() async {
    try {
      final token = await _storage.read(key: 'ftth_token');
      final at = DateTime.tryParse(
          await _storage.read(key: 'ftth_token_exp') ?? '');
      if (token != null && token.isNotEmpty && at != null) {
        _accessToken = token;
        _expiresAt = at.toLocal();
      }
    } catch (_) {}
  }

  Future<void> _authenticate(
      String username, String password, int revision) async {
    final res = await _http.post(
      Uri.parse('$_host/api/auth/Contractor/token'),
      headers: {
        ..._baseHeaders,
        'Content-Type': 'application/x-www-form-urlencoded',
      },
      body: {
        'grant_type': 'password',
        'scope': 'openid profile',
        'username': username,
        'password': password,
      },
    ).timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      throw FtthApiException('فشل تسجيل الدخول', res.statusCode);
    }
    final j = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    if (j['second_factor_required'] == true) {
      throw FtthApiException(_twoFactorMessage);
    }
    if (revision != _sessionRevision) {
      throw FtthApiException('تغيّرت جلسة الوكيل أثناء الطلب', 401);
    }
    final token = j['access_token'];
    if (token is! String || token.isEmpty) {
      throw FtthApiException('استجابة تسجيل الدخول ناقصة');
    }
    _accessToken = token;
    final secs = (j['expires_in'] as num?)?.toInt() ?? 3600;
    _expiresAt = DateTime.now().add(Duration(seconds: secs - 60));
    _markAuthenticated();
  }

  /// تجديد الجلسة: **مسار واحد** لكل التطبيق (القراءة والإجراءات والرفع).
  /// - الطلبات المتزامنة تشترك في تجديد واحد جارٍ.
  /// - طلب وصله 401 من رمز استُبدل للتو لا يعيد التجديد (رمز طازج أقل من 3 ثوانٍ).
  /// - رفض البوابة لبيانات الدخول (400/401/403) يوقف المحاولات التلقائية حتى
  ///   مصادقة جديدة صريحة، فلا تُقفل البوابة الحساب بتكرار محاولات خاطئة.
  /// - انقطاع الشبكة/خطأ مؤقت: لا خروج ولا حذف، ومهلة تصاعدية قبل المحاولة التالية.
  Future<void> _relogin({bool after401 = false}) {
    if (isServerManaged()) return Future.error(_serverManagedError);
    if (!persistCredentials) {
      return Future.error(FtthApiException('انتهت جلسة التحقق', 401));
    }
    final running = _reloginFlight;
    if (running != null) return running;
    final last = _lastAuthAt;
    if (after401 &&
        last != null &&
        _accessToken != null &&
        DateTime.now().difference(last) < const Duration(seconds: 3)) {
      return Future.value();
    }
    if (_needsReauth) {
      return Future.error(FtthApiException(
          'انتهت صلاحية الجلسة وتعذّر تجديدها. أعد المصادقة بحساب البوابة', 401));
    }
    final wait = _retryNotBefore;
    if (wait != null && DateTime.now().isBefore(wait)) {
      return Future.error(_lastTransientError ??
          FtthApiException('البوابة غير متاحة مؤقتاً، ستُعاد المحاولة تلقائياً'));
    }
    final revision = _sessionRevision;
    late final Future<void> flight;
    flight = () async {
      _setState(PortalSessionState.refreshing);
      final u = await _storage.read(key: 'ftth_user');
      final p = await _storage.read(key: 'ftth_pass');
      if (revision != _sessionRevision || u == null || p == null) {
        _setState(PortalSessionState.unlinked);
        throw FtthApiException('ماكو بيانات دخول محفوظة', 401);
      }
      try {
        await _authenticate(u, p, revision);
        _lastAuthAt = DateTime.now(); // آخر تجديد تلقائي (لتجاهل 401 المتأخر)
        await _storeToken(revision);
      } on FtthApiException catch (e) {
        final rejected = e.status == 400 ||
            e.status == 401 ||
            e.status == 403 ||
            e.message == _twoFactorMessage;
        if (revision == _sessionRevision) {
          if (rejected) {
            _needsReauth = true;
            _accessToken = null;
            _expiresAt = null;
            _setState(PortalSessionState.needsReauth);
          } else {
            _noteTransient(e);
          }
        }
        rethrow;
      } catch (e) {
        if (revision == _sessionRevision) _noteTransient(e);
        rethrow;
      }
    }().whenComplete(() {
      if (identical(_reloginFlight, flight)) _reloginFlight = null;
    });
    _reloginFlight = flight;
    return flight;
  }

  void _noteTransient(Object error) {
    _netFailures++;
    _lastTransientError = error;
    _retryNotBefore = DateTime.now().add(reloginBackoff(_netFailures));
    _setState(PortalSessionState.offline);
  }

  /// اسم الحساب المربوط (null إذا غير مربوط)
  Future<String?> savedUser() async {
    final u = await _storage.read(key: 'ftth_user');
    final p = await _storage.read(key: 'ftth_pass');
    return (u == null || u.isEmpty || p == null) ? null : u;
  }

  Future<void> logout() async {
    _sessionRevision++;
    _reloginFlight = null;
    _accessToken = null;
    _expiresAt = null;
    _needsReauth = false;
    _netFailures = 0;
    _retryNotBefore = null;
    _lastTransientError = null;
    _lastAuthAt = null;
    _setState(PortalSessionState.unlinked);
    if (!persistCredentials) return;
    await _storage.delete(key: 'ftth_user');
    await _storage.delete(key: 'ftth_pass');
    await _storage.delete(key: 'ftth_token');
    await _storage.delete(key: 'ftth_token_exp');
  }

  Future<dynamic> _get(String path, [Map<String, dynamic>? query]) async {
    requests++;
    if (_accessToken == null ||
        (_expiresAt?.isBefore(DateTime.now()) ?? true)) {
      await _relogin();
    }
    Future<http.Response> send() => _http.get(
          Uri.parse('$_host$path').replace(
              queryParameters: query?.map((k, v) => MapEntry(k, '$v'))),
          headers: {..._baseHeaders, 'Authorization': 'Bearer $_accessToken'},
        ).timeout(const Duration(seconds: 20));
    var res = await send();
    if (res.statusCode == 401) {
      await _relogin(after401: true);
      res = await send();
    }
    if (res.statusCode != 200) {
      throw FtthApiException('خطأ من الخادم: $path', res.statusCode,
          parseRetryAfter(res.headers['retry-after']));
    }
    return jsonDecode(utf8.decode(res.bodyBytes));
  }

  /// Retry-After: عدد ثوانٍ أو تاريخ HTTP. يُقيَّد بدقيقتين كحد أقصى.
  static Duration? parseRetryAfter(String? v, {DateTime? now}) {
    if (v == null || v.trim().isEmpty) return null;
    final secs = int.tryParse(v.trim());
    Duration? d;
    if (secs != null) {
      d = Duration(seconds: secs);
    } else {
      try {
        final at = HttpDate.parse(v.trim());
        d = at.difference((now ?? DateTime.now()).toUtc());
      } catch (_) {
        return null;
      }
    }
    if (d.isNegative) return Duration.zero;
    return d > const Duration(minutes: 2) ? const Duration(minutes: 2) : d;
  }

  Future<void> _postAction(String path) async {
    requests++;
    if (_accessToken == null ||
        (_expiresAt?.isBefore(DateTime.now()) ?? true)) {
      await _relogin();
    }
    Future<http.Response> send() => _http.post(
          Uri.parse('$_host$path'),
          headers: {
            ..._baseHeaders,
            'Authorization': 'Bearer $_accessToken',
            'Content-Length': '0',
          },
        ).timeout(const Duration(seconds: 20));
    var response = await send();
    if (response.statusCode == 401) {
      await _relogin(after401: true);
      response = await send();
    }
    if (response.statusCode != 200) {
      throw FtthApiException(
        'ما نجح تنفيذ الإجراء في بوابة المشروع الوطني',
        response.statusCode,
      );
    }
  }

  // ---------- إرسال عام (JSON / رفع ملف) ----------
  Future<void> _ensureToken() async {
    if (_accessToken == null ||
        (_expiresAt?.isBefore(DateTime.now()) ?? true)) {
      await _relogin();
    }
  }

  Future<dynamic> _postJson(String path, Map<String, dynamic> body) async {
    requests++;
    await _ensureToken();
    Future<http.Response> send() => _http
        .post(
          Uri.parse('$_host$path'),
          headers: {
            ..._baseHeaders,
            'Authorization': 'Bearer $_accessToken',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 30));
    var res = await send();
    if (res.statusCode == 401) {
      await _relogin(after401: true);
      res = await send();
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw FtthApiException('ما نجح تنفيذ الطلب', res.statusCode);
    }
    final t = utf8.decode(res.bodyBytes);
    if (t.trim().isEmpty) return null;
    try {
      return jsonDecode(t);
    } catch (_) {
      return null;
    }
  }

  /// رفع ملف (صورة) والحصول على معرّفه
  Future<String> uploadFile(File f) async {
    await _ensureToken();
    Future<http.Response> send() async {
      final req = http.MultipartRequest('POST', Uri.parse('$_host/api/files'))
        ..headers.addAll(
            {..._baseHeaders, 'Authorization': 'Bearer $_accessToken'})
        ..files.add(await http.MultipartFile.fromPath('file', f.path));
      return http.Response.fromStream(
          await _http.send(req).timeout(const Duration(seconds: 60)));
    }

    var res = await send();
    if (res.statusCode == 401) {
      await _relogin(after401: true);
      res = await send();
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw FtthApiException('ما نجح رفع الصورة', res.statusCode);
    }
    final j = jsonDecode(utf8.decode(res.bodyBytes));
    final id = j is Map ? (j['id'] ?? (j['model'] is Map ? j['model']['id'] : null)) : null;
    if (id == null) throw FtthApiException('رد غير متوقع عند رفع الصورة');
    return '$id';
  }

  Future<List<Map<String, dynamic>>> ticketCategories() async {
    final r = await _get('/api/support/tickets/categories');
    final l = r is Map ? (r['items'] ?? r['model'] ?? []) : r;
    return (l as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  Future<List<Map<String, dynamic>>> zones() async {
    final r = await _get('/api/locations/zones');
    final l = r is Map ? (r['items'] ?? r['model'] ?? []) : r;
    return (l as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  Future<String> createTicket({
    required String categoryId,
    required String summary,
    required String details,
    required String zoneId,
    List<String> attachmentsIds = const [],
  }) async {
    final id = _uuid4();
    await _postJson('/api/support/tickets', {
      'ticketId': id,
      'categoryId': categoryId,
      'summary': summary,
      'details': details,
      'zoneId': zoneId,
      'customerId': null,
      'attachmentsIds': attachmentsIds,
    });
    return id;
  }

  Future<void> postTicketComment(String ticketId, String body) =>
      _postJson('/api/support/tickets/${Uri.encodeComponent(ticketId)}/comments',
          {'body': body, 'ticketId': ticketId});

  Future<void> addTicketAttachments(String ticketId, List<String> ids) =>
      _postJson(
          '/api/support/tickets/${Uri.encodeComponent(ticketId)}/add-attachments',
          {'ticketId': ticketId, 'attachmentsIds': ids});

  static String _uuid4() {
    final r = Random.secure();
    final b = List<int>.generate(16, (_) => r.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }

  Future<void> suspendSubscription(String subscriptionId) => _postAction(
        '/api/subscriptions/${Uri.encodeComponent(subscriptionId)}/suspend',
      );

  /// قطع جلسة المشترك (يعيد الاتصال تلقائياً) — نفس إجراء "قطع الاتصال" في البوابة
  Future<void> disconnectSubscription(String subscriptionId) => _postAction(
        '/api/subscriptions/${Uri.encodeComponent(subscriptionId)}/disconnect',
      );

  Future<void> unsuspendSubscription(String subscriptionId) => _postAction(
        '/api/subscriptions/${Uri.encodeComponent(subscriptionId)}/unsuspend',
      );

  /// محاولة استعادة الجلسة من بيانات الدخول المحفوظة (عند فتح التطبيق)
  ///
  /// يعيد true إن كانت الجلسة صالحة أو قابلة للتجديد تلقائياً (حتى لو انقطع الإنترنت
  /// الآن: لا خروج بسبب انقطاع مؤقت)، وfalse فقط إن لم يوجد حساب مربوط أو رفضت
  /// البوابة بيانات الدخول (يلزم عندها مصادقة جديدة).
  Future<bool> restoreSession() async {
    if (!persistCredentials || isServerManaged()) return false;
    final user = await savedUser();
    if (user == null) {
      _setState(PortalSessionState.unlinked);
      return false;
    }
    if (_accessToken == null) await _loadStoredToken();
    final at = _expiresAt;
    if (_accessToken != null &&
        at != null &&
        at.isAfter(DateTime.now().add(const Duration(minutes: 2)))) {
      _markAuthenticated();
      return true;
    }
    try {
      await _relogin();
      return true;
    } catch (_) {
      // انقطاع مؤقت فقط يُبقي الجلسة مربوطة؛ الخروج أثناء الطلب أو الرفض لا.
      return sessionState.value == PortalSessionState.offline;
    }
  }

  // ---------- القراءة ----------
  /// رقم الشريك (partner id) واسمه
  Future<Map<String, dynamic>> currentUser() async =>
      (await _get('/api/current-user'))['model'] as Map<String, dynamic>;

  /// الرصيد بالدينار
  Future<double> walletBalance(String partnerId) async {
    final j = await _get('/api/partners/$partnerId/wallets/balance');
    return ((j['model']['balance']) as num).toDouble();
  }

  /// صفحة من الاشتراكات. status: Active | Expired | ... (من /api/subscriptions/statuses)
  Future<({int total, List<Map<String, dynamic>> items})> subscriptions({
    String? status,
    int page = 1,
    int pageSize = 50,
    String sortBy = 'expires',
    String direction = 'asc',
  }) async {
    final j = await _get('/api/subscriptions', {
      'pageSize': pageSize,
      'pageNumber': page,
      'sortCriteria.property': sortBy,
      'sortCriteria.direction': direction,
      if (status != null) 'status': status,
      'hierarchyLevel': 0,
    });
    return (
      total: (j['totalCount'] as num).toInt(),
      items: (j['items'] as List).cast<Map<String, dynamic>>(),
    );
  }

  /// تذاكر الدعم. tab: 0 الخاصة بي (مشتركيني) · 1 المعيّنة لي · 2 التي أنشأتها
  Future<({int total, List<Map<String, dynamic>> items})> tickets({
    int tab = 0,
    int page = 1,
    int pageSize = 12,
    int? status, // 1 مفتوحة · 2 مغلقة (حسب فلتر البوابة)
  }) async {
    final j = await _get('/api/support/tickets', {
      'pageSize': pageSize,
      'pageNumber': page,
      'sortCriteria.property': 'createdAt',
      'sortCriteria.direction': 'desc',
      'additionalFilter': tab,
      if (status != null) 'status': status,
    });
    final items = (j['items'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    return (total: (j['totalCount'] as num?)?.toInt() ?? items.length, items: items);
  }

  Future<Map<String, dynamic>> ticketDetails(String id) async {
    final j = await _get('/api/support/tickets/${Uri.encodeComponent(id)}');
    return Map<String, dynamic>.from((j['model'] ?? j) as Map);
  }

  Future<List<Map<String, dynamic>>> ticketComments(String id) async {
    final j = await _get('/api/support/tickets/${Uri.encodeComponent(id)}/comments',
        {'pageSize': 50, 'pageNumber': 1});
    return (j['items'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  /// كل الاشتراكات (يمرّ على كل الصفحات)
  Future<List<Map<String, dynamic>>> allSubscriptions({String? status}) async {
    final out = <Map<String, dynamic>>[];
    var page = 1;
    while (true) {
      final r = await subscriptions(status: status, page: page);
      out.addAll(r.items);
      if (out.length >= r.total || r.items.isEmpty) break;
      page++;
    }
    return out;
  }

  /// MAC / IP / ONT serial / FDT / FAT / الشركة المصنعة
  Future<Map<String, dynamic>> deviceDetails(String subscriptionId) async =>
      (await _get('/api/subscriptions/$subscriptionId/device'))['model']
          as Map<String, dynamic>;

  /// بيانات العميل المرتبطة بالاشتراك، ومنها الهاتف والاسم المسجل.
  Future<Map<String, dynamic>> customerDetails(String customerId) async =>
      (await _get('/api/customers/$customerId'))['model']
          as Map<String, dynamic>;

  /// حالة الـ ONT (Up/Down) وقدرة الاستقبال rxPower.
  /// القراءة تُسجَّل بوقتها الفعلي ([readAt] = بداية الطلب) ومصدرها؛ [persistNow]=false
  /// للمزامنة الجماعية (يحفظها المنسّق دفعة واحدة بدل حفظ كل قراءة).
  Future<({String status, double? rxPower})> ontStatus(
    String username, {
    DateTime? readAt,
    String source = 'detail',
    String subId = '',
    String deviceKey = '',
    bool persistNow = true,
  }) async {
    final started = readAt ?? DateTime.now();
    final m = (await _get('/api/subscriptions/device/ont', {
      'username': username,
    }))['model'];
    final status = (m['status']?['displayValue'] ?? '') as String;
    final rx = (m['rxPower'] as num?)?.toDouble();
    SignalCache.record(username, status, rx,
        at: started,
        source: source,
        subId: subId,
        deviceKey: deviceKey,
        persist: persistNow
            ? (map) {
                // قراءة مفردة (صفحة المشترك): حفظ خفيف للقراءات + تحديث مؤشر هذا المشترك فقط،
                // بلا إعادة كتابة حالة التطبيق ولا إعادة بناء كل الواجهات.
                try {
                  AppState.i.persistRxSoon();
                  AppState.i.rxApplied({username});
                } catch (_) {}
              }
            : null);
    return (status: status, rxPower: rx);
  }

  /// الإجراءات المسموحة لاشتراك (Renew, Suspend, ImmediateExtend ...)
  Future<List<String>> allowedActions(
    String subscriptionId,
    String customerId,
  ) async {
    final j = await _get('/api/subscriptions/allowed-actions', {
      'subscriptionIds': subscriptionId,
      'customerId': customerId,
    });
    final items = (j['items'] as List?) ?? const [];
    if (items.isEmpty) return [];
    final actions = (items.first['allowedActions'] as List?) ?? const [];
    return actions.map((action) {
      if (action is! Map) return '$action';
      return [
        for (final key in [
          'displayValue',
          'name',
          'value',
          'action',
          'code',
          'id',
        ])
          if (action[key] != null) '${action[key]}',
      ].join(' ');
    }).toList();
  }

  Future<bool?> subscriptionSuspended(
    String subscriptionId,
    String customerId,
  ) async {
    final actions = await allowedActions(subscriptionId, customerId);
    final normalized = actions.map((action) => action.toLowerCase()).toList();
    final canResume = normalized.any((action) =>
        action.contains('unsuspend') ||
        action.contains('un-suspend') ||
        action.contains('resume') ||
        action.contains('استئناف') ||
        action.contains('رفع الإيقاف') ||
        action.contains('إلغاء الإيقاف') ||
        action.contains('رفع التعليق') ||
        action.contains('إلغاء التعليق'));
    if (canResume) return true;
    final canSuspend = normalized.any((action) =>
        (action.contains('suspend') && !action.contains('unsuspend')) ||
        (action.contains('إيقاف') && !action.contains('إلغاء الإيقاف')) ||
        (action.contains('تعليق') && !action.contains('إلغاء التعليق')));
    if (canSuspend) return false;
    return null;
  }

  // ---------- التجديد والتمديد المباشر (مؤكد من التقاط حقيقي) ----------
  // الطلب واحد للحالتين: POST /api/subscriptions/{id}/change (changeType=1)،
  // واللوحة تقرر حسب حالة المشترك. الفرق في حساب السعر فقط:
  //   منتهٍ → planOperationType=Renew ، فعّال → planOperationType=Extend&changeType=1
  /// فترات الالتزام المتاحة: GET /api/plans/bundles?includePrices=false&subscriptionId=
  Future<List<int>> _commitmentPeriods(String subscriptionId) async {
    try {
      final b = await _get('/api/plans/bundles', {'includePrices': false, 'subscriptionId': subscriptionId});
      final items = b['items'] as List;
      if (items.isNotEmpty) {
        final cp = items.first['commitmentPeriods'];
        if (cp is List && cp.isNotEmpty) return cp.map((e) => (e as num).toInt()).toList();
      }
    } catch (_) {}
    return [1];
  }

  /// خطط الباقة المتاحة (Basic, Plus, Turbo, Pro Max…) من نفس قائمة اللوحة.
  /// عند أي اختلاف بالشكل ترجع قائمة فارغة فيبقى التجديد بالخطة الحالية.
  Future<List<({String id, String type})>> planVariants(
      String subscriptionId) async {
    try {
      final b = await _get('/api/plans/bundles',
          {'includePrices': false, 'subscriptionId': subscriptionId});
      final out = <({String id, String type})>[];
      final seen = <String>{};
      for (final it in (b['items'] as List)) {
        final vs = it is Map ? it['variants'] : null;
        if (vs is! List) continue;
        for (final v in vs) {
          if (v is! Map) continue;
          final id = '${v['id'] ?? v['value'] ?? ''}';
          final type = v['type'] is Map
              ? '${v['type']['displayValue'] ?? ''}'
              : '${v['displayValue'] ?? v['name'] ?? ''}';
          if (id.isNotEmpty && type.isNotEmpty && seen.add(id)) {
            out.add((id: id, type: type));
          }
        }
      }
      return out;
    } catch (_) {
      return [];
    }
  }

  Future<RenewQuote> changeQuote(String subscriptionId, String customerId,
      {required bool extend,
      int months = 1,
      Map<String, String>? service}) async {
    final d = (await _get('/api/subscriptions/$subscriptionId', {'customerId': customerId}))['model'];
    final plan = d['applicableSubscription'];
    final bundleId = plan['bundleId'] as String;
    final services = service != null
        ? [service]
        : (plan['variants'] as List)
            .map((v) =>
                {'value': '${v['id']}', 'type': '${v['type']['displayValue']}'})
            .toList();
    if (services.length != 1) {
      // الالتقاط كان لخدمة واحدة فقط؛ لا نخمّن صيغة الخدمات المتعددة
      throw FtthApiException('هذا الاشتراك فيه خدمات إضافية، نفّذه من اللوحة');
    }
    final periods = await _commitmentPeriods(subscriptionId);
    final commitment = periods.contains(months) ? months : periods.first;
    final sales = (d['salesType']?['id'] as num?)?.toInt() ?? 0;
    final p = await _get('/api/subscriptions/calculate-price', {
      'bundleId': bundleId,
      'commitmentPeriodValue': commitment,
      'planOperationType': extend ? 'Extend' : 'Renew',
      'subscriptionId': subscriptionId,
      'services': jsonEncode(services.first),
      'salesType': sales,
      if (extend) 'changeType': 1,
    });
    final m = p['model'];
    if (m['hasDifferentBillingPrice'] == true) {
      throw FtthApiException('تسعير غير معتاد لهذا الاشتراك، نفّذه من اللوحة');
    }
    final price = (m['totalPrice']['value'] as num).toDouble();
    return RenewQuote(
      subscriptionId: subscriptionId,
      bundleId: bundleId,
      planName: '${plan['planName'] ?? bundleId}',
      services: services.cast<Map<String, String>>(),
      commitment: commitment,
      salesType: sales,
      extend: extend,
      price: price,
      tax: (m['tax']?['amount']?['value'] as num?)?.toDouble() ?? 0,
      total: (m['totalBillingPrice']?['value'] as num?)?.toDouble() ?? price,
      periods: periods,
    );
  }

  static const tabadulStatusUrl =
      'https://admin.ftth.iq/page/tabadul-payment-status';

  /// طلب change واحد (محاولة واحدة؛ إعادة المحاولة فقط عند 401 لأنها تعني أن العملية لم تُنفَّذ)
  Future<Map<String, dynamic>> _postChange(
      RenewQuote q, Map<String, dynamic> paymentDetails) async {
    requests++;
    final revision = _sessionRevision;
    if (_accessToken == null || (_expiresAt?.isBefore(DateTime.now()) ?? true)) {
      await _relogin();
    }
    final body = jsonEncode({
      'simulatedPrice': q.price.round(),
      'bundleId': q.bundleId,
      'services': q.services,
      'commitmentPeriodValue': q.commitment,
      'salesType': q.salesType,
      'paymentDetails': paymentDetails,
      'changeType': 1,
    });
    Future<http.Response> send() => _http
        .post(
          Uri.parse('$_host/api/subscriptions/${q.subscriptionId}/change'),
          headers: {
            ..._baseHeaders,
            'Authorization': 'Bearer $_accessToken',
            'Content-Type': 'application/json',
          },
          body: body,
        )
        .timeout(const Duration(seconds: 30));
    void checkSession() {
      if (revision != _sessionRevision) {
        throw FtthApiException('تغيّرت جلسة الوكيل أثناء طلب التفعيل');
      }
    }

    checkSession();
    var res = await send();
    checkSession();
    if (res.statusCode == 401) {
      await _relogin(after401: true);
      checkSession();
      res = await send();
      checkSession();
    }
    if (res.statusCode != 200) {
      throw FtthApiException('رفضت اللوحة العملية', res.statusCode);
    }
    final j = jsonDecode(utf8.decode(res.bodyBytes));
    return j is Map ? Map<String, dynamic>.from(j) : <String, dynamic>{};
  }

  /// تنفيذ التجديد/التمديد: يخصم المبلغ من محفظة الوكيل. محاولة واحدة فقط (لا إعادة عند الأخطاء)
  Future<void> renew(RenewQuote q) {
    final key = q.subscriptionId;
    // ضغطة مكررة أثناء تنفيذ العملية: نعيد نفس العملية الجارية ولا نخصم مرة ثانية.
    final running = _changeFlights[key];
    if (running != null) return running;
    // وبعد نجاحها مباشرة نمنع تكرارها خلال 20 ثانية.
    final done = _changeDone[key];
    if (done != null &&
        DateTime.now().difference(done) < const Duration(seconds: 20)) {
      return Future.error(FtthApiException(
          'نُفّذت عملية لهذا الاشتراك قبل لحظات، حدّث وتحقق قبل التكرار'));
    }
    changesActive++;
    final run = () async {
      final j = await _postChange(
          q, {'paymentMethod': 'Wallet', 'walletSource': 'Partner'});
      if (j['paymentUrl'] != null) {
        throw FtthApiException('العملية تتطلب دفعاً خارجياً، أكملها من اللوحة');
      }
      _changeDone[key] = DateTime.now();
    }()
        .whenComplete(() {
      _changeFlights.remove(key);
      if (changesActive > 0) changesActive--;
    });
    _changeFlights[key] = run;
    return run;
  }

  /// الدفع ببطاقة عبر «تبادل»: ينشئ طلب دفع ويعيد رابط صفحة الدفع.
  /// لا يُخصم شيء حتى يدخل المستخدم بيانات بطاقته بنفسه في صفحة تبادل.
  Future<String> startTabadul(RenewQuote q) async {
    final j = await _postChange(q, {
      'paymentMethod': 'Tabadul',
      'statusPageBaseUrl': tabadulStatusUrl,
    });
    final url = '${j['paymentUrl'] ?? ''}';
    if (!url.startsWith('https://')) {
      throw FtthApiException('لم تُرجع اللوحة رابط دفع تبادل');
    }
    return url;
  }
}
