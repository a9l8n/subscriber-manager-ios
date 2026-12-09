import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:sqflite/sqflite.dart';

import '../core/app_version.dart';
import 'agent_identity.dart';
import 'api_tokens.dart';
import 'audit_log.dart';
import 'auth_service.dart';
import 'clock.dart';
import 'idempotency.dart';
import 'permissions.dart';
import 'rate_limiter.dart';
import 'role_control.dart';

/// خطأ API قابل للعرض: رمز ثابت، رسالة عربية، وحالة HTTP.
class ApiError implements Exception {
  const ApiError(this.status, this.code, this.message, {this.retryAfter});

  final int status;
  final String code;
  final String message;
  final Duration? retryAfter;

  factory ApiError.badRequest(String message) =>
      ApiError(400, 'bad_request', message);
  factory ApiError.unauthorized([String message = 'المصادقة مطلوبة']) =>
      ApiError(401, 'unauthorized', message);
  factory ApiError.forbidden(
          [String message = 'لا تملك صلاحية لهذا الإجراء']) =>
      ApiError(403, 'forbidden', message);
  factory ApiError.notFound([String message = 'المسار غير موجود']) =>
      ApiError(404, 'not_found', message);
  factory ApiError.methodNotAllowed() =>
      const ApiError(405, 'method_not_allowed', 'طريقة الطلب غير مسموحة');
  factory ApiError.payloadTooLarge() =>
      const ApiError(413, 'payload_too_large', 'حجم الطلب كبير');
  factory ApiError.rateLimited(Duration retryAfter) => ApiError(
        429,
        'rate_limited',
        'محاولات كثيرة. انتظر قليلاً ثم أعد المحاولة.',
        retryAfter: retryAfter,
      );

  @override
  String toString() => 'ApiError($status $code)';
}

/// استجابة ناجحة: البيانات فقط؛ الإطار (requestId) يضيفه الخادم.
class ApiResult {
  const ApiResult(this.status, this.data);

  final int status;
  final Object? data;
}

typedef ApiHandler = Future<ApiResult> Function(ApiRequestContext ctx);

/// مصنع مسارات إضافية يُركَّب على نفس اتصال القاعدة والساعة (مثل مسارات النطاق CS2).
typedef ExtraRoutesFactory = List<ApiRoute> Function(Database db, Clock clock);

enum ApiRateLimit { none, login, api }

class ApiRoute {
  const ApiRoute({
    required this.method,
    required this.path,
    required this.handler,
    this.auth = true,
    this.permission,
    this.idempotent = false,
    this.rateLimit = ApiRateLimit.api,
  });

  final String method;
  final String path;
  final ApiHandler handler;
  final bool auth;
  final String? permission;
  final bool idempotent;
  final ApiRateLimit rateLimit;
}

/// الخدمات المتاحة لمعالج المسار.
class ApiServices {
  const ApiServices({
    required this.auth,
    required this.audit,
    required this.idempotency,
    required this.db,
    required this.clock,
  });

  final AuthService auth;
  final AuditLog audit;
  final IdempotencyStore idempotency;
  final Database db;
  final Clock clock;
}

class ApiRequestContext {
  ApiRequestContext({
    required this.services,
    required this.requestId,
    required this.method,
    required this.path,
    required this.pathParams,
    required this.query,
    required this.headers,
    required this.rawBody,
    required this.body,
    required this.remoteAddress,
  });

  final ApiServices services;
  final String requestId;
  final String method;
  final String path;
  final Map<String, String> pathParams;
  final Map<String, String> query;
  final Map<String, String> headers;
  final String rawBody;
  final Object? body;
  final String? remoteAddress;

  ApiSessionAuth? auth;

  ApiSessionAuth get requireAuth {
    final value = auth;
    if (value == null) throw ApiError.unauthorized();
    return value;
  }

  String? header(String name) => headers[name.toLowerCase()];

  Map<String, Object?> requireObjectBody() {
    final value = body;
    if (value is Map<String, Object?>) return value;
    if (value is Map) return Map<String, Object?>.from(value);
    throw ApiError.badRequest('يجب أن يكون الطلب كائناً JSON');
  }

