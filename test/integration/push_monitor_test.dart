@Tags(['integration'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/server/background_monitor.dart';
import 'package:wakeel_app/server/push/push_service.dart';

import '../support/relational_env.dart';

/// مرسل وهمي: لا إشعار حقيقي.
class _FakeSender implements PushSender {
  final List<PushMessage> sent = [];
  PushResult result = PushResult.sent;

  @override
  Future<PushResult> send(PushMessage message) async {
    if (result == PushResult.sent) sent.add(message);
    return result;
  }
}

void main() {
  late RelationalEnv env;
  late _FakeSender sender;
  late PushService push;
  final now = DateTime.utc(2026, 1, 10, 12);

  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
    sender = _FakeSender();
    push = PushService(db: env.db, clock: () => now, sender: sender);
  });

  tearDown(() => env.tearDown());

  Future<void> device(String id, {String status = 'active'}) =>
      env.db.insert('api_devices', {
        'device_id': id,
        'name': id,
        'platform': 'test',
        'role': 'manager',
        'status': status,
        'created_at': now.toIso8601String(),
      });

  Future<void> portal(String expires) => env.db.insert('portal_subscriptions',
      {'subscription_id': 'S-1', 'expires_at': expires, 'raw_json': '{}'});

  test('الحدث يصل كل جهاز مرة واحدة وبحمولة بلا بيانات', () async {
    await device('d1');
    await device('d2');
    await push.register('d1', 't1');
    await push.register('d2', 't2');
    expect(await push.raise(PushCategory.backupResult, 'e1', ref: 'b1'), 2);
    expect(await push.raise(PushCategory.backupResult, 'e1', ref: 'b1'), 0);
    expect((await push.deliver()).sent, 2);
    expect((await push.deliver()).sent, 0);
    expect(sender.sent.first.data,
        {'category': 'backup_result', 'route': 'backups', 'ref': 'b1'});
  });

  test('رمز منقول وجهاز ملغى وفئة متوقفة ورمز غير صالح', () async {
    await device('d1');
    await device('d2');
    await push.register('d1', 't');
    await push.register('d2', 't');
    expect(await env.db.query('push_tokens'), hasLength(1));

    await push.setCategoryEnabled(PushCategory.stockAlert, false);
    expect(await push.raise(PushCategory.stockAlert, 's'), 0);

    expect(await push.raise(PushCategory.serverStatus, 'a'), 1);
    await env.db.update('api_devices', {'status': 'revoked'},
        where: 'device_id = ?', whereArgs: ['d2']);
    await push.deliver();
    expect(sender.sent, isEmpty);

    await env.db.update('api_devices', {'status': 'active'},
        where: 'device_id = ?', whereArgs: ['d2']);
    await push.raise(PushCategory.serverStatus, 'b');
    sender.result = PushResult.invalidToken;
    await push.deliver();
    expect(await env.db.query('push_tokens'), isEmpty);
  });

  test('فشل مؤقت يعاد حتى حد المحاولات', () async {
    await device('d1');
    await push.register('d1', 't1');
    await push.raise(PushCategory.serverStatus, 'a');
    sender.result = PushResult.retry;
    for (var i = 0; i < PushService.maxAttempts; i++) {
      await push.deliver();
    }
    expect((await env.db.query('push_queue')).single['status'], 'failed');
  });

  test('المراقبة تكتشف التفعيل الخارجي وتنبّه مرة واحدة بلا أثر مالي',
      () async {
    await device('d1');
    await push.register('d1', 't1');
    await portal('2026-01-12T00:00:00Z');
    final monitor =
        BackgroundMonitor(db: env.db, clock: () => now, push: push);
    await monitor.tick(); // اللقطة الأولى وتنبيه قرب الانتهاء
    await env.db.update(
        'portal_subscriptions', {'expires_at': '2026-02-12T00:00:00Z'});
    final before = (await env.db.query('transactions')).length;
    await monitor.tick();
    await monitor.tick();
    expect(monitor.lastError, isNull);
    // إشعار تشغيل السيرفر مرة واحدة ثم أحداث البيانات.
    expect([for (final m in sender.sent) m.category], [
      PushCategory.serverStatus,
      PushCategory.subscriptionExpiring,
      PushCategory.externalActivation,
    ]);
    expect((await env.db.query('transactions')).length, before);
  });

  test('العكس والتصحيح يرفعان تنبيهاً مالياً واحداً بلا مبلغ', () async {
    await device('d1');
    await push.register('d1', 't1');
    for (final (id, kind) in [('r1', 'reversal'), ('p1', 'payment')]) {
      await env.db.insert('operations', {
        'op_id': id,
        'kind': kind,
        'status': 'committed',
        'source': 'test',
        'amount': 5000,
        'payload_hash': 'h',
        'created_at': now.toIso8601String(),
        'committed_at': now.toIso8601String(),
      });
    }
    expect(await push.collect(), 1);
    expect(await push.collect(), 0);
    await push.deliver();
    expect(sender.sent.single.data, {
      'category': 'financial_alert',
      'route': 'finance/operations',
      'ref': 'r1',
    });
  });

  test('الاحتياطي والمُسيَّج لا يكتبان', () async {
    await portal('2026-01-12T00:00:00Z');
    await BackgroundMonitor(
            db: env.db, clock: () => now, push: push, primary: false)
        .tick();
    await BackgroundMonitor(
        db: env.db,
        clock: () => now,
        push: push,
        mayWrite: () async => false).tick();
    expect(await env.db.query('external_activation_snapshot'), isEmpty);
  });
}
