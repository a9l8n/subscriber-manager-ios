@Tags(['integration'])
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:wakeel_app/data/whatsapp/whatsapp_service.dart';
import 'package:wakeel_app/server/reminder_generator.dart';
import 'package:wakeel_app/server/wa_dispatcher.dart';
import 'package:wakeel_app/server/wa_gateway.dart';
import 'package:wakeel_app/services/messaging/gateway_models.dart';
import 'package:wakeel_app/services/messaging/rules_engine.dart';

import '../support/relational_env.dart';

/// بوابة وهمية: لا شبكة ولا رسالة حقيقية.
class _Gateway implements WaGateway, WaSubscriberSync {
  final List<OutgoingMessage> sent = [];
  final List<SubscriberSnapshot> synced = [];

  /// مراجعة السيرفر المفترضة لإحداث تعارض.
  int? conflictRevision;
  DateTime? conflictSourceAt;

  @override
  Future<SyncResult> syncSubscribers(
      String batchId, List<SubscriberSnapshot> changes) async {
    final accepted = <String>[];
    final conflicts = <SyncConflict>[];
    for (final c in changes) {
      final server = conflictRevision;
      if (server != null && c.revision <= server) {
        conflicts.add(SyncConflict(
            c.subscriberId, server, 'stale_revision', conflictSourceAt));
      } else {
        accepted.add(c.subscriberId);
        synced.add(c);
      }
    }
    return SyncResult(accepted, conflicts, null);
  }

  @override
  Future<WaGatewayAck> enqueue(OutgoingMessage message) async {
    sent.add(message);
    return WaGatewayAck(
        idempotencyKey: message.idempotencyKey,
        duplicate: false,
        status: 'queued',
        gatewayId: 'gw_${sent.length}');
  }

  @override
  Future<WaGatewayPage> queryMessages({String? since, int limit = 200}) async =>
      const WaGatewayPage([], null);
}

