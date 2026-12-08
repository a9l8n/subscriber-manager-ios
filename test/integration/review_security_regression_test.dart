@Tags(['integration'])
library;

// اختبارات تراجع لعيوب أمنية كُشفت بمراجعة السيرفر المركزي وعميله.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/server/agent_identity.dart';
import 'package:wakeel_app/server/api_server.dart';
import 'package:wakeel_app/server/domain/domain_routes.dart';
import 'package:wakeel_app/server/idempotency.dart';
import 'package:wakeel_app/server/role_control.dart';
import 'package:wakeel_app/server/wa_dispatcher.dart';
import 'package:wakeel_app/server/wa_gateway.dart';
import 'package:wakeel_app/services/central/central_api_client.dart';
import 'package:wakeel_app/services/central/central_repositories.dart';
import 'package:wakeel_app/services/central/central_session.dart';
import 'package:wakeel_app/services/messaging/gateway_models.dart';

import '../support/relational_env.dart';

class _Portal implements PortalAuthenticator {
  String accountId = 'P-100';

  @override
  Future<AgentIdentity> authenticate({
    required String username,
    required String password,
  }) async =>
      AgentIdentity(portalAccountId: accountId, agentName: 'وكيل $accountId');
}

class _Gateway implements WaGateway {
  @override
  Future<WaGatewayAck> enqueue(OutgoingMessage message) async => WaGatewayAck(
      idempotencyKey: message.idempotencyKey,
      duplicate: false,
      status: 'scheduled');

  @override
  Future<WaGatewayPage> queryMessages({String? since, int limit = 200}) async =>
      const WaGatewayPage([], null);
}

String? _openssl() {
  for (final candidate in [
    'openssl',
    r'C:\Program Files\Git\usr\bin\openssl.exe',
    '/usr/bin/openssl',
  ]) {
    try {
      if (Process.runSync(candidate, ['version']).exitCode == 0) {
        return candidate;
      }
    } catch (_) {}
  }
  return null;
}

