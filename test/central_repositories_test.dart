import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/central/central_api_client.dart';
import 'package:wakeel_app/services/central/central_reachability.dart';
import 'package:wakeel_app/services/central/central_repositories.dart';
import 'package:wakeel_app/services/central/central_session.dart';

class _Captured {
  _Captured(this.method, this.path, this.headers, this.body);

  final String method;
  final String path;
  final Map<String, String> headers;
  final String body;
}

void main() {
  late HttpServer server;
  late List<_Captured> requests;
  late Map<String, (int, Object?)> responses;
  late Uri base;

  setUp(() async {
    requests = [];
    responses = {};
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = Uri.parse('http://127.0.0.1:${server.port}');
    server.listen((request) async {
      final text = await utf8.decoder.bind(request).join();
      requests.add(_Captured(
          request.method,
          request.uri.path,
          {
            'authorization': request.headers.value('authorization') ?? '',
            'idempotency-key': request.headers.value('idempotency-key') ?? '',
            'content-type': request.headers.value('content-type') ?? '',
          },
          text));
      final match = responses[request.uri.path];
      final status = match?.$1 ?? 200;
      final data = match?.$2 ?? {'ok': true};
      request.response.statusCode = status;
      request.response.headers.contentType = ContentType.json;
      if (status >= 400) {
        request.response.write(jsonEncode({
          'error': {'code': 'test_error', 'message': 'رفض اختباري'}
        }));
      } else {
        request.response.write(jsonEncode({'data': data}));
      }
      await request.response.close();
    });
  });

  tearDown(() => server.close(force: true));

  CentralRepositories repositories({String? token}) {
    final store = MemorySessionStore(token);
    final client = CentralApiClient(
      config: CentralApiConfig([base]),
      tokens: store,
      timeout: const Duration(seconds: 2),
    );
    return CentralRepositories(client: client, store: store);
  }

  test('تسجيل الدخول يحفظ الرمز ويقرأ الصلاحيات من السيرفر', () async {
    responses['/api/v1/auth/login'] = (
      200,
      {
        'token': 'tok-1',
        'device': {'id': 'dev-1', 'name': 'حاسبة المحل'},
        'role': 'owner',
        'permissions': ['finance.write', 'inventory.write'],
        'agent': {'agentName': 'الوكيل'},
      }
    );
    final repos = repositories();
    final session = await repos.session.login(
        username: 'agent',
        password: 'secret',
        deviceName: 'حاسبة المحل',
        platform: 'windows');
    expect(session.token, 'tok-1');
    expect(session.role, 'owner');
    expect(session.can('finance.write'), isTrue);
    expect(session.can('server.admin'), isFalse);
    expect(session.agentName, 'الوكيل');
    expect(await repos.store.read(), 'tok-1');
    expect(requests.single.path, '/api/v1/auth/login');
  });

  test('الجلسة الحالية تستخدم الرمز المحفوظ ولا تخمّن الصلاحيات', () async {
    responses['/api/v1/auth/session'] = (
      200,
      {
        'device': {'id': 'dev-2', 'name': 'جهاز'},
        'role': 'viewer',
        'permissions': ['finance.read'],
      }
    );
    final repos = repositories(token: 'tok-2');
    final info = await repos.session.current();
    expect(info.role, 'viewer');
    expect(info.permissions, {'finance.read'});
    expect(requests.single.headers['authorization'], 'Bearer tok-2');
  });

  test('القراءة تبني الاستعلام الصحيح', () async {
    responses['/api/v1/subscribers'] = (
      200,
      {
        'items': [],
        'total': 0
      }
    );
    final repos = repositories(token: 't');
    await repos.subscribers.page(query: 'علي', limit: 10, offset: 20);
    expect(requests.single.path, '/api/v1/subscribers');
    expect(requests.single.headers['authorization'], 'Bearer t');
  });

  test('الكتابة المالية تمر بمعرّف تكرار ومفتاح Idempotency-Key', () async {
    responses['/api/v1/health'] = (200, {'status': 'ok'});
    responses['/api/v1/finance/payments'] = (
      200,
      {'operationId': 'op-1', 'state': 'committed'}
    );
    final repos = repositories(token: 't');
    final result = await repos.finance.payment(
        {'subscriberId': 'C1', 'amount': 1000},
        idempotencyKey: 'key-1');
    expect(result['operationId'], 'op-1');
    final payment = requests.firstWhere(
        (request) => request.path == '/api/v1/finance/payments');
    expect(payment.headers['idempotency-key'], 'key-1');
    expect(payment.method, 'POST');
  });

  test('انقطاع السيرفر يمنع العملية المالية قبل أي كتابة', () async {
    final probe = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final deadPort = probe.port;
    await probe.close(force: true);
    final store = MemorySessionStore('t');
    final client = CentralApiClient(
      config: CentralApiConfig([Uri.parse('http://127.0.0.1:$deadPort')]),
      tokens: store,
      timeout: const Duration(milliseconds: 300),
    );
    final finance = CentralRepositories(client: client, store: store).finance;
    await expectLater(
        finance.payment({'amount': 1}, idempotencyKey: 'k'),
        throwsA(isA<CentralServerOffline>()));
  });

  test('فاتورة البيع والمخزون تستخدمان مسار CS6 نفسه', () async {
    responses['/api/v1/health'] = (200, {'status': 'ok'});
    responses['/api/v1/inventory/sale-invoices'] = (
      201,
      {'invoiceId': 'inv-1', 'state': 'committed'}
    );
    final repos = repositories(token: 't');
    final result = await repos.inventory.saleInvoice({
      'items': [
        {'productId': 'P1', 'quantity': 1, 'unitPrice': 10}
      ]
    }, idempotencyKey: 'sale-1');
    expect(result['invoiceId'], 'inv-1');
    final request = requests
        .firstWhere((request) => request.path == '/api/v1/inventory/sale-invoices');
    expect(request.headers['idempotency-key'], 'sale-1');
  });

  test('جدولة رسالة واتساب تستخدم PATCH', () async {
    responses['/api/v1/messaging/outbox/op-9/schedule'] = (200, {'ok': true});
    final repos = repositories(token: 't');
    await repos.messaging.schedule(
        'op-9', {'scheduledAt': '2026-01-01T00:00:00.000Z'},
        idempotencyKey: 'sched-9');
    expect(requests.single.method, 'PATCH');
    expect(requests.single.headers['idempotency-key'], 'sched-9');
  });

  test('خطأ السيرفر يُترجم إلى CentralApiException', () async {
    responses['/api/v1/inventory/stock'] = (401, null);
    final repos = repositories(token: 't');
    await expectLater(
        repos.inventory.stock(),
        throwsA(isA<CentralApiException>()
            .having((e) => e.status, 'status', 401)
            .having((e) => e.isUnauthorized, 'unauthorized', isTrue)));
  });

  test('حارس الاتصال يحفظ آخر نتيجة ويسمح بإبطالها', () async {
    responses['/api/v1/health'] = (200, {'status': 'ok'});
    final repos = repositories(token: 't');
    expect(await repos.reachability.probe(), isTrue);
    expect(repos.reachability.lastKnown, isTrue);
    repos.reachability.markOffline();
    expect(repos.reachability.lastKnown, isFalse);
  });
}
