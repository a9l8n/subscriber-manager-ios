@Tags(['integration'])
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:wakeel_app/data/whatsapp/whatsapp_service.dart';
import 'package:wakeel_app/server/wa_dispatcher.dart';
import 'package:wakeel_app/server/wa_gateway.dart';
import 'package:wakeel_app/services/messaging/gateway_models.dart';

import '../support/relational_env.dart';

/// بوابة وهمية: لا رسالة حقيقية، وتحاكي منع التكرار بمفتاح العملية نفسه.
class _FakeGateway implements WaGateway {
  final List<OutgoingMessage> sent = [];
  final List<String?> sinceQueries = [];
  final List<WaGatewayPage> pages = [];
  Object? enqueueError;
  Object? queryError;

  @override
  Future<WaGatewayAck> enqueue(OutgoingMessage message) async {
    final failure = enqueueError;
    if (failure != null) throw failure;
    final duplicate =
        sent.any((m) => m.idempotencyKey == message.idempotencyKey);
    sent.add(message);
    return WaGatewayAck(
      idempotencyKey: message.idempotencyKey,
      duplicate: duplicate,
      status: 'queued',
      gatewayId: 'gw_${sent.length}',
    );
  }

  @override
  Future<WaGatewayPage> queryMessages({String? since, int limit = 200}) async {
    sinceQueries.add(since);
    final failure = queryError;
    if (failure != null) throw failure;
    if (pages.isEmpty) return const WaGatewayPage([], null);
    return pages.removeAt(0);
  }
}