  String requireString(Map<String, Object?> source, String key) {
    final value = source[key];
    if (value is String && value.trim().isNotEmpty) return value;
    throw ApiError.badRequest('الحقل "$key" مطلوب');
  }

  String? optionalString(Map<String, Object?> source, String key) {
    final value = source[key];
    return value is String && value.trim().isNotEmpty ? value : null;
  }
}

/// سطر سجل وصول واحد. لا يحوي أي جسم أو ترويسة أو سرّ.
class ApiAccessLog {
  const ApiAccessLog({
    required this.requestId,
    required this.method,
    required this.path,
    required this.status,
    required this.durationMs,
    this.deviceId,
    this.errorType,
  });

  final String requestId;
  final String method;
  final String path;
  final int status;
  final int durationMs;
  final String? deviceId;

  /// نوع الخطأ فقط، لا رسالته (قد تحوي بيانات).
  final String? errorType;

  @override
  String toString() {
    final device = deviceId == null ? '' : ' device=$deviceId';
    final error = errorType == null ? '' : ' error=$errorType';
    return '$method $path -> $status ${durationMs}ms req=$requestId$device$error';
  }
}

/// خادم MILANO المركزي (الأساس): HTTP محلي + مصادقة جلسات + صلاحيات +
/// تكرار آمن + تدقيق + تحديد معدل. لا يعرض مفاتيح ولا كلمات مرور.
class MilanoApiServer {
  MilanoApiServer({
    required Database db,
    required PortalAuthenticator portalAuthenticator,
    Clock? clock,
    Random? random,
    InternetAddress? bindAddress,
    int port = 0,
    this.maxBodyBytes = 1 << 20,
    RateLimiter? loginLimiter,
    RateLimiter? apiLimiter,
    List<ApiRoute> extraRoutes = const [],
    this.securityContext,
    this.accessLogger,
    this.roleController,
  })  : _db = db,
        _clock = clock ?? systemClock,
        _random = random ?? Random.secure(),
        _bindAddress = bindAddress ?? InternetAddress.loopbackIPv4,
        _port = port,
        _auth = AuthService(db,
            portal: portalAuthenticator, clock: clock, random: random),
        _audit = AuditLog(db, clock: clock),
        _idempotency = IdempotencyStore(db, clock: clock),
        _loginLimiter = loginLimiter ??
            RateLimiter(
                capacity: 5,
                perWindow: const Duration(minutes: 1),
                clock: clock),
        _apiLimiter = apiLimiter ??
            RateLimiter(
                capacity: 120,
                perWindow: const Duration(minutes: 1),
                clock: clock) {
    _services = ApiServices(
      auth: _auth,
      audit: _audit,
      idempotency: _idempotency,
      db: _db,
      clock: _clock,
    );
    _routes = [..._defaultRoutes(), ...extraRoutes];
  }

  static const int apiVersion = 1;

  final Database _db;
  final Clock _clock;
  final Random _random;
  final InternetAddress _bindAddress;
  final int _port;
  final AuthService _auth;
  final AuditLog _audit;
  final IdempotencyStore _idempotency;
  final RateLimiter _loginLimiter;
  final RateLimiter _apiLimiter;
  final int maxBodyBytes;

  /// عند تمريره يستمع الخادم بـTLS فقط؛ لا يوجد رجوع إلى HTTP عادي.
  final SecurityContext? securityContext;

  final void Function(ApiAccessLog entry)? accessLogger;

  /// حارس الدور عند تشغيل السيرفر كحاسبة رئيسية/احتياطية (CS7).
  /// عند غيابه لا تُفرض بوابة الدور (الاختبارات والاستعمال المحلي المفرد).
  final ServerRoleController? roleController;

  late final ApiServices _services;
  late final List<ApiRoute> _routes;

  HttpServer? _server;
  StreamSubscription<HttpRequest>? _subscription;

  AuthService get auth => _auth;
  AuditLog get audit => _audit;
  bool get isRunning => _server != null;
  bool get isSecure => securityContext != null;
  int get port => _server?.port ?? 0;

