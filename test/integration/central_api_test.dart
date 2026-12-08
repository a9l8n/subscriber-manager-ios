@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/db/migration_catalog.dart';
import 'package:wakeel_app/server/agent_identity.dart';
import 'package:wakeel_app/server/api_server.dart';
import 'package:wakeel_app/server/permissions.dart';

import '../support/relational_env.dart';

class _FakePortal implements PortalAuthenticator {
  final Map<String, String> users = {'agent': 'portal-pass'};
  AgentIdentity identity = const AgentIdentity(
    portalAccountId: 'P-100',
    agentName: 'مكتب الوكيل الحقيقي',
    partnerId: '42',
  );
  bool offline = false;
  int calls = 0;

  @override
  Future<AgentIdentity> authenticate({
    required String username,
    required String password,
  }) async {
    calls++;
    if (offline) throw StateError('network down');
    if (users[username] != password) {
      throw const PortalAuthException('اسم المستخدم أو كلمة المرور غير صحيحة');
    }
    return identity;
  }
}

class _Res {
  _Res(this.status, this.text, this.headers);

  final int status;
  final String text;
  final HttpHeaders headers;

  Map<String, dynamic> get json => jsonDecode(text) as Map<String, dynamic>;
  Map<String, dynamic>? get data => json['data'] as Map<String, dynamic>?;
  Map<String, dynamic>? get error => json['error'] as Map<String, dynamic>?;
}

class _Client {
  _Client(this.base);

  final Uri base;
  final HttpClient _http = HttpClient();

  Future<_Res> send(
    String method,
    String path, {
    Object? body,
    String? rawBody,
    Map<String, String> headers = const {},
  }) async {
    final request = await _http.openUrl(method, base.resolve(path));
    headers.forEach(request.headers.set);
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
    } else if (rawBody != null) {
      request.write(rawBody);
    }
    final response = await request.close();
    final text = await utf8.decoder.bind(response).join();
    return _Res(response.statusCode, text, response.headers);
  }

  Future<_Res> get(String path, {String? token}) => send('GET', path,
      headers: {if (token != null) 'authorization': 'Bearer $token'});

  Future<_Res> post(String path,
          {Object? body,
          String? token,
          String? idempotencyKey,
          Map<String, String> headers = const {}}) =>
      send('POST', path, body: body, headers: {
        if (token != null) 'authorization': 'Bearer $token',
        if (idempotencyKey != null) 'idempotency-key': idempotencyKey,
        ...headers,
      });

  void close() => _http.close(force: true);
}

