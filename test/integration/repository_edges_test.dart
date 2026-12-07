// M2: حالات الحواف للمستودعات — قاعدة فارغة، سجلات مفقودة/يتيمة، تكرار تاريخي،
// قيم تالفة، ترتيب حتمي، واتساق القراءة عبر الجداول.
@Tags(['integration'])
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/adapters/legacy_state_projector.dart';
import 'package:wakeel_app/data/operations/operation_id.dart';
import 'package:wakeel_app/data/repositories/audit_repository.dart';
import 'package:wakeel_app/data/repositories/closed_period_repository.dart';
import 'package:wakeel_app/data/repositories/debt_repository.dart';
import 'package:wakeel_app/data/repositories/ledger_repository.dart';
import 'package:wakeel_app/data/repositories/notification_repository.dart';
import 'package:wakeel_app/data/repositories/ont_repository.dart';
import 'package:wakeel_app/data/repositories/operation_repository.dart';
import 'package:wakeel_app/data/repositories/owner_repository.dart';
import 'package:wakeel_app/data/repositories/settings_repository.dart';
import 'package:wakeel_app/data/repositories/subscriber_repository.dart';
import 'package:wakeel_app/data/repositories/whatsapp_repository.dart';

import '../support/relational_env.dart';

Map<String, Object?> _subRow(String id, {int seq = 0}) => {
      'id': id,
      'legacy_seq': seq,
      'raw_json': '{}',
      'created_at': '',
      'updated_at': '',
    };

Map<String, Object?> _txRow({
  required String rowUid,
  int seq = 0,
  String id = '',
  String opId = '',
  Object? amount = 1000.0,
  String source = 'local',
  String? subscriberId,
  String origin = 'legacy',
  String rawJson = '{}',
}) =>
    {
      'row_uid': rowUid,
      'legacy_seq': seq,
      'origin': origin,
      'id': id,
      'op_id': opId,
      'kind': 'payment',
      'raw_type': 'income',
      'amount': amount,
      'source': source,
      if (subscriberId != null) 'subscriber_id': subscriberId,
      'raw_json': rawJson,
      'created_at': '2026-01-01',
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late RelationalEnv env;
  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
  });
  tearDown(() => env.tearDown());

  test('قاعدة فارغة: كل المستودعات ترجع نتائج فارغة بلا استثناء', () async {
    await env.read((s) async {
      expect(await const SubscriberRepository().all(s), isEmpty);
      expect(await const SubscriberRepository().portalSubscriptions(s), isEmpty);
      expect(await const LedgerRepository().allTransactions(s), isEmpty);
      expect(await const LedgerRepository().payments(s), isEmpty);
      expect(await const DebtRepository().basis(s), isEmpty);
      expect(await const OwnerRepository().entries(s), isEmpty);
      expect(await const ClosedPeriodRepository().all(s), isEmpty);
      expect(await const OperationRepository().all(s), isEmpty);
      expect(await const OntRepository().latest(s), isEmpty);
      expect(await const WhatsappRepository().servers(s), isEmpty);
      expect(await const NotificationRepository().log(s), isEmpty);
      expect(await const AuditRepository().corrections(s), isEmpty);
      expect(await const SettingsRepository().asMap(s), isEmpty);
    });
  });

  test('سجل مفقود/يتيم: الحركة تُقرأ ويُبلغ عنها، والمفتاح الأجنبي يمنع الامتداد', () async {
    await env.db.insert('subscribers', _subRow('C1'));
    await env.db.insert('transactions',
        _txRow(rowUid: 'tx-ghost', subscriberId: 'GHOST', seq: 1));

    final rows = await env.read((s) => const LedgerRepository().allTransactions(s));
    expect(rows, hasLength(1));
    expect(rows.single.subscriberId, 'GHOST');

    final orphans = await env
        .read((s) => const LedgerRepository().orphanSubscriberTransactions(s));
    expect(orphans, hasLength(1));
    expect(orphans.single['subscriber_id'], 'GHOST');

    await expectLater(
      env.db.insert('payments', {'transaction_uid': 'missing'}),
      throwsA(isA<DatabaseException>()),
    );
  });

  test('تكرار تاريخي: الصفوف تبقى، والهوية واحدة، والجديد الفريد يُمنع', () async {
    await env.db.insert('transactions',
        _txRow(rowUid: 'dup-1', id: 'A', opId: 'dup-op', seq: 1));
    await env.db.insert('transactions',
        _txRow(rowUid: 'dup-2', id: 'B', opId: 'dup-op', seq: 2));

    final rows = await env.read((s) => const LedgerRepository().allTransactions(s));
    expect(rows.map((r) => r.rowUid), ['dup-1', 'dup-2']);
    expect(
        rows
            .map((r) => OperationId.identityOf({'opId': r.opId, 'id': r.id}))
            .toSet(),
        {'op:dup-op'});

    final groups =
        await env.read((s) => const LedgerRepository().duplicateOpIds(s));
    expect(groups, hasLength(1));
    expect(groups.single['op_id'], 'dup-op');
    expect(groups.single['n'], 2);

    await expectLater(
      env.db.insert('transactions',
          _txRow(rowUid: 'dup-new', opId: 'dup-op', origin: 'new')),
      throwsA(isA<DatabaseException>()),
    );
  });

  test('قيم تالفة: لا تُحوَّل إلى صفر بصمت', () async {
    await env.db.insert('transactions',
        _txRow(rowUid: 'bad-1', amount: 'abc', rawJson: '{"amount":"abc"}'));

    final malformed =
        await env.read((s) => const LedgerRepository().malformedAmounts(s));
    expect(malformed, hasLength(1));
    expect(malformed.single['amount'], 'abc');
    expect(malformed.single['stored_type'], 'text');

    final row = await env
        .read((s) => const LedgerRepository().byRowUid(s, 'bad-1'));
    expect(row!.amountOrNull, isNull);
    expect(row.amountRaw, 'abc');

    final projected =
        await env.read((s) => const LegacyStateProjector().project(s));
    final txs = (projected['transactions'] as List).cast<Map>();
    expect(txs.single['amount'], 'abc');
  });

  test('ترتيب حتمي مهما كان ترتيب الإدراج', () async {
    for (final seq in [2, 0, 1]) {
      await env.db.insert('transactions',
          _txRow(rowUid: 'tx-$seq', seq: seq, id: 'T$seq'));
    }
    final rows = await env.read((s) => const LedgerRepository().allTransactions(s));
    expect(rows.map((r) => r.legacySeq), [0, 1, 2]);
  });

  test('جلسة القراءة تعطي لقطة متسقة عبر الجداول', () async {
    await env.db.insert('settings',
        {'key': 'baseline', 'value_json': '1', 'updated_at': 'now'});
    final writer = await env.openIndependent();
    addTearDown(writer.close);

    final snapshotTaken = Completer<void>();
    final writerDone = Completer<void>();
    final reader = env.read((s) async {
      final before = await const SettingsRepository().all(s);
      snapshotTaken.complete();
      await writerDone.future;
      final during = await const SettingsRepository().all(s);
      return (before: before.length, during: during.length);
    });

    await snapshotTaken.future;
    await writer.insert('settings',
        {'key': 'during', 'value_json': '2', 'updated_at': 'now'});
    writerDone.complete();

    final result = await reader;
    expect(result.before, 1);
    expect(result.during, 1, reason: 'ظهرت كتابة خارجية داخل جلسة القراءة');
    final after = await env.read((s) => const SettingsRepository().all(s));
    expect(after, hasLength(2));
  });
}