  Uri get baseUri {
    final server = _server;
    if (server == null) throw StateError('الخادم غير مشغّل');
    return Uri(
        scheme: isSecure ? 'https' : 'http',
        host: server.address.address,
        port: server.port);
  }

  Future<void> start() async {
    if (_server != null) throw StateError('الخادم مشغّل مسبقاً');
    final context = securityContext;
    _server = context == null
        ? await HttpServer.bind(_bindAddress, _port)
        : await HttpServer.bindSecure(_bindAddress, _port, context);
    _subscription = _server!.listen(_handleRequest);
  }

  Future<void> close({bool force = true}) async {
    await _subscription?.cancel();
    _subscription = null;
    await _server?.close(force: force);
    _server = null;
  }

  // ---------- التوجيه ----------

  List<ApiRoute> _defaultRoutes() => [
        ApiRoute(
          method: 'GET',
          path: '/api/v1/health',
          auth: false,
          rateLimit: ApiRateLimit.none,
          handler: (ctx) async => ApiResult(200, {
            'status': 'ok',
            'apiVersion': apiVersion,
            'appVersion': appVersion,
            'time': isoStamp(ctx.services.clock()),
          }),
        ),
        ApiRoute(
          method: 'POST',
          path: '/api/v1/auth/login',
          auth: false,
          rateLimit: ApiRateLimit.login,
          handler: _login,
        ),
        ApiRoute(
          method: 'POST',
          path: '/api/v1/auth/pair',
          auth: false,
          rateLimit: ApiRateLimit.login,
          handler: _pair,
        ),
        ApiRoute(
          method: 'POST',
          path: '/api/v1/auth/renew',
          auth: false,
          rateLimit: ApiRateLimit.login,
          handler: _renew,
        ),
        ApiRoute(
          method: 'POST',
          path: '/api/v1/auth/logout',
          handler: (ctx) async {
            await ctx.services.auth.logout(ctx.requireAuth);
            return ApiResult(200, {'ok': true});
          },
        ),
        ApiRoute(
          method: 'GET',
          path: '/api/v1/auth/session',
          handler: (ctx) async => ApiResult(200, _sessionData(ctx.requireAuth)),
        ),
        ApiRoute(
          method: 'GET',
          path: '/api/v1/server/status',
          permission: Permission.serverAdmin,
          handler: _serverStatus,
        ),
        ApiRoute(
          method: 'POST',
          path: '/api/v1/devices/pairing-code',
          permission: Permission.serverAdmin,
          handler: _createPairingCode,
        ),
        ApiRoute(
          method: 'GET',
          path: '/api/v1/devices',
          permission: Permission.serverAdmin,
          handler: (ctx) async {
            final devices = await ctx.services.auth.listDevices();
            return ApiResult(200, {
              'items': [for (final d in devices) d.toJson()],
            });
          },
        ),
        ApiRoute(
          method: 'POST',
          path: '/api/v1/devices/:id/revoke',
          permission: Permission.serverAdmin,
          idempotent: true,
          handler: _revokeDevice,
        ),
        ApiRoute(
          method: 'GET',
          path: '/api/v1/audit',
          permission: Permission.serverAdmin,
          handler: _auditPage,
        ),
        if (roleController != null) ..._roleRoutes(),
      ];

  /// مسارات الدور لا تُحجب ببوابة الدور نفسها (وإلا تعذّر التحويل أو إلغاؤه).
  static bool _roleExemptPath(String path) =>
      path == '/api/v1/health' ||
      path.startsWith('/api/v1/auth/') ||
      path.startsWith('/api/v1/server/') ||
      path.startsWith('/api/v1/backups');

