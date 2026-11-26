import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// عميل لوحة المشروع الوطني (admin.ftth.iq) — مبني على طلبات التقطناها من اللوحة.
/// ملاحظة: API غير موثق رسمياً، قد يتغير. تحقق دائماً من الأخطاء.
class FtthApiException implements Exception {
  final int? status;
  final String message;
  FtthApiException(this.message, [this.status]);
  @override
  String toString() => 'FtthApiException($status): $message';
}

class FtthApi {
  static const _host = 'https://admin.ftth.iq';
  // معرّف التطبيق الذي ترسله اللوحة في كل طلب (X-Client-App)
  static const _clientApp = '53d57a7f-3f89-4e9d-873b-3d071bc6dd9f';

  final _storage = const FlutterSecureStorage();
  final http.Client _http;
  String? _accessToken;
  DateTime? _expiresAt;

  FtthApi({http.Client? client}) : _http = client ?? http.Client();

  Map<String, String> get _baseHeaders => {
        'Accept': 'application/json',
        'X-Client-App': _clientApp,
        'X-User-Role': '0', // Contractor
      };

  // ---------- المصادقة ----------
  /// تسجيل الدخول. يحفظ بيانات الدخول مشفّرة على الجهاز لإعادة الدخول تلقائياً.
  Future<void> login(String username, String password) async {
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
      throw FtthApiException('الحساب يتطلب مصادقة ثنائية (غير مدعومة بعد)');
    }
    _accessToken = j['access_token'] as String;
    final secs = (j['expires_in'] as num?)?.toInt() ?? 3600;
    _expiresAt = DateTime.now().add(Duration(seconds: secs - 60));
    await _storage.write(key: 'ftth_user', value: username);
    await _storage.write(key: 'ftth_pass', value: password);
  }

  /// إعادة الدخول من البيانات المحفوظة (لم نلتقط طلب refresh_token بعد، فنعيد الدخول).
  Future<void> _relogin() async {
    final u = await _storage.read(key: 'ftth_user');
    final p = await _storage.read(key: 'ftth_pass');
    if (u == null || p == null)
      throw FtthApiException('لا توجد بيانات دخول محفوظة');
    await login(u, p);
  }

  Future<void> logout() async {
    _accessToken = null;
    await _storage.delete(key: 'ftth_user');
    await _storage.delete(key: 'ftth_pass');
  }

  Future<dynamic> _get(String path, [Map<String, dynamic>? query]) async {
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
      await _relogin();
      res = await send();
    }
    if (res.statusCode != 200) {
      throw FtthApiException('خطأ من الخادم: $path', res.statusCode);
    }
    return jsonDecode(utf8.decode(res.bodyBytes));
  }

  Future<void> _postAction(String path) async {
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
      await _relogin();
      response = await send();
    }
    if (response.statusCode != 200) {
      throw FtthApiException(
        'تعذر تنفيذ الإجراء في بوابة المشروع الوطني',
        response.statusCode,
      );
    }
  }

  Future<void> suspendSubscription(String subscriptionId) => _postAction(
        '/api/subscriptions/${Uri.encodeComponent(subscriptionId)}/suspend',
      );

  Future<void> unsuspendSubscription(String subscriptionId) => _postAction(
        '/api/subscriptions/${Uri.encodeComponent(subscriptionId)}/unsuspend',
      );

  /// محاولة استعادة الجلسة من بيانات الدخول المحفوظة (عند فتح التطبيق)
  Future<bool> restoreSession() async {
    try {
      await _relogin();
      return true;
    } catch (_) {
      return false;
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

  /// حالة الـ ONT (Up/Down) وقدرة الاستقبال rxPower
  Future<({String status, double? rxPower})> ontStatus(String username) async {
    final m = (await _get('/api/subscriptions/device/ont', {
      'username': username,
    }))['model'];
    return (
      status: (m['status']?['displayValue'] ?? '') as String,
      rxPower: (m['rxPower'] as num?)?.toDouble(),
    );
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

  // تجديد الاشتراك يحتاج تفاصيل الطلب من تسجيل البوابة قبل ربطه.
}
