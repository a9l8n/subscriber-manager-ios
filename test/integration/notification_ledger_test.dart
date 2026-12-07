// M7: منع تكرار الإشعارات ودورة حياتها.
@Tags(['integration'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/notifications/notification_ledger.dart';

import '../support/relational_env.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late RelationalEnv env;
  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
  });
  tearDown(() => env.tearDown());

  Future<({String id, bool created})> record(
    NotificationLedger ledger, {
    String id = 'n1',
    String ref = 'S1',
    String eventKey = 'debt',
  }) =>
      ledger.record(
        id: id,
        kind: 'finance',
        ref: ref,
        title: 'عنوان',
        body: 'نص',
        eventKey: eventKey,
        type: 'finance',
        at: '2026-01-01T00:00:00Z',
      );

  test('نفس الحدث لا يتكرر', () async {
    final ledger = NotificationLedger(db: env.db);
    final first = await record(ledger);
    final second = await record(ledger, id: 'n2');
    expect(first.created, isTrue);
    expect(second.created, isFalse);
    expect(second.id, 'n1');
    expect(await env.db.query('notification_log'), hasLength(1));
  });

  test('مرجع أو مفتاح حدث مختلف = إشعار جديد', () async {
    final ledger = NotificationLedger(db: env.db);
    await record(ledger);
    await record(ledger, id: 'n2', ref: 'S2');
    await record(ledger, id: 'n3', eventKey: 'other');
    expect(await env.db.query('notification_log'), hasLength(3));
  });

  test('دورة الحياة: open ثم resolved ثم لا تغيير', () async {
    final ledger = NotificationLedger(db: env.db);
    await record(ledger);
    await ledger.resolve('n1');
    var row = (await env.db.query('notification_log')).single;
    expect(row['state'], 'resolved');
    expect(row['resolved_at'], isNotNull);

    await ledger.resolve('n1'); // idempotent
    row = (await env.db.query('notification_log')).single;
    expect(row['state'], 'resolved');

    await expectLater(ledger.dismiss('n1'), throwsStateError);
    expect(await ledger.all(state: 'open'), isEmpty);
  });

  test('dismissed لا تُفتح من جديد', () async {
    final ledger = NotificationLedger(db: env.db);
    await record(ledger);
    await ledger.dismiss('n1');
    await expectLater(ledger.resolve('n1'), throwsStateError);
  });
}