void main() {
  late RelationalEnv env;
  late MilanoApiServer server;
  late _FakePortal portal;
  late _Client client;
  late DateTime now;
  late List<ApiAccessLog> accessLogs;
  late int counterHits;

  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
    now = DateTime.utc(2026, 1, 1, 12);
    accessLogs = [];
    counterHits = 0;
    portal = _FakePortal();
    server = MilanoApiServer(
      db: env.db,
      portalAuthenticator: portal,
      clock: () => now,
      random: Random(7),
      accessLogger: accessLogs.add,
      extraRoutes: [
        ApiRoute(
          method: 'POST',
          path: '/api/v1/test/counter',
          idempotent: true,
          handler: (ctx) async {
            counterHits++;
            await Future<void>.delayed(const Duration(milliseconds: 250));
            return ApiResult(200, {'hits': counterHits});
          },
        ),
      ],
    );
    await server.start();
    client = _Client(server.baseUri);
  });

  tearDown(() async {
    client.close();
    await server.close();
    await env.tearDown();
  });

  Future<_Res> login({
    String username = 'agent',
    String password = 'portal-pass',
    String deviceName = 'حاسبة المحل',
    String platform = 'windows',
  }) =>
      client.post('/api/v1/auth/login', body: {
        'username': username,
        'password': password,
        'deviceName': deviceName,
        'platform': platform,
      });

  Future<Map<String, dynamic>> loginOk() async {
    final res = await login();
    expect(res.status, 200, reason: res.text);
    return res.data!;
  }

  Future<int> count(String table) async {
    final rows = await env.db.rawQuery('SELECT COUNT(*) AS n FROM $table');
    return (rows.first['n'] as num).toInt();
  }

  group('الدخول وهوية الوكيل', () {
    test('دخول ناجح يعيد رمزاً واسم الوكيل الحقيقي ودور المالك', () async {
      final data = await loginOk();
      expect(data['token'], startsWith('mil_'));
      expect((data['agent'] as Map)['agentName'], 'مكتب الوكيل الحقيقي');
      expect(data['role'], 'owner');
      expect((data['permissions'] as List), contains(Permission.serverAdmin));
      expect((data['device'] as Map)['name'], 'حاسبة المحل');

      final session =
          await client.get('/api/v1/auth/session', token: data['token']);
      expect(session.status, 200);
      expect((session.data!['agent'] as Map)['agentName'],
          'مكتب الوكيل الحقيقي');
    });

    test('كلمة المرور الخاطئة ترفض ولا تنشئ جلسة ولا تُسجَّل', () async {
      final res = await login(password: 'wrong-password');
      expect(res.status, 401);
      expect(res.error!['code'], 'invalid_credentials');
      expect(await count('api_sessions'), 0);

      final rows = await env.db.query('api_audit_log');
      expect(rows, isNotEmpty);
      final all = jsonEncode(rows);
      expect(all, isNot(contains('wrong-password')));
      expect(all, isNot(contains('portal-pass')));
    });

    test('الحقول الناقصة ترفض بـ400', () async {
      final res = await client.post('/api/v1/auth/login', body: {
        'username': 'agent',
      });
      expect(res.status, 400);
      expect(res.error!['code'], 'bad_request');
    });

    test('اسم وكيل ناقص من البوابة لا يُخترع له اسم', () async {
      portal.identity = const AgentIdentity(
          portalAccountId: 'P-100', agentName: '   ');
      final res = await login();
      expect(res.status, 401);
      expect(res.error!['code'], 'identity_incomplete');
      expect(await count('api_sessions'), 0);
    });

    test('انقطاع البوابة يعيد 503 برسالة واضحة بلا تفاصيل داخلية', () async {
      portal.offline = true;
      final res = await login();
      expect(res.status, 503);
      expect(res.error!['code'], 'portal_unavailable');
      expect(res.text, isNot(contains('network down')));
    });

    test('الهوية الموثوقة تبقى محفوظة وتُعرض لجهاز مقترن بلا بوابة', () async {
      final owner = await loginOk();
      final code = await client.post('/api/v1/devices/pairing-code',
          token: owner['token'], body: {'role': 'employee'});
      final paired = await client.post('/api/v1/auth/pair',
          body: {'code': code.data!['code'], 'deviceName': 'iPhone'});
      expect(paired.status, 200);

      final session = await client.get('/api/v1/auth/session',
          token: paired.data!['token']);
      expect((session.data!['agent'] as Map)['agentName'],
          'مكتب الوكيل الحقيقي');
    });
  });

  group('الجلسات', () {
    test('بلا رمز أو برمز غير صالح = 401', () async {
      expect((await client.get('/api/v1/auth/session')).status, 401);
      final bad =
          await client.get('/api/v1/auth/session', token: 'mil_not-a-session');
      expect(bad.status, 401);
      expect(bad.error!['code'], 'invalid_token');
    });

    test('الجلسة المنتهية ترفض', () async {
      final data = await loginOk();
      now = now.add(const Duration(hours: 13));
      final res = await client.get('/api/v1/auth/session', token: data['token']);
      expect(res.status, 401);
      expect(res.error!['code'], 'session_expired');
    });

    test('تسجيل الخروج يلغي الجلسة', () async {
      final data = await loginOk();
      final out = await client.post('/api/v1/auth/logout', token: data['token']);
      expect(out.status, 200);
      final res = await client.get('/api/v1/auth/session', token: data['token']);
      expect(res.status, 401);
      expect(res.error!['code'], 'session_revoked');
    });

    test('إلغاء الجهاز يلغي جلساته فوراً', () async {
      final owner = await loginOk();
      final code = await client.post('/api/v1/devices/pairing-code',
          token: owner['token'], body: {'role': 'employee'});
      final paired = await client.post('/api/v1/auth/pair',
          body: {'code': code.data!['code'], 'deviceName': 'Android'});
      final deviceId = (paired.data!['device'] as Map)['id'] as String;

      final revoke = await client.post('/api/v1/devices/$deviceId/revoke',
          token: owner['token'], idempotencyKey: 'revoke-1');
      expect(revoke.status, 200);
      expect(revoke.data!['revoked'], true);

      final res = await client.get('/api/v1/auth/session',
          token: paired.data!['token']);
      expect(res.status, 401);
      expect(res.error!['code'], 'device_revoked');
    });

    test('دخولان متزامنان ينشئان جلستين مختلفتين', () async {
      final results = await Future.wait([login(), login()]);
      final tokens = results.map((r) => r.data!['token']).toSet();
      expect(tokens.length, 2);
      expect(await count('api_sessions'), 2);
    });
  });

  group('الاقتران والصلاحيات', () {
    test('رمز اقتران أحادي الاستخدام', () async {
      final owner = await loginOk();
      final code = await client.post('/api/v1/devices/pairing-code',
          token: owner['token'], body: {'role': 'viewer'});
      expect(code.status, 200);
      final first = await client.post('/api/v1/auth/pair',
          body: {'code': code.data!['code'], 'deviceName': 'A'});
      expect(first.status, 200);
      final second = await client.post('/api/v1/auth/pair',
          body: {'code': code.data!['code'], 'deviceName': 'B'});
      expect(second.status, 401);
      expect(second.error!['code'], 'invalid_pairing_code');
    });

    test('رمز الاقتران ينتهي بانتهاء صلاحيته', () async {
      final owner = await loginOk();
      final code = await client.post('/api/v1/devices/pairing-code',
          token: owner['token'], body: {'role': 'employee'});
      now = now.add(const Duration(minutes: 11));
      final res = await client.post('/api/v1/auth/pair',
          body: {'code': code.data!['code'], 'deviceName': 'A'});
      expect(res.status, 401);
    });

    test('لا يمكن اقتران دور المالك', () async {
      final owner = await loginOk();
      final res = await client.post('/api/v1/devices/pairing-code',
          token: owner['token'], body: {'role': 'owner'});
      expect(res.status, 403);
      expect(res.error!['code'], 'forbidden');
    });

    test('الموظف لا يدير الأجهزة ولا السجل لكنه يرى جلسته', () async {
      final owner = await loginOk();
      final code = await client.post('/api/v1/devices/pairing-code',
          token: owner['token'], body: {'role': 'employee'});
      final paired = await client.post('/api/v1/auth/pair',
          body: {'code': code.data!['code'], 'deviceName': 'Employee'});
      final token = paired.data!['token'];

      expect((await client.get('/api/v1/devices', token: token)).status, 403);
      expect((await client.get('/api/v1/audit', token: token)).status, 403);
      expect(
        (await client.post('/api/v1/devices/pairing-code',
                token: token, body: {'role': 'viewer'}))
            .status,
        403,
      );
      expect((await client.get('/api/v1/auth/session', token: token)).status,
          200);
    });

    test('المشاهد لا يملك أي كتابة', () async {
      final owner = await loginOk();
      final code = await client.post('/api/v1/devices/pairing-code',
          token: owner['token'], body: {'role': 'viewer'});
      final paired = await client.post('/api/v1/auth/pair',
          body: {'code': code.data!['code'], 'deviceName': 'Viewer'});
      final token = paired.data!['token'];
      final devices = await client.get('/api/v1/devices', token: token);
      expect(devices.status, 403);
    });

    test('قائمة الأجهزة تعرض الحالة والدور', () async {
      final owner = await loginOk();
      final res = await client.get('/api/v1/devices', token: owner['token']);
      expect(res.status, 200);
      final items = res.data!['items'] as List;
      expect(items, hasLength(1));
      expect((items.first as Map)['role'], 'owner');
      expect((items.first as Map)['status'], 'active');
    });
  });

  group('مفاتيح التكرار', () {
    test('إعادة الطلب نفسه تعيد الرد المحفوظ بلا تنفيذ ثانٍ', () async {
      final owner = await loginOk();
      final code = await client.post('/api/v1/devices/pairing-code',
          token: owner['token'], body: {'role': 'employee'});
      final paired = await client.post('/api/v1/auth/pair',
          body: {'code': code.data!['code'], 'deviceName': 'X'});
      final deviceId = (paired.data!['device'] as Map)['id'];

      final first = await client.post('/api/v1/devices/$deviceId/revoke',
          token: owner['token'], idempotencyKey: 'same-key');
      final again = await client.post('/api/v1/devices/$deviceId/revoke',
          token: owner['token'], idempotencyKey: 'same-key');
      expect(first.status, 200);
      expect(again.status, 200);
      expect(again.data, first.data);
    });

    test('مفتاح بلا ترويسة يرفض', () async {
      final owner = await loginOk();
      final res = await client.post('/api/v1/devices/whatever/revoke',
          token: owner['token']);
      expect(res.status, 400);
    });

    test('نفس المفتاح بحمولة مختلفة يرفض', () async {
      final owner = await loginOk();
      final first = await client.post('/api/v1/test/counter',
          token: owner['token'], idempotencyKey: 'k1', body: {'a': 1});
      expect(first.status, 200);
      final second = await client.post('/api/v1/test/counter',
          token: owner['token'], idempotencyKey: 'k1', body: {'a': 2});
      expect(second.status, 409);
      expect(second.error!['code'], 'idempotency_conflict');
      expect(counterHits, 1);
    });

    test('طلبان متزامنان بنفس المفتاح ينفذان مرة واحدة', () async {
      final owner = await loginOk();
      final results = await Future.wait([
        client.post('/api/v1/test/counter',
            token: owner['token'], idempotencyKey: 'race', body: {'a': 1}),
        client.post('/api/v1/test/counter',
            token: owner['token'], idempotencyKey: 'race', body: {'a': 1}),
      ]);
      expect(counterHits, 1);
      final statuses = results.map((r) => r.status).toList()..sort();
      expect(statuses, [200, 409]);
      // إعادة المحاولة بعد اكتمال الأولى تعيد الرد المحفوظ.
      final retry = await client.post('/api/v1/test/counter',
          token: owner['token'], idempotencyKey: 'race', body: {'a': 1});
      expect(retry.status, 200);
      expect(counterHits, 1);
    });

    test('مفاتيح مختلفة تنفذ مرتين', () async {
      final owner = await loginOk();
      await client.post('/api/v1/test/counter',
          token: owner['token'], idempotencyKey: 'a', body: {'n': 1});
      await client.post('/api/v1/test/counter',
          token: owner['token'], idempotencyKey: 'b', body: {'n': 1});
      expect(counterHits, 2);
    });
  });

  group('التدقيق', () {
    test('يسجل الدخول والاقتران والإلغاء بلا أسرار', () async {
      final owner = await loginOk();
      final code = await client.post('/api/v1/devices/pairing-code',
          token: owner['token'], body: {'role': 'employee'});
      final paired = await client.post('/api/v1/auth/pair',
          body: {'code': code.data!['code'], 'deviceName': 'Y'});
      final deviceId = (paired.data!['device'] as Map)['id'];
      await client.post('/api/v1/devices/$deviceId/revoke',
          token: owner['token'], idempotencyKey: 'rev-x');

      final page = await client.get('/api/v1/audit?limit=100',
          token: owner['token']);
      expect(page.status, 200);
      final items = page.data!['items'] as List;
      final actions = items.map((e) => (e as Map)['action']).toSet();
      expect(actions, containsAll([
        'auth.login',
        'device.pairing_code',
        'auth.pair',
        'device.revoke',
      ]));
      final raw = jsonEncode(items);
      expect(raw, isNot(contains('portal-pass')));
      expect(raw, isNot(contains('mil_')));
      expect(raw, isNot(contains(code.data!['code'])));
    });

    test('فشل الدخول يُسجَّل كرفض دون كلمة المرور', () async {
      await login(password: 'nope');
      final rows = await env.db.query('api_audit_log',
          where: 'action = ?', whereArgs: ['auth.login']);
      expect(rows, hasLength(1));
      expect(rows.first['outcome'], 'denied');
    });
  });

  group('حدود HTTP', () {
    test('الصحة متاحة بلا مصادقة وبلا أسرار', () async {
      final res = await client.get('/api/v1/health');
      expect(res.status, 200);
      expect(res.data!['status'], 'ok');
      expect(res.data!['apiVersion'], 1);
      expect(res.headers.value('x-api-version'), '1');
      expect(res.text, isNot(contains('token')));
      expect(res.text, isNot(contains('.db')));
    });

    test('مسار مجهول 404 وطريقة خاطئة 405', () async {
      expect((await client.get('/api/v1/nope')).status, 404);
      expect((await client.get('/api/v1/auth/login')).status, 405);
    });

    test('JSON غير صالح 400', () async {
      final empty = await client.send('POST', '/api/v1/auth/login',
          headers: {'content-type': 'application/json'});
      // جسم فارغ = 400 لأن الحقول مطلوبة.
      expect(empty.status, 400);

      final res = await client.send('POST', '/api/v1/auth/login',
          rawBody: '{not json', headers: {'content-type': 'application/json'});
      expect(res.status, 400);
      expect(res.error!['code'], 'bad_request');
    });

    test('حجم الطلب الكبير يرفض 413', () async {
      final small = MilanoApiServer(
        db: env.db,
        portalAuthenticator: portal,
        clock: () => now,
        random: Random(3),
        maxBodyBytes: 64,
      );
      await small.start();
      final c = _Client(small.baseUri);
      try {
        final res = await c.post('/api/v1/auth/login', body: {
          'username': 'a' * 100,
          'password': 'p',
        });
        expect(res.status, 413);
      } finally {
        c.close();
        await small.close();
      }
    });

    test('تحديد معدل الدخول يعمل ويتجدد', () async {
      for (var i = 0; i < 5; i++) {
        expect((await login(password: 'bad')).status, 401);
      }
      final limited = await login(password: 'bad');
      expect(limited.status, 429);
      expect(limited.headers.value('retry-after'), isNotNull);

      now = now.add(const Duration(minutes: 1));
      expect((await login(password: 'bad')).status, 401);
    });

    test('سجل الوصول لا يحوي أجساماً ولا ترويسات ولا أسرار', () async {
      await login();
      expect(accessLogs, isNotEmpty);
      final text = accessLogs.join('\n');
      expect(text, isNot(contains('portal-pass')));
      expect(text, isNot(contains('authorization')));
      expect(text, isNot(contains('mil_')));
      expect(text, contains('/api/v1/auth/login'));
    });

    test('حالة السيرفر تتطلب صلاحية إدارة', () async {
      final owner = await loginOk();
      final res = await client.get('/api/v1/server/status', token: owner['token']);
      expect(res.status, 200);
      expect(res.data!['schemaVersion'], kMigrations.last.version);
      expect(res.data!['agent'], isNotNull);
    });
  });
}