void main() {
  late RelationalEnv env;
  late _Gateway gateway;
  // السبت 2026-01-10، الساعة 15:00 بتوقيت بغداد.
  final now = DateTime.utc(2026, 1, 10, 12);

  ReminderGenerator generator({bool primary = true}) => ReminderGenerator(
      db: env.db, clock: () => now, sync: gateway, primary: primary);

  Future<void> put(String table, Map<String, Object?> row) =>
      env.db.insert(table, row, conflictAlgorithm: ConflictAlgorithm.replace);

  Future<void> state(String key, Object value) => put('wa_state', {
        'key': key,
        'value_json': jsonEncode(value),
        'updated_at': now.toIso8601String(),
      });

  Future<void> subscriber({
    String id = 'C1',
    String portalId = 'S1',
    String phone = '07700000001',
    double debt = 0,
  }) =>
      put('subscribers', {
        'id': id,
        'portal_subscription_id': portalId,
        'username': 'u-$id',
        'name': 'مشترك تجريبي',
        'phone': phone,
        'opening_debt': debt,
        'ledger_adjust': 0,
        'ledger_version': 1,
        'legacy_debt': 0,
        'suspended': 0,
        'legacy_seq': 1,
        'raw_json': '{}',
        'created_at': '',
        'updated_at': '',
      });

  Future<void> portal({
    String id = 'S1',
    String expires = '2026-01-13T20:00:00',
    DateTime? syncedAt,
  }) =>
      put('portal_subscriptions', {
        'subscription_id': id,
        'username': 'u-C1',
        'status': 'Active',
        'expires_at': expires,
        'raw_json': '{}',
        'synced_at': (syncedAt ?? now).toIso8601String(),
      });

  Future<void> consent({String id = 'S1'}) => put('wa_consents', {
        'subscriber_id': id,
        'status': 'optedIn',
        'at': now.toIso8601String(),
        'source': 'test',
      });

  Future<void> rule(String type, {RuleMode mode = RuleMode.auto}) =>
      generator().putRule(RuleConfig(
          id: 'r_$type',
          eventType: type,
          templateKey: type,
          enabled: true,
          mode: mode,
          minDebt: type == 'debtReminder' ? 5000 : 0));

  Future<List<Map<String, Object?>>> outbox() => env.db.query('wa_outbox');

  Future<void> ready() async {
    await subscriber();
    await portal();
    await consent();
    await generator().setEnabled(true);
    await state(WhatsappService.sendModeKey, 'auto');
  }

  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
    gateway = _Gateway();
  });

  tearDown(() => env.tearDown());

  test('متوقف افتراضياً، والقواعد الافتراضية لا تولّد شيئاً', () async {
    await subscriber();
    await portal();
    await consent();
    await state(WhatsappService.sendModeKey, 'auto');
    expect((await generator().run()).skippedReason, 'disabled');

    await generator().setEnabled(true);
    final run = await generator().run();
    expect(run.created, 0);
    expect(await outbox(), isEmpty);
    expect(gateway.synced, isEmpty);
  });

  test('تذكير الانتهاء يُزامن ثم يدخل الطابور مرة واحدة ويصل للمرسل',
      () async {
    await ready();
    await rule('expiry3d');

    final first = await generator().run();
    expect(first.created, 1);
    expect(gateway.synced.single.subscriberId, 'S1');
    expect(gateway.synced.single.phone, '9647700000001');

    final row = (await outbox()).single;
    final message = OutgoingMessage.fromJson(
        Map<String, dynamic>.from(jsonDecode('${row['payload_json']}') as Map));
    expect(message.eventType, 'expiry3d');
    expect(message.subscriberRevision, 1);
    expect(message.text, contains('مشترك تجريبي'));
    expect(gateway.sent, isEmpty, reason: 'المولّد لا يرسل بنفسه');

    final again = await generator().run(force: true);
    expect(again.created, 0);
    expect(await outbox(), hasLength(1));

    // الهاتف المخزّن بصيغة محلية لا يُعدّ تغيّراً.
    final dispatcher =
        WaDispatcher(db: env.db, clock: () => now, gateway: gateway);
    final tick = await dispatcher.tick(force: true);
    expect(tick.accepted, 1);
    expect(gateway.sent.single.phone, '9647700000001');
  });

  test('بلا موافقة أو بوضع المراجعة لا يدخل الطابور', () async {
    await ready();
    await env.db.delete('wa_consents');
    await rule('expiry3d');
    expect((await generator().run()).review, 1);

    await consent();
    await rule('expiry3d', mode: RuleMode.review);
    expect((await generator().run(force: true)).review, 1);
    expect(await outbox(), isEmpty);
    expect(gateway.synced, isEmpty);
  });

  test('هوية ملتبسة أو بيانات بوابة قديمة تمنع الرسالة', () async {
    await ready();
    await rule('expiry3d');
    await subscriber(id: 'C2');
    expect((await generator().run()).skipped['identity_unconfirmed'], 1);

    await env.db.delete('subscribers', where: "id = 'C2'");
    await portal(syncedAt: now.subtract(const Duration(days: 2)));
    expect(
        (await generator().run(force: true)).skipped['stale_portal_data'], 1);
    expect(await outbox(), isEmpty);
  });

  test('تذكير الدين بالمبلغ الحالي ولا يُولَّد لمن لا دين عليه', () async {
    await ready();
    await rule('debtReminder');
    expect((await generator().run()).created, 0);

    await subscriber(debt: 25000);
    expect((await generator().run(force: true)).created, 1);
    final row = (await outbox()).single;
    expect(row['event_type'], 'debtReminder');
    expect('${row['payload_json']}', contains('25,000'));
    expect(gateway.synced.single.currentDebt, 25000);
  });

  test('رفض البوابة للمزامنة يمنع الرسالة، والأحدث لدينا يُعاد مرة',
      () async {
    await ready();
    await rule('expiry3d');
    gateway
      ..conflictRevision = 7
      ..conflictSourceAt = now.add(const Duration(hours: 1));
    expect((await generator().run()).rejected, 1);
    expect(await outbox(), isEmpty);

    gateway.conflictSourceAt = now.subtract(const Duration(hours: 1));
    expect((await generator().run(force: true)).created, 1);
    expect(gateway.synced.single.revision, 8);
    expect((await env.db.query('wa_revisions')).single['rev'], 8);
  });

  test('الاحتياطي والإيقاف الطارئ والوضع اليدوي والنوع المعطّل لا تولّد',
      () async {
    await ready();
    await rule('expiry3d');
    expect((await generator(primary: false).run()).skippedReason,
        'backup_role');

    final wa = WhatsappService(db: env.db, now: () => now);
    await wa.activateEmergencyStop('test');
    expect((await generator().run()).skippedReason, 'emergency_stop');
    await wa.clearEmergencyStop();

    await state(WhatsappService.sendModeKey, 'manual');
    expect((await generator().run()).skippedReason, 'send_mode');
    await state(WhatsappService.sendModeKey, 'auto');

    await wa.setTypeEnabled('expiry3d', false);
    expect((await generator().run()).created, 0);
    expect(await outbox(), isEmpty);
  });

  test('تأكيد التسديد لعملية بعد التفعيل ورصيد لم يتغيّر فقط', () async {
    await ready();
    await rule('debtPartial');
    await subscriber(debt: 20000);

    Future<void> operation(String id, DateTime at, double after) =>
        put('operations', {
          'op_id': id,
          'kind': 'payment',
          'status': 'committed',
          'source': 'test',
          'subject_id': 'S1',
          'amount': 5000,
          'payload_hash': 'h',
          'result_json': jsonEncode({'balanceAfter': after}),
          'created_at': at.toIso8601String(),
          'committed_at': at.toIso8601String(),
        });

    await operation('before', now.subtract(const Duration(hours: 1)), 20000);
    await operation('stale', now, 99000);
    final first = await generator().run();
    expect(first.created, 0);
    expect(first.skipped['balance_changed'], 1);

    await operation('good', now, 20000);
    expect((await generator().run(force: true)).created, 1);
    final row = (await outbox()).single;
    expect(row['kind'], 'operation');
    expect(row['business_key'], 'debtPartial:S1:good');
    expect('${row['payload_json']}', contains('5,000'));
    expect((await generator().run(force: true)).created, 0);
  });

  test('المحاكاة تُعلَّم dryRun ولا تتحول لاحقاً إلى رسالة حقيقية', () async {
    await ready();
    await rule('expiry3d');
    await state(WhatsappService.sendModeKey, 'dryRun');
    expect((await generator().run()).created, 1);
    expect('${(await outbox()).single['business_key']}', startsWith('dry:'));

    await state(WhatsappService.sendModeKey, 'auto');
    expect((await generator().run(force: true)).created, 0);
    expect(await outbox(), hasLength(1));
  });

  group('تذكير ما بعد انتهاء الاشتراك', () {
    // انتهى قبل يومين تقويميين بتوقيت بغداد.
    const expired = '2026-01-08T20:00:00';

    Future<void> after(int days, {bool enabled = true}) =>
        generator().putRule(RuleConfig(
            id: 'r_afterExpiry',
            eventType: 'afterExpiry',
            templateKey: 'afterExpiry',
            enabled: enabled,
            mode: RuleMode.auto,
            afterDays: days));

    Future<void> expiredSubscriber() async {
      await ready();
      await portal(expires: expired);
    }

    test('متوقف افتراضياً وبلا عدد أيام لا يولّد شيئاً', () async {
      await expiredSubscriber();
      expect((await generator().rules())['afterExpiry']!.enabled, isFalse);
      await after(0);
      expect((await generator().run()).created, 0);
      await after(2, enabled: false);
      expect((await generator().run(force: true)).created, 0);
      expect(await outbox(), isEmpty);
    });

    test('يولَّد في يومه المحدد فقط ومرة واحدة حتى لو تغيّر العدد', () async {
      await expiredSubscriber();
      await after(3);
      expect((await generator().run()).created, 0);
      await after(1);
      expect((await generator().run(force: true)).created, 0);

      await after(2);
      expect((await generator().run(force: true)).created, 1);
      final row = (await outbox()).single;
      expect(row['event_type'], 'afterExpiry');
      expect(row['kind'], 'reminder');
      expect((await generator().run(force: true)).created, 0);
      expect(await outbox(), hasLength(1));
    });

    test('التجديد قبل الإرسال يلغيه ولا يصل للبوابة', () async {
      await expiredSubscriber();
      await after(2);
      expect((await generator().run()).created, 1);

      await portal(expires: '2026-02-08T20:00:00');
      final tick = await WaDispatcher(
              db: env.db, clock: () => now, gateway: gateway)
          .tick(force: true);
      expect(tick.accepted, 0);
      expect(gateway.sent, isEmpty);
      final row = (await outbox()).single;
      expect(row['status'], 'cancelled');
    });

    test('بلا تجديد يصل للمرسل', () async {
      await expiredSubscriber();
      await after(2);
      expect((await generator().run()).created, 1);
      final tick = await WaDispatcher(
              db: env.db, clock: () => now, gateway: gateway)
          .tick(force: true);
      expect(tick.accepted, 1);
      expect(gateway.sent.single.eventType, 'afterExpiry');
    });
  });
}