  List<ApiRoute> _roleRoutes() {
    final controller = roleController!;
    return [
      ApiRoute(
        method: 'GET',
        path: '/api/v1/server/role',
        permission: Permission.serverAdmin,
        handler: (ctx) async => ApiResult(200, (await controller.read()).toJson()),
      ),
      ApiRoute(
        method: 'POST',
        path: '/api/v1/server/handover',
        permission: Permission.serverAdmin,
        handler: (ctx) async {
          final body = ctx.body == null
              ? <String, Object?>{}
              : ctx.requireObjectBody();
          try {
            final result = await controller.fenceForHandover(
                reason: ctx.optionalString(body, 'reason') ?? 'تحويل يدوي');
            return ApiResult(200, {
              'state': result.state.toJson(),
              'token': result.token,
            });
          } on WriteFencedException catch (error) {
            throw ApiError(409, 'write_fenced', error.message);
          }
        },
      ),
      ApiRoute(
        method: 'POST',
        path: '/api/v1/server/promote',
        permission: Permission.serverAdmin,
        handler: (ctx) async {
          final body = ctx.requireObjectBody();
          try {
            final state = await controller.promote(
                token: ctx.requireString(body, 'token'));
            return ApiResult(200, state.toJson());
          } on InvalidHandoverToken catch (error) {
            throw ApiError(409, 'invalid_handover_token', error.message);
          }
        },
      ),
      ApiRoute(
        method: 'POST',
        path: '/api/v1/server/demote',
        permission: Permission.serverAdmin,
        handler: (ctx) async {
          final body = ctx.body == null
              ? <String, Object?>{}
              : ctx.requireObjectBody();
          try {
            final state = await controller.demoteToBackup(
                reason: ctx.optionalString(body, 'reason') ?? 'إعلان احتياطي');
            return ApiResult(200, state.toJson());
          } on WriteFencedException catch (error) {
            throw ApiError(409, 'write_fenced', error.message);
          }
        },
      ),
      ApiRoute(
        method: 'POST',
        path: '/api/v1/server/handover/cancel',
        permission: Permission.serverAdmin,
        handler: (ctx) async {
          final body = ctx.requireObjectBody();
          final confirmed = body['confirmedStandbyNotPromoted'];
          if (confirmed is! bool) {
            throw ApiError.badRequest(
                'الحقل "confirmedStandbyNotPromoted" مطلوب true/false');
          }
          try {
            final state = await controller.cancelHandover(
              token: ctx.requireString(body, 'token'),
              reason: ctx.optionalString(body, 'reason') ?? 'إلغاء التحويل',
              confirmedStandbyNotPromoted: confirmed,
            );
            return ApiResult(200, state.toJson());
          } on WriteFencedException catch (error) {
            throw ApiError(409, 'write_fenced', error.message);
          } on InvalidHandoverToken catch (error) {
            throw ApiError(409, 'invalid_handover_token', error.message);
          } on StateError catch (error) {
            throw ApiError(409, 'operation_rejected', '${error.message}');
          }
        },
      ),
    ];
  }

  Future<ApiResult> _login(ApiRequestContext ctx) async {
    final body = ctx.requireObjectBody();
    final issued = await ctx.services.auth.loginWithPortal(
      username: ctx.requireString(body, 'username'),
      password: ctx.requireString(body, 'password'),
      deviceName: ctx.optionalString(body, 'deviceName') ?? 'جهاز',
      platform: ctx.optionalString(body, 'platform') ?? 'unknown',
      deviceId: ctx.optionalString(body, 'deviceId'),
    );
    return ApiResult(200, {
      'token': issued.token,
      ..._sessionData(issued.auth),
    });
  }

  Future<ApiResult> _pair(ApiRequestContext ctx) async {
    final body = ctx.requireObjectBody();
    final issued = await ctx.services.auth.pairDevice(
      code: ctx.requireString(body, 'code'),
      deviceName: ctx.optionalString(body, 'deviceName') ?? 'جهاز',
      platform: ctx.optionalString(body, 'platform') ?? 'unknown',
    );
    return ApiResult(200, {
      'token': issued.token,
      if (issued.deviceSecret != null) 'deviceSecret': issued.deviceSecret,
      ..._sessionData(issued.auth),
    });
  }

  Future<ApiResult> _renew(ApiRequestContext ctx) async {
    final body = ctx.requireObjectBody();
    final issued = await ctx.services.auth.renewSession(
      deviceId: ctx.requireString(body, 'deviceId'),
      deviceSecret: ctx.requireString(body, 'deviceSecret'),
    );
    return ApiResult(200, {
      'token': issued.token,
      ..._sessionData(issued.auth),
    });
  }