void main() {
  late RelationalEnv env;
  late MilanoApiServer server;
  late WaDispatcher dispatcher;
  late _Portal portal;
  late DateTime now;

  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
    now = DateTime.utc(2026, 1, 10, 12);
    portal = _Portal();
    dispatcher = WaDispatcher(
        db: env.db,
        clock: () => now,
        gateway: _Gateway(),
        interval: const Duration(hours: 1));
    server = MilanoApiServer(
      db: env.db,
      portalAuthenticator: portal,
      clock: () => now,
      random: Random(7),
      extraRoutes: centralDomainRoutes(env.db,
          clock: () => now, gateway: _Gateway(), dispatcher: dispatcher),
    );
    await server.start();
  });

  tearDown(() async {
    await dispatcher.stop();
    await server.close();
    await env.tearDown();
  });

  CentralRepositories repos(MemorySessionStore store) => CentralRepositories(
      client: CentralApiClient(
          config: CentralApiConfig([server.baseUri]), tokens: store),
      store: store);

  Future<CentralRepositories> owner() async {
    final value = repos(MemorySessionStore());
    await value.session
        .login(username: 'agent', password: 'x', deviceName: 'المحل');
    return value;
  }

  Future<CentralRepositories> paired(
      CentralRepositories boss, String role) async {
    final code = await boss.client
        .post('/api/v1/devices/pairing-code', body: {'role': role});
    final value = repos(MemorySessionStore());
    await value.session
        .pair(code: '${code['code']}', deviceName: 'جهاز $role');
    return value;
  }

  Matcher status(int code) =>
      throwsA(predicate((e) => e is CentralApiException && e.status == code));

  test('حساب بوابة مختلف لا يستولي على سيرفر وكيل آخر', () async {
    await owner();
    portal.accountId = 'P-999';
    await expectLater(owner(), status(403));
    final identity = await server.auth.savedIdentity();
    expect(identity!.portalAccountId, 'P-100');
  });

  test('الموردون والعملاء: لا تكرار، قفل إصدار، وفاتورة بطرف مجهول تُرفض',
      () async {
    final boss = await owner();
    final api = boss.inventory;
    final first = await api.createParty('suppliers', {'name': 'مورد النور'},
        idempotencyKey: 'sup-1');
    await api.createParty('suppliers', {'name': 'مورد النور'},
        idempotencyKey: 'sup-1');
    expect((await api.parties('suppliers'))['total'], 1);

    final product = await api.createProduct(
        {'name': 'راوتر', 'warrantyDays': 30},
        idempotencyKey: 'prd-1');
    expect(product['warrantyDays'], 30);

    Future<Object?> purchase(String supplierId, String key) =>
        api.purchaseInvoice({
          'supplierId': supplierId,
          'paymentType': 'cash',
          'items': [
            {'productId': product['id'], 'quantity': 1, 'unitPrice': 1000}
          ],
        }, idempotencyKey: key);
    await expectLater(purchase('sup_missing', 'inv-x'), status(409));
    await purchase('${first['id']}', 'inv-1');

    await api.updateParty('suppliers', '${first['id']}',
        {'expectedRevision': 0, 'active': false},
        idempotencyKey: 'sup-2');
    await expectLater(
        api.updateParty('suppliers', '${first['id']}',
            {'expectedRevision': 0, 'name': 'قديم'},
            idempotencyKey: 'sup-3'),
        status(409));
    await expectLater(purchase('${first['id']}', 'inv-2'), status(409));
    expect((await api.parties('suppliers'))['total'], 0);
    expect((await api.parties('customers'))['total'], 0);

    final viewer = await paired(boss, 'viewer');
    await expectLater(
        viewer.inventory.createParty('customers', {'name': 'x'},
            idempotencyKey: 'cus-1'),
        status(403));
  });

  test('الإرسال اليدوي لتذكير سُدد دينه يُرفض ويُلغى', () async {
    final boss = await owner();
    await env.db.insert('wa_outbox', {
      'op_id': 'op-old',
      'kind': 'reminder',
      'payload_json': '{}',
      'status': 'queued',
      'rejected': 0,
      'attempts': 0,
      'subscriber_id': 'C-9',
      'event_type': 'debtReminder',
      'created_at': now.subtract(const Duration(hours: 1)).toIso8601String(),
      'updated_at': now.toIso8601String(),
    });
    await env.db.insert('operations', {
      'op_id': 'pay-9',
      'kind': 'payment',
      'status': 'committed',
      'source': 'test',
      'subject_id': 'C-9',
      'payload_hash': 'h',
      'created_at': now.toIso8601String(),
      'committed_at': now.toIso8601String(),
    });
    await expectLater(
        boss.client.post('/api/v1/messaging/outbox/op-old/send',
            idempotencyKey: 'send-1'),
        status(409));
    final row = (await env.db.query('wa_outbox',
            where: 'op_id = ?', whereArgs: ['op-old']))
        .first;
    expect(row['status'], 'cancelled');
    expect(row['error'], 'obsolete_paid');
  });

  test('الموظف يوقف الإرسال طارئاً لكنه لا يرفعه ولا يشغّل الجدولة', () async {
    final boss = await owner();
    final employee = await paired(boss, 'employee');
    await employee.messaging
        .emergencyStop({'active': true}, idempotencyKey: 'e-stop');
    await expectLater(
        employee.messaging
            .emergencyStop({'active': false}, idempotencyKey: 'e-clear'),
        status(403));
    await expectLater(
        employee.messaging
            .setDispatcher({'enabled': true}, idempotencyKey: 'e-disp'),
        status(403));
    await expectLater(
        employee.messaging.dispatcherTick(idempotencyKey: 'e-tick'),
        status(403));
    await expectLater(
        employee.messaging.setQuietHours(
            {'enabled': false, 'start': 0, 'end': 1},
            idempotencyKey: 'e-quiet'),
        status(403));
    expect(await dispatcher.enabled(), false);
  });

  test('تنزيل النسخة الكاملة للمالك فقط', () async {
    final boss = await owner();
    final manager = await paired(boss, 'manager');
    await expectLater(
        manager.client.get('/api/v1/backups/any/envelope'), status(403));
  });

  test('مفتاح تكرار عالق لا يُستصلح بحمولة مختلفة', () async {
    var clock = now;
    final store = IdempotencyStore(env.db, clock: () => clock);
    await env.db.insert('api_idempotency', {
      'device_id': 'd1',
      'idem_key': 'k1',
      'endpoint': 'POST /x',
      'request_hash': 'hash-a',
      'state': 'in_progress',
      'created_at': now.toIso8601String(),
    });
    clock = now.add(const Duration(hours: 1));
    var ran = false;
    await expectLater(
        store.run(
            deviceId: 'd1',
            key: 'k1',
            endpoint: 'POST /x',
            requestHash: 'hash-b',
            action: () async {
              ran = true;
              return const IdempotentResult(
                  status: 200, dataJson: '{}', replayed: false);
            }),
        throwsA(isA<IdempotencyConflictException>()));
    expect(ran, false);
  });

  test('عميل السيرفر يطابق عقد المسارات الفعلي', () async {
    final boss = await owner();
    await env.db.insert('subscribers', {
      'id': 'S-1',
      'username': 'u1',
      'name': 'مشترك',
      'raw_json': '{}',
    });
    final summary = await boss.finance.summary(month: '2025-11');
    expect(summary['month'], '2025-11');
    await boss.finance.operations(subscriberId: 'S-1');
    await boss.finance.debts();
    await boss.subscribers.page(query: 'مشترك');
    await boss.inventory.products();
    await boss.inventory.stock();
    await boss.inventory.invoices(kind: 'sale');
    await boss.inventory.tradeSummary();
    await boss.messaging.state();
    await boss.messaging.outbox(pending: false);
    await boss.messaging
        .setConsent('S-1', {'status': 'optedIn'}, idempotencyKey: 'c-1');
    final cancelled = await boss.messaging.cancelStale(
        subscriberId: 'S-1',
        eventTypes: ['debtReminder'],
        reason: 'paid',
        idempotencyKey: 'c-2');
    expect(cancelled['cancelled'], 0);
    await boss.messaging.templates();
    await boss.messaging.dispatcher();
  });

  group('دور الحاسبة', () {
    ServerRoleController node(String id) => ServerRoleController(
        db: env.db, instanceId: id, now: () => now);

    test('الرئيسي المُسيَّج لا يرقّي نفسه برمزه', () async {
      final primary = node('pc-shop');
      await primary.read();
      final handover = await primary.fenceForHandover(reason: 'تحويل');
      await expectLater(primary.promote(token: handover.token),
          throwsA(isA<InvalidHandoverToken>()));
      await primary.demoteToBackup(reason: 'x');
      await expectLater(primary.promote(token: handover.token),
          throwsA(isA<InvalidHandoverToken>()));
      expect((await primary.read()).writable, false);
    });

    test('نسخة مستعادة على حاسبة أخرى لا تكتب حتى تُرقّى برمز', () async {
      final primary = node('pc-shop');
      await primary.read();
      // نفس القاعدة (نسخة) تُفتح بهوية حاسبة أخرى.
      final standby = node('pc-home');
      expect((await standby.read()).writable, false);
      await expectLater(
          standby.requireWritable(), throwsA(isA<WriteFencedException>()));
      final handover = await primary.fenceForHandover(reason: 'تحويل');
      expect((await standby.promote(token: handover.token)).writable, true);
      expect((await primary.read()).writable, false,
          reason: 'القاعدة صارت باسم الحاسبة المرقّاة');
    });

    test('الاحتياطي لا يلغي تحويل غيره', () async {
      final primary = node('pc-shop');
      await primary.read();
      final handover = await primary.fenceForHandover(reason: 'تحويل');
      await expectLater(
          node('pc-home').cancelHandover(
              token: handover.token,
              reason: 'x',
              confirmedStandbyNotPromoted: true),
          throwsA(isA<InvalidHandoverToken>()));
      expect(handover.state.reason, 'تحويل');
    });

    test('الجدولة الخلفية تتوقف فور السياج', () async {
      final primary = node('pc-shop');
      await primary.read();
      final guarded = WaDispatcher(
        db: env.db,
        clock: () => now,
        gateway: _Gateway(),
        mayWrite: () async => (await primary.read()).writable,
      );
      expect((await guarded.tick(force: true)).skipped, false);
      await primary.fenceForHandover(reason: 'تحويل');
      final tick = await guarded.tick(force: true);
      expect(tick.skipped, true);
      expect(tick.skipReason, 'write_fenced');
    });
  });

  group('العميل', () {
    test('لا يرسل رمزاً ولا جسماً عبر HTTP خارج loopback', () async {
      final client = CentralApiClient(
        config: CentralApiConfig([Uri.parse('http://192.168.255.254:9')]),
        tokens: MemoryTokenStore('secret-token'),
        timeout: const Duration(seconds: 2),
      );
      await expectLater(client.get('/api/v1/auth/session'),
          throwsA(isA<CentralApiIdentityException>()));
      await expectLater(client.post('/api/v1/auth/login', body: {'p': 'x'}),
          throwsA(isA<CentralApiIdentityException>()));
    });

    test('كتابة وصلت للسيرفر ولم يرد لا تُعاد على عنوان آخر', () async {
      var firstHits = 0;
      var secondHits = 0;
      Future<HttpServer> bind(void Function(HttpRequest) onRequest) async {
        final value = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        value.listen(onRequest);
        return value;
      }

      final silent = await bind((request) async {
        await request.drain<void>();
        firstHits++; // لا رد: المصير غامض
      });
      final other = await bind((request) async {
        secondHits++;
        request.response.write(jsonEncode({'data': {}}));
        await request.response.close();
      });
      addTearDown(() async {
        await silent.close(force: true);
        await other.close(force: true);
      });
      final client = CentralApiClient(
        config: CentralApiConfig([
          Uri.parse('http://127.0.0.1:${silent.port}'),
          Uri.parse('http://127.0.0.1:${other.port}'),
        ]),
        timeout: const Duration(seconds: 1),
      );
      await expectLater(client.post('/api/v1/finance/payments', body: {}),
          throwsA(isA<CentralApiOutcomeUnknown>()));
      expect(firstHits, 1);
      expect(secondHits, 0);
      // القراءة آمنة للتحويل إلى العنوان التالي.
      await client.get('/api/v1/health');
      expect(secondHits, 1);
    });

    final openssl = _openssl();
    test('الشهادة غير المثبتة لا تستلم شيئاً حتى لو وثقها النظام', () async {
      final dir = await Directory.systemTemp.createTemp('milano_pin_');
      addTearDown(() => dir.delete(recursive: true));
      final cert = '${dir.path}${Platform.pathSeparator}c.pem';
      final key = '${dir.path}${Platform.pathSeparator}k.pem';
      final made = await Process.run(openssl!, [
        'req', '-x509', '-newkey', 'rsa:2048', '-nodes', //
        '-keyout', key, '-out', cert, '-days', '1',
        '-subj', '/CN=127.0.0.1', '-addext', 'subjectAltName=IP:127.0.0.1',
      ]);
      expect(made.exitCode, 0);
      // تُحاكي شهادة موقّعة من جهة يثق بها النظام لكنها ليست شهادة سيرفرنا.
      SecurityContext.defaultContext.setTrustedCertificates(cert);
      final received = <String>[];
      final impostor = await HttpServer.bindSecure(
          InternetAddress.loopbackIPv4,
          0,
          SecurityContext()
            ..useCertificateChain(cert)
            ..usePrivateKey(key));
      impostor.listen((request) async {
        received.add(request.headers.value('authorization') ?? '');
        request.response.write(jsonEncode({'data': {}}));
        await request.response.close();
      });
      addTearDown(() => impostor.close(force: true));
      final client = CentralApiClient(
        config: CentralApiConfig(
            [Uri.parse('https://127.0.0.1:${impostor.port}')]),
        tokens: MemoryTokenStore('secret-token'),
        verifyCertificate: (_) => false,
        timeout: const Duration(seconds: 3),
      );
      await expectLater(client.post('/api/v1/auth/login', body: {'p': 'x'}),
          throwsA(isA<CentralApiIdentityException>()));
      expect(received, isEmpty);
    }, skip: openssl == null ? 'openssl غير متاح' : false);
  });
}