void main() {
  late RelationalEnv env;
  late _FakeGateway gateway;
  late WaDispatcher dispatcher;
  late DateTime now;

  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
    now = DateTime.utc(2026, 1, 10, 12);
    gateway = _FakeGateway();
    dispatcher = WaDispatcher(
      db: env.db,
      clock: () => now,
      gateway: gateway,
      interval: const Duration(hours: 1),
    );
  });

  tearDown(() async {
    await dispatcher.stop();
    await env.tearDown();
  });

  WhatsappService wa() => WhatsappService(db: env.db, now: () => now);

  Future<void> seedSubscriber({
    String id = 'C-WA',
    String phone = '9647700000001',
  }) =>
      env.db.insert('subscribers', {
        'id': id,
        'portal_subscription_id': 'S-$id',
        'username': 'wa-$id',
        'name': 'مشترك واتساب',
        'phone': phone,
        'opening_debt': 0,
        'ledger_adjust': 0,
        'ledger_version': 1,
        'legacy_debt': 0,
        'suspended': 0,
        'legacy_seq': 1,
        'raw_json': '{}',
        'created_at': '',
        'updated_at': '',
      });

  Future<void> setConsent(String status, {String id = 'C-WA'}) =>
      env.db.insert(
        'wa_consents',
        {
          'subscriber_id': id,
          'status': status,
          'at': now.toIso8601String(),
          'source': 'test',
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

  Future<void> setSendMode(String mode) => env.db.insert(
        'wa_state',
        {
          'key': WhatsappService.sendModeKey,
          'value_json': '"$mode"',
          'updated_at': now.toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

  Map<String, dynamic> payload({
    String opId = 'op-1',
    String eventType = 'debtReminder',
    String phone = '9647700000001',
    DateTime? scheduledAt,
    DateTime? expiresAt,
    bool dryRun = false,
  }) =>
      OutgoingMessage(
        idempotencyKey: dryRun ? 'dry:$opId' : opId,
        subscriberId: 'C-WA',
        phone: phone,
        text: 'نص تجريبي لا يُسجَّل',
        eventType: eventType,
        ruleId: 'central',
        eventId: 'evt_$opId',
        scheduledAt: scheduledAt ?? now.subtract(const Duration(minutes: 1)),
        expiresAt: expiresAt ?? now.add(const Duration(hours: 2)),
        sourceUpdatedAt: now.subtract(const Duration(minutes: 1)),
        subscriberRevision: 1,
        validationRequired: true,
        dryRun: dryRun,
        maxDataAgeMinutes: 720,
        requiresPortalData: false,
      ).toJson();

  Future<void> enqueue({
    String opId = 'op-1',
    String kind = 'reminder',
    String eventType = 'debtReminder',
    String phone = '9647700000001',
    DateTime? scheduledAt,
    DateTime? expiresAt,
    bool dryRun = false,
  }) =>
      wa().enqueuePrepared(
        opId: opId,
        subscriberId: 'C-WA',
        kind: kind,
        eventType: eventType,
        payload: payload(
          opId: opId,
          eventType: eventType,
          phone: phone,
          scheduledAt: scheduledAt,
          expiresAt: expiresAt,
          dryRun: dryRun,
        ),
        scheduledAt: scheduledAt ?? now.subtract(const Duration(minutes: 1)),
        expiresAt: expiresAt ?? now.add(const Duration(hours: 2)),
        businessKey: dryRun ? 'dry:$opId' : opId,
      );

  /// صف طابور بلا المرور على فحوص التجهيز (لحالات الانهيار والحدود).
  Future<void> rawOutbox({
    String opId = 'op-raw',
    String status = 'queued',
    int attempts = 0,
    String? error,
    String? businessKey,
    Map<String, dynamic>? message,
  }) =>
      env.db.insert('wa_outbox', {
        'op_id': opId,
        'kind': 'reminder',
        'payload_json': jsonEncode(message ?? payload(opId: opId)),
        'status': status,
        'rejected': 0,
        'attempts': attempts,
        'error': error,
        'subscriber_id': 'C-WA',
        'event_type': 'debtReminder',
        'scheduled_at': now.subtract(const Duration(minutes: 1)).toIso8601String(),
        'expires_at': now.add(const Duration(hours: 2)).toIso8601String(),
        'business_key': businessKey ?? opId,
        'created_at': now.subtract(const Duration(minutes: 2)).toIso8601String(),
        'updated_at': now.subtract(const Duration(minutes: 2)).toIso8601String(),
      });

  Future<String?> statusOf(String opId) async {
    final rows = await env.db.rawQuery(
        'SELECT status FROM wa_outbox WHERE op_id = ?', [opId]);
    return rows.isEmpty ? null : '${rows.first['status']}';
  }

  group('إلغاء التذكيرات بعد التسديد أو التجديد', () {
    Future<void> committed(String opId, String kind, String subject,
            {Duration offset = Duration.zero}) =>
        env.db.insert('operations', {
          'op_id': opId,
          'kind': kind,
          'status': 'committed',
          'source': 'test',
          'subject_id': subject,
          'payload_hash': opId,
          'created_at': now.add(offset).toIso8601String(),
          'committed_at': now.add(offset).toIso8601String(),
        });

    Future<void> ready() async {
      await seedSubscriber();
      await setConsent('optedIn');
      await setSendMode('auto');
      await dispatcher.setEnabled(true);
    }

    Future<Object?> errorOf(String opId) async => (await env.db.rawQuery(
            'SELECT error FROM wa_outbox WHERE op_id = ?', [opId]))
        .first['error'];

    test('تسديد كامل بعد التجهيز يلغي تذكير الدين', () async {
      await ready();
      await enqueue();
      await committed('pay-1', 'payment', 'C-WA');

      await dispatcher.tick();
      expect(gateway.sent, isEmpty);
      expect(await statusOf('op-1'), 'cancelled');
      expect(await errorOf('op-1'), 'obsolete_paid');
    });

    test('تسديد جزئي يُبقي تذكير الدين', () async {
      await ready();
      await env.db.update('subscribers', {'opening_debt': 5000},
          where: 'id = ?', whereArgs: ['C-WA']);
      await enqueue();
      await committed('pay-1', 'payment', 'C-WA');

      await dispatcher.tick();
      expect(gateway.sent.length, 1);
    });

    test('عملية سابقة للتجهيز لا تلغي التذكير', () async {
      await ready();
      await enqueue();
      await committed('pay-old', 'payment', 'C-WA',
          offset: const Duration(days: -3));

      await dispatcher.tick();
      expect(gateway.sent.length, 1);
    });

    test('التجديد يلغي تذكير الانتهاء ولا يلغي رسالة العملية', () async {
      await ready();
      await enqueue(opId: 'op-exp', eventType: 'expiry3d');
      await enqueue(
          opId: 'op-receipt', kind: 'operation', eventType: 'expiry3d');
      await committed('act-1', 'activation', 'S-C-WA');

      await dispatcher.tick();
      expect(await statusOf('op-exp'), 'cancelled');
      expect(await errorOf('op-exp'), 'obsolete_renewed');
      expect(gateway.sent.map((m) => m.idempotencyKey), ['op-receipt']);
    });

    test('تفعيل خارجي مكتشف يلغي تذكير الانتهاء', () async {
      await ready();
      await enqueue(opId: 'op-exp', eventType: 'expiry1d');
      await env.db.insert('external_activations', {
        'id': 'x1',
        'portal_subscription_id': 'S-C-WA',
        'new_expires': now.add(const Duration(days: 30)).toIso8601String(),
        'detected_at': now.toIso8601String(),
      });

      await dispatcher.tick();
      expect(gateway.sent, isEmpty);
      expect(await errorOf('op-exp'), 'obsolete_renewed');
    });
  });

  group('الجدولة الخلفية', () {
    test('معطّلة افتراضياً: لا إرسال قبل التفعيل الصريح', () async {
      await seedSubscriber();
      await setConsent('optedIn');
      await setSendMode('auto');
      await enqueue();

      final tick = await dispatcher.tick();
      expect(tick.skipped, true);
      expect(tick.skipReason, 'disabled');
      expect(gateway.sent, isEmpty);
      expect(await statusOf('op-1'), 'queued');
    });

    test('التفعيل يرسل المستحق مرة واحدة، والاستلام ليس تسليماً', () async {
      await seedSubscriber();
      await setConsent('optedIn');
      await setSendMode('auto');
      await enqueue();
      await dispatcher.setEnabled(true);

      final tick = await dispatcher.tick();
      expect(tick.accepted, 1);
      expect(tick.attempted, 1);
      expect(gateway.sent.length, 1);
      expect(await statusOf('op-1'), 'accepted');

      final second = await dispatcher.tick();
      expect(second.attempted, 0);
      expect(gateway.sent.length, 1);
    });

    test('الإيقاف الطارئ يمنع الإرسال ويُبقي الرسالة بالطابور', () async {
      await seedSubscriber();
      await setConsent('optedIn');
      await setSendMode('auto');
      await enqueue();
      await dispatcher.setEnabled(true);
      await wa().activateEmergencyStop('اختبار');

      final tick = await dispatcher.tick();
      expect(tick.attempted, 0);
      expect(gateway.sent, isEmpty);
      expect(await statusOf('op-1'), 'queued');
    });

    test('ساعات الهدوء تؤجل التذكير ولا تمنع رسالة عملية', () async {
      now = DateTime.utc(2026, 1, 10, 20); // 23:00 بغداد — داخل الهدوء
      await seedSubscriber();
      await setConsent('optedIn');
      await setSendMode('auto');
      await wa().setQuietHours(enabled: true, startMinute: 1320, endMinute: 540);
      await enqueue(opId: 'op-reminder', kind: 'reminder');
      await enqueue(
          opId: 'op-operation',
          kind: 'operation',
          eventType: 'debtPaid');
      await dispatcher.setEnabled(true);

      final tick = await dispatcher.tick();
      expect(tick.accepted, 1);
      expect(gateway.sent.map((m) => m.idempotencyKey), ['op-operation']);
      expect(await statusOf('op-reminder'), 'queued');
    });

    test('انتهاء الصلاحية يلغي الرسالة ولا تُرسل', () async {
      await seedSubscriber();
      await setConsent('optedIn');
      await setSendMode('auto');
      await enqueue(
        opId: 'op-expired',
        scheduledAt: now.subtract(const Duration(hours: 2)),
        expiresAt: now.subtract(const Duration(hours: 1)),
      );
      await dispatcher.setEnabled(true);

      final tick = await dispatcher.tick();
      expect(tick.expired, 1);
      expect(gateway.sent, isEmpty);
      expect(await statusOf('op-expired'), 'cancelled');
      final rows = await env.db.rawQuery(
          'SELECT error FROM wa_outbox WHERE op_id = ?', ['op-expired']);
      expect(rows.first['error'], 'expired');
    });

    test('انهيار أثناء الإرسال: sending → needs_review عند البدء ولا يُعاد',
        () async {
      await seedSubscriber();
      await rawOutbox(opId: 'op-stuck', status: 'sending');
      await dispatcher.setEnabled(true);

      await dispatcher.start();
      await dispatcher.stop();

      expect(await statusOf('op-stuck'), 'needs_review');
      final rows = await env.db.rawQuery(
          'SELECT error FROM wa_outbox WHERE op_id = ?', ['op-stuck']);
      expect(rows.first['error'], 'interrupted');

      final tick = await dispatcher.tick(force: true);
      expect(tick.attempted, 0);
      expect(gateway.sent, isEmpty);
    });

    test('غياب الموافقة يحجز الرسالة، وتسجيلها يعيدها للطابور', () async {
      await seedSubscriber();
      await setSendMode('auto');
      // الصف موجود بالطابور بلا موافقة (مثلاً سُحبت الموافقة بعد التجهيز).
      await rawOutbox(opId: 'op-1');
      await dispatcher.setEnabled(true);

      final tick = await dispatcher.tick();
      expect(tick.accepted, 0);
      expect(gateway.sent, isEmpty);
      expect(await statusOf('op-1'), 'held');
      final held = await env.db.rawQuery(
          'SELECT error FROM wa_outbox WHERE op_id = ?', ['op-1']);
      expect(held.first['error'], 'consent_required');

      await wa().setConsent('C-WA', WaConsent.optedIn);
      expect(await wa().requeueHeldForConsent('C-WA'), 1);

      final after = await dispatcher.tick();
      expect(after.accepted, 1);
      expect(gateway.sent.length, 1);
    });

    test('الموافقة لكل نوع: غير المشمول لا يُجهَّز ولا يُرسل', () async {
      await seedSubscriber();
      await setSendMode('auto');
      await dispatcher.setEnabled(true);
      await wa().setConsent('C-WA', WaConsent.optedIn, types: {'expiry1d'});

      await expectLater(enqueue(opId: 'op-no'), throwsStateError);
      await enqueue(opId: 'op-yes', eventType: 'expiry1d');
      // سُحب النوع بعد التجهيز: يُحجز عند الإرسال.
      await wa().setConsent('C-WA', WaConsent.optedIn, types: {'renewal'});
      await dispatcher.tick();
      expect(gateway.sent, isEmpty);
      expect(await statusOf('op-yes'), 'held');
      // موافقة لا تشمل نوع الرسالة المحجوزة لا تعيدها.
      expect(await wa().requeueHeldForConsent('C-WA'), 0);
      await wa().setConsent('C-WA', WaConsent.optedIn, types: {'expiry1d'});
      expect(await wa().requeueHeldForConsent('C-WA'), 1);
    });

    test('إيقاف نوع يحجز رسائله وتفعيله يعيدها', () async {
      await seedSubscriber();
      await setConsent('optedIn');
      await setSendMode('auto');
      await dispatcher.setEnabled(true);
      await enqueue(opId: 'op-1');
      await wa().setTypeEnabled('debtReminder', false);
      await expectLater(enqueue(opId: 'op-2'), throwsStateError);

      await dispatcher.tick();
      expect(gateway.sent, isEmpty);
      expect(await statusOf('op-1'), 'held');

      await wa().setTypeEnabled('debtReminder', true);
      expect(await statusOf('op-1'), 'queued');
      await dispatcher.tick();
      expect(gateway.sent.length, 1);
    });

    test('تغيّر الهاتف يحجز الرسالة بلا إرسال', () async {
      await seedSubscriber(phone: '9647700000001');
      await setConsent('optedIn');
      await setSendMode('auto');
      await enqueue();
      await dispatcher.setEnabled(true);
      await env.db.update('subscribers', {'phone': '9647700000099'},
          where: 'id = ?', whereArgs: ['C-WA']);

      final tick = await dispatcher.tick();
      expect(tick.accepted, 0);
      expect(gateway.sent, isEmpty);
      expect(await statusOf('op-1'), 'held');
      final row = await env.db.rawQuery(
          'SELECT error FROM wa_outbox WHERE op_id = ?', ['op-1']);
      expect(row.first['error'], 'phone_mismatch');
    });

    test('فشل النقل يعيد للطابور بنفس المفتاح وإعادة المحاولة لا تكرر',
        () async {
      await seedSubscriber();
      await setConsent('optedIn');
      await setSendMode('auto');
      await enqueue();
      await dispatcher.setEnabled(true);
      gateway.enqueueError = const GatewayOffline('انقطاع تجريبي');

      final failed = await dispatcher.tick();
      expect(failed.accepted, 0);
      expect(failed.requeued, 1);
      expect(failed.error, 'GatewayOffline');
      expect(await statusOf('op-1'), 'queued');

      gateway.enqueueError = null;
      final retried = await dispatcher.tick();
      expect(retried.accepted, 1);
      expect(gateway.sent.length, 1);
      expect(gateway.sent.first.idempotencyKey, 'op-1');
    });

    test('حد المحاولات يحوّل الرسالة للمراجعة بدل إعادة لا نهائية', () async {
      await seedSubscriber();
      await setConsent('optedIn');
      await setSendMode('auto');
      await rawOutbox(opId: 'op-many', attempts: 10);
      await dispatcher.setEnabled(true);

      final tick = await dispatcher.tick();
      expect(tick.attempted, 0);
      expect(gateway.sent, isEmpty);
      expect(await statusOf('op-many'), 'needs_review');
    });

    test('وضع الإرسال اليدوي لا يرسل تلقائياً', () async {
      await seedSubscriber();
      await setConsent('optedIn');
      await setSendMode('manual');
      await enqueue();
      await dispatcher.setEnabled(true);

      final tick = await dispatcher.tick();
      expect(tick.attempted, 0);
      expect(gateway.sent, isEmpty);
    });

    test('وضع المحاكاة يرسل رسائل المحاكاة فقط', () async {
      await seedSubscriber();
      await setConsent('optedIn');
      await setSendMode('dryRun');
      await enqueue(opId: 'op-real');
      await enqueue(opId: 'op-dry', dryRun: true);
      await dispatcher.setEnabled(true);

      final tick = await dispatcher.tick();
      expect(tick.accepted, 1);
      expect(gateway.sent.map((m) => m.idempotencyKey), ['dry:op-dry']);
      expect(await statusOf('op-real'), 'queued');
    });

    test('الدور الاحتياطي لا يرسل أبداً', () async {
      final backup = WaDispatcher(
        db: env.db,
        clock: () => now,
        gateway: gateway,
        primary: false,
      );
      addTearDown(backup.stop);
      await seedSubscriber();
      await setConsent('optedIn');
      await setSendMode('auto');
      await enqueue();
      await backup.setEnabled(true);

      final tick = await backup.tick(force: true);
      expect(tick.skipped, true);
      expect(tick.skipReason, 'backup_role');
      expect(gateway.sent, isEmpty);
    });

    test('دورتان متوازيتان ترسلان مرة واحدة فقط', () async {
      await seedSubscriber();
      await setConsent('optedIn');
      await setSendMode('auto');
      await enqueue();
      await dispatcher.setEnabled(true);

      final ticks = await Future.wait([dispatcher.tick(), dispatcher.tick()]);
      expect(gateway.sent.length, 1);
      expect(ticks.where((t) => t.skipped).length, 1);
    });

    test('سجل التدقيق يحوي الحالة والمعرّف فقط بلا نص أو هاتف', () async {
      await seedSubscriber();
      await setConsent('optedIn');
      await setSendMode('auto');
      await enqueue();
      await dispatcher.setEnabled(true);
      await dispatcher.tick();

      final rows = await env.db
          .rawQuery("SELECT status, raw_json FROM wa_comm_log ORDER BY id");
      expect(rows, isNotEmpty);
      expect(rows.map((r) => r['status']), contains('accepted'));
      for (final row in rows) {
        final raw = '${row['raw_json']}';
        expect(raw, isNot(contains('نص تجريبي')));
        expect(raw, isNot(contains('9647700000001')));
        expect(raw, contains('opId'));
      }
    });
  });

  group('تسوية حالة التسليم مع البوابة', () {
    test('accepted → sent → delivered → read ولا رجوع للخلف', () async {
      await seedSubscriber();
      await rawOutbox(opId: 'op-a', status: 'accepted');

      Future<void> gatewaySays(String status) async {
        gateway.pages.add(WaGatewayPage([
          WaGatewayMessage(idempotencyKey: 'op-a', status: status)
        ], null));
        await dispatcher.tick(force: true);
      }

      await gatewaySays('sent');
      expect(await statusOf('op-a'), 'sent');
      await gatewaySays('delivered');
      expect(await statusOf('op-a'), 'delivered');
      await gatewaySays('read');
      expect(await statusOf('op-a'), 'read');
      await gatewaySays('queued');
      expect(await statusOf('op-a'), 'read', reason: 'لا رجوع من read');
      await gatewaySays('unknown');
      expect(await statusOf('op-a'), 'read',
          reason: 'المجهول لا يخفض حالة مسلّمة مقروءة');
    });

    test('حالة غامضة على رسالة مقبولة تحوّلها للمراجعة ولا تُعاد', () async {
      await seedSubscriber();
      await rawOutbox(opId: 'op-b', status: 'accepted');
      final before = await env.db.rawQuery(
          'SELECT attempts FROM wa_outbox WHERE op_id = ?', ['op-b']);

      gateway.pages.add(WaGatewayPage(
          [const WaGatewayMessage(idempotencyKey: 'op-b', status: 'unknown')],
          null));
      final tick = await dispatcher.tick(force: true);

      expect(tick.reconciled, 1);
      expect(await statusOf('op-b'), 'needs_review');
      final after = await env.db.rawQuery(
          'SELECT attempts FROM wa_outbox WHERE op_id = ?', ['op-b']);
      expect(after.first['attempts'], before.first['attempts'],
          reason: 'التسوية لا تعيد الإرسال');
    });

    test('رسالة ليست من هذا السيرفر تُتجاهل', () async {
      await seedSubscriber();
      gateway.pages.add(WaGatewayPage(
          [const WaGatewayMessage(idempotencyKey: 'not-ours', status: 'sent')],
          null));
      final tick = await dispatcher.tick(force: true);
      expect(tick.reconciled, 0);
    });

    test('مؤشر التسوية يُحفظ ويُستعمل في الاستعلام التالي', () async {
      await seedSubscriber();
      await rawOutbox(opId: 'op-c', status: 'accepted');
      gateway.pages
        ..add(WaGatewayPage(
            [const WaGatewayMessage(idempotencyKey: 'op-c', status: 'sent')],
            'c1'))
        ..add(const WaGatewayPage([], null));

      await dispatcher.tick(force: true);
      expect(gateway.sinceQueries, [null, 'c1']);

      await dispatcher.tick(force: true);
      expect(gateway.sinceQueries, [null, 'c1', 'c1']);
    });

    test('فشل الاستعلام لا يفقد المؤشر المحفوظ', () async {
      await seedSubscriber();
      await dispatcher.setEnabled(true);
      gateway.queryError = const GatewayOffline('انقطاع تجريبي');

      final tick = await dispatcher.tick();
      expect(tick.error, 'GatewayOffline');

      gateway.queryError = null;
      await dispatcher.tick();
      expect(gateway.sinceQueries.last, null);
    });
  });
}