  Map<String, Object?> _sessionData(ApiSessionAuth auth) => {
        'device': {
          'id': auth.deviceId,
          'name': auth.deviceName,
        },
        if (auth.agent != null) 'agent': auth.agent!.toJson(),
        'role': auth.role.wireName,
        'permissions': auth.permissions.toList()..sort(),
        'expiresAt': isoStamp(auth.expiresAt),
      };

  Future<ApiResult> _serverStatus(ApiRequestContext ctx) async {
    final schema = await ctx.services.db.rawQuery('PRAGMA user_version');
    final devices = await ctx.services.auth.listDevices();
    final identity = await ctx.services.auth.savedIdentity();
    return ApiResult(200, {
      'appVersion': appVersion,
      'apiVersion': apiVersion,
      'schemaVersion': (schema.first['user_version'] as num?)?.toInt() ?? 0,
      'devices': devices.length,
      'activeDevices': devices.where((d) => d.status == 'active').length,
      'activeSessions': await ctx.services.auth.activeSessionCount(),
      if (identity != null) 'agent': identity.toJson(),
      'time': isoStamp(ctx.services.clock()),
    });
  }

  Future<ApiResult> _createPairingCode(ApiRequestContext ctx) async {
    final body =
        ctx.body == null ? <String, Object?>{} : ctx.requireObjectBody();
    final role =
        ApiRole.tryParse(ctx.optionalString(body, 'role')) ?? ApiRole.employee;
    final issued = await ctx.services.auth
        .createPairingCode(role: role, by: ctx.requireAuth);
    return ApiResult(200, {
      'code': issued.code,
      'role': issued.role.wireName,
      'expiresAt': isoStamp(issued.expiresAt),
    });
  }

  /// من نفّذ كل كتابة ناجحة: الجهاز والمسار ومعرّف العملية، بلا جسم الطلب.
  /// فشل التدقيق لا يقلب نتيجة عملية اعتُمدت فعلاً.
  Future<void> _auditWrite(ApiRequestContext ctx, ApiResult result) async {
    final auth = ctx.auth;
    if (auth == null || ctx.method == 'GET' || result.status >= 300) return;
    final data = result.data;
    try {
      await _audit.append(
        action: 'api.write',
        outcome: 'success',
        actor: auth.deviceId,
        sessionId: auth.sessionId,
        resource: '${ctx.method} ${ctx.path}',
        detail: {
          if (data is Map && data['operationId'] != null)
            'operationId': data['operationId'],
        },
        requestId: ctx.requestId,
      );
    } catch (_) {}
  }

  Future<ApiResult> _revokeDevice(ApiRequestContext ctx) async {
    final id = ctx.pathParams['id'] ?? '';
    final changed =
        await ctx.services.auth.revokeDevice(id, by: ctx.requireAuth);
    return ApiResult(200, {'deviceId': id, 'revoked': changed});
  }

  Future<ApiResult> _auditPage(ApiRequestContext ctx) async {
    final offset = int.tryParse(ctx.query['offset'] ?? '') ?? 0;
    final limit = (int.tryParse(ctx.query['limit'] ?? '') ?? 50).clamp(1, 100);
    final page = await ctx.services.audit
        .page(offset: offset < 0 ? 0 : offset, limit: limit);
    final names = {
      for (final d in await ctx.services.auth.listDevices())
        d.deviceId: d.name
    };
    return ApiResult(200, {
      'items': [
        for (final e in page.items)
          {
            ...e.toJson(),
            if (names[e.actor] != null) 'actorName': names[e.actor],
          }
      ],
      'total': page.total,
      'offset': offset,
      'limit': limit,
    });
  }

  // ---------- المعالجة ----------

  Future<void> _handleRequest(HttpRequest request) async {
    final requestId = ApiTokens.newId('req', _random);
    final watch = Stopwatch()..start();
    String? deviceId;

    Future<void> respond(
      int status,
      Map<String, Object?> body, {
      String? errorCode,
      Duration? retryAfter,
    }) async {
      watch.stop();
      try {
        accessLogger?.call(ApiAccessLog(
          requestId: requestId,
          method: request.method,
          path: request.uri.path,
          status: status,
          durationMs: watch.elapsedMilliseconds,
          deviceId: deviceId,
          errorType: errorCode,
        ));
      } catch (_) {}
      await _writeJson(request.response, status, body, requestId,
          retryAfter: retryAfter);
    }

    try {
      final rawBody = await _readBody(request);
      final match = _match(request.method, request.uri.path);
      if (match == null) throw ApiError.notFound();

      final headers = <String, String>{};
      request.headers.forEach((name, values) {
        headers[name.toLowerCase()] = values.join(',');
      });

      final ctx = ApiRequestContext(
        services: _services,
        requestId: requestId,
        method: request.method,
        path: request.uri.path,
        pathParams: match.params,
        query: request.uri.queryParameters,
        headers: headers,
        rawBody: rawBody,
        body: _decodeJson(rawBody),
        remoteAddress: request.connectionInfo?.remoteAddress.address,
      );

      final route = match.route;

      if (route.rateLimit == ApiRateLimit.login) {
        final key = 'ip:${ctx.remoteAddress ?? 'unknown'}';
        final wait = _loginLimiter.tryAcquire(key);
        if (wait != null) {
          throw ApiError.rateLimited(_loginLimiter.retryAfter(key));
        }
      }

      if (route.auth) {
        final header = ctx.header('authorization') ?? '';
        if (!header.toLowerCase().startsWith('bearer ')) {
          throw ApiError.unauthorized();
        }
        final auth = await _auth.authenticate(header.substring(7).trim());
        ctx.auth = auth;
        deviceId = auth.deviceId;

        if (route.rateLimit == ApiRateLimit.api) {
          final key = 'dev:${auth.deviceId}';
          final wait = _apiLimiter.tryAcquire(key);
          if (wait != null) {
            throw ApiError.rateLimited(_apiLimiter.retryAfter(key));
          }
        }

        final permission = route.permission;
        if (permission != null && !auth.can(permission)) {
          throw ApiError.forbidden();
        }
      }

      // بوابة الدور: الاحتياطي أو المُسيَّج لا يكتب إلا بعد تحويل مؤهّل.
      final role = roleController;
      if (role != null &&
          request.method != 'GET' &&
          !_roleExemptPath(route.path)) {
        try {
          await role.requireWritable();
        } on WriteFencedException catch (error) {
          throw ApiError(409, 'write_fenced', error.message);
        }
      }

      final result = route.idempotent
          ? await _runIdempotent(route, ctx)
          : await route.handler(ctx);
      await _auditWrite(ctx, result);
      await respond(result.status, {
        'data': result.data,
        'requestId': requestId,
        // وقت السيرفر الفعلي (UTC): ساعة الأجهزة المركزية تُضبط عليه.
        'serverTime': isoStamp(ctx.services.clock()),
      });
    } on ApiError catch (error) {
      await respond(
        error.status,
        {
          'error': {'code': error.code, 'message': error.message},
          'requestId': requestId,
        },
        errorCode: error.code,
        retryAfter: error.retryAfter,
      );
    } on ApiAuthException catch (error) {
      await respond(
        error.status,
        {
          'error': {'code': error.code, 'message': error.message},
          'requestId': requestId,
        },
        errorCode: error.code,
      );
    } on IdempotencyConflictException {
      await respond(
        409,
        {
          'error': {
            'code': 'idempotency_conflict',
            'message': 'مفتاح التكرار نفسه استُخدم سابقاً بطلب مختلف',
          },
          'requestId': requestId,
        },
        errorCode: 'idempotency_conflict',
      );
    } on IdempotencyInProgressException {
      await respond(
        409,
        {
          'error': {
            'code': 'idempotency_in_progress',
            'message': 'طلب مماثل قيد التنفيذ. أعد المحاولة بعد لحظات.',
          },
          'requestId': requestId,
        },
        errorCode: 'idempotency_in_progress',
        retryAfter: const Duration(seconds: 1),
      );
    } catch (error) {
      // لا تُعاد رسالة الخطأ الداخلية للعميل (قد تحوي بيانات).
      await respond(
        500,
        {
          'error': {
            'code': 'internal',
            'message': 'خطأ داخلي في السيرفر. راجع سجل السيرفر.',
          },
          'requestId': requestId,
        },
        errorCode: error.runtimeType.toString(),
      );
    }
  }

  Future<ApiResult> _runIdempotent(
      ApiRoute route, ApiRequestContext ctx) async {
    final auth = ctx.requireAuth;
    final key = (ctx.header('idempotency-key') ?? '').trim();
    if (key.isEmpty || key.length > 200) {
      throw ApiError.badRequest('ترويسة Idempotency-Key مطلوبة (حتى 200 حرف)');
    }
    final requestHash =
        await ApiTokens.hash('${ctx.method}\n${ctx.path}\n${ctx.rawBody}');
    final stored = await _idempotency.run(
      deviceId: auth.deviceId,
      key: key,
      endpoint: '${ctx.method} ${ctx.path}',
      requestHash: requestHash,
      action: () async {
        final result = await route.handler(ctx);
        return IdempotentResult(
          status: result.status,
          dataJson: jsonEncode(result.data),
          replayed: false,
        );
      },
    );
    return ApiResult(stored.status, jsonDecode(stored.dataJson));
  }

  Future<String> _readBody(HttpRequest request) async {
    final builder = BytesBuilder(copy: false);
    var tooLarge = false;
    await for (final chunk in request) {
      if (tooLarge) continue;
      if (builder.length + chunk.length > maxBodyBytes) {
        tooLarge = true;
        continue;
      }
      builder.add(chunk);
    }
    if (tooLarge) throw ApiError.payloadTooLarge();
    final bytes = builder.takeBytes();
    if (bytes.isEmpty) return '';
    try {
      return utf8.decode(bytes);
    } on FormatException {
      throw ApiError.badRequest('الطلب ليس نص UTF-8 صالحاً');
    }
  }

  Object? _decodeJson(String raw) {
    if (raw.trim().isEmpty) return null;
    try {
      return jsonDecode(raw);
    } on FormatException {
      throw ApiError.badRequest('JSON غير صالح');
    }
  }

  Future<void> _writeJson(
    HttpResponse response,
    int status,
    Map<String, Object?> body,
    String requestId, {
    Duration? retryAfter,
  }) async {
    try {
      response.statusCode = status;
      response.headers.contentType =
          ContentType('application', 'json', charset: 'utf-8');
      response.headers.set('X-Api-Version', '$apiVersion');
      response.headers.set('X-Request-Id', requestId);
      response.headers.set('X-Content-Type-Options', 'nosniff');
      response.headers.set('Cache-Control', 'no-store');
      if (retryAfter != null) {
        response.headers
            .set('Retry-After', '${(retryAfter.inMilliseconds / 1000).ceil()}');
      }
      response.write(jsonEncode(body));
      await response.close();
    } catch (_) {
      // العميل أغلق الاتصال: لا شيء لإضافته.
    }
  }

  _RouteMatch? _match(String method, String path) {
    final segments = _segments(path);
    ApiRoute? pathOnly;
    Map<String, String>? pathOnlyParams;
    for (final route in _routes) {
      final params = _matchSegments(_segments(route.path), segments);
      if (params == null) continue;
      if (route.method == method) return _RouteMatch(route, params);
      pathOnly ??= route;
      pathOnlyParams ??= params;
    }
    if (pathOnly != null) throw ApiError.methodNotAllowed();
    return null;
  }

  static List<String> _segments(String path) =>
      path.split('/').where((s) => s.isNotEmpty).toList();

  static Map<String, String>? _matchSegments(
      List<String> pattern, List<String> actual) {
    if (pattern.length != actual.length) return null;
    final params = <String, String>{};
    for (var i = 0; i < pattern.length; i++) {
      final p = pattern[i];
      if (p.startsWith(':')) {
        params[p.substring(1)] = Uri.decodeComponent(actual[i]);
      } else if (p != actual[i]) {
        return null;
      }
    }
    return params;
  }
}

class _RouteMatch {
  const _RouteMatch(this.route, this.params);

  final ApiRoute route;
  final Map<String, String> params;
}
