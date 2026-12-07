// مولّد بيانات اصطناعية كبيرة للأداء فقط: مشتركون، حركات مالية، ONT، إشعارات،
// وطابور واتساب. لا بيانات حقيقية ولا شبكة.
import 'dart:math';

import 'package:sqflite/sqflite.dart';

class DatasetInfo {
  const DatasetInfo({
    required this.subscribers,
    required this.transactions,
    required this.ontReadings,
    required this.notifications,
    required this.waMessages,
    required this.generationMs,
  });
  final int subscribers;
  final int transactions;
  final int ontReadings;
  final int notifications;
  final int waMessages;
  final double generationMs;
}

const List<String> _firstNames = [
  'محمد', 'أحمد', 'علي', 'حسين', 'فاطمة', 'زينب', 'مريم',
  'John', 'Sara', 'Omar', 'Noor', 'Hassan',
];
const List<String> _lastNames = [
  'الجبوري', 'العامري', 'الزيدي', 'التميمي', 'Al-Saadi', 'Hassan',
  'Kareem', 'Salih', 'Al-Maliki', 'Abbas',
];

String _stamp(int i) => DateTime.utc(2025, 1, 1)
    .add(Duration(minutes: i))
    .toIso8601String();

Future<DatasetInfo> generateSyntheticDataset(
  Database db, {
  required int subscribers,
  required int transactions,
  int ontReadings = 0,
  int notifications = 0,
  int waMessages = 0,
  int seed = 7,
}) async {
  final random = Random(seed);
  final watch = Stopwatch()..start();
  await db.transaction((txn) async {
    var batch = txn.batch();
    var pending = 0;
    Future<void> flush() async {
      await batch.commit(noResult: true);
      batch = txn.batch();
      pending = 0;
    }

    Future<void> maybeFlush() async {
      if (++pending % 1000 == 0) await flush();
    }

    for (var i = 0; i < subscribers; i++) {
      final id = 'C${i.toString().padLeft(6, '0')}';
      final name =
          '${_firstNames[i % _firstNames.length]} ${_lastNames[i % _lastNames.length]}';
      final portal = 'P${(100000 + i)}';
      batch.insert('subscribers', {
        'id': id,
        'portal_subscription_id': portal,
        'username': 'user$i',
        'name': name,
        'phone': '0770${i.toString().padLeft(7, '0')}',
        'opening_debt': (i % 5) * 1000.0,
        'ledger_adjust': 0.0,
        'ledger_version': 1,
        'legacy_debt': 0.0,
        'suspended': i % 17 == 0 ? 1 : 0,
        'legacy_seq': i,
        'raw_json': '{}',
        'created_at': _stamp(i),
        'updated_at': _stamp(i),
        'revision': 0,
      });
      batch.insert('portal_subscriptions', {
        'subscription_id': portal,
        'customer_id': 'PC$i',
        'username': 'user$i',
        'status': i % 7 == 0 ? 'Expired' : 'Active',
        'expires_at': _stamp(i + 500),
        'has_active_session': i % 3 == 0 ? 0 : 1,
        'plan_name': i % 2 == 0 ? 'Basic' : 'Plus',
        'raw_json': '{}',
        'synced_at': _stamp(i),
      });
      await maybeFlush();
    }

    for (var i = 0; i < transactions; i++) {
      final sub = 'C${random.nextInt(subscribers).toString().padLeft(6, '0')}';
      final portal = 'P${100000 + int.parse(sub.substring(1))}';
      final type = switch (i % 7) {
        0 => 'charge',
        1 => 'income',
        2 => 'waiver',
        3 => 'expense',
        4 => 'rebate',
        5 => 'activation_paid',
        _ => 'activation_debt',
      };
      final rowUid = 'ds:$i';
      final opId = 'dsop-$i';
      final amount = ((random.nextInt(50) + 1) * 500).toDouble();
      final kind = switch (type) {
        'income' || 'activation_paid' => 'payment',
        'charge' => 'charge',
        'waiver' => 'waiver',
        'expense' => 'expense',
        'rebate' => 'rebate',
        _ => 'debtActivation',
      };
      batch.insert('transactions', {
        'row_uid': rowUid,
        'legacy_seq': i,
        'origin': 'legacy',
        'id': '$i',
        'op_id': opId,
        'kind': kind,
        'raw_type': type,
        'amount': amount,
        'occurred_at_raw': _stamp(i),
        'occurred_at_utc': _stamp(i),
        'subscriber_id': type == 'expense' || type == 'rebate' ? null : sub,
        'portal_subscription_id':
            type == 'expense' || type == 'rebate' ? null : portal,
        'source': i % 2 == 0 ? 'local' : 'portal',
        'description': 'حركة اصطناعية $i',
        'category': type == 'expense' ? 'نقل' : null,
        'raw_json':
            '{"id":"$i","opId":"$opId","createdAt":"${_stamp(i)}"}',
        'created_at': _stamp(i),
      });
      if (kind == 'payment') {
        batch.insert('payments', {'transaction_uid': rowUid});
      } else if (kind == 'expense') {
        batch.insert('expenses', {'transaction_uid': rowUid, 'category': 'نقل'});
      } else if (kind == 'rebate') {
        batch.insert('rebates',
            {'transaction_uid': rowUid, 'rebate_month': '2025-0${(i % 9) + 1}'});
      }
      await maybeFlush();
    }

    for (var i = 0; i < ontReadings; i++) {
      final sub = 'C${random.nextInt(subscribers).toString().padLeft(6, '0')}';
      batch.insert('ont_readings', {
        'subscriber_id': sub,
        'username': 'user${int.parse(sub.substring(1))}',
        'device_key': 's:SN${i % 500}',
        'status': 'Up',
        'rx_power': -18.0 - (i % 12),
        'read_at': _stamp(i),
        'source': 'sync',
        'valid': 1,
      });
      await maybeFlush();
    }

    for (var i = 0; i < notifications; i++) {
      batch.insert('notification_log', {
        'id': 'n$i',
        'kind': i % 3 == 0 ? 'finance' : 'issue',
        'ref': 'R${i % 1000}',
        'title': 'إشعار $i',
        'body': 'نص اصطناعي',
        'event_key': 'e$i',
        'type': 'sync',
        'at': _stamp(i),
        'state': i % 4 == 0 ? 'resolved' : 'open',
      });
      await maybeFlush();
    }

    for (var i = 0; i < waMessages; i++) {
      batch.insert('wa_outbox', {
        'op_id': 'wa-$i',
        'kind': i % 2 == 0 ? 'reminder' : 'operation',
        'payload_json': '{"i":$i}',
        'status': i % 5 == 0 ? 'sent' : 'queued',
        'rejected': 0,
        'subscriber_id': 'C${(i % subscribers).toString().padLeft(6, '0')}',
        'event_type': i % 2 == 0 ? 'debtReminder' : 'paymentConfirmation',
        'scheduled_at': _stamp(i),
        'created_at': _stamp(i),
        'updated_at': _stamp(i),
        'attempts': 0,
        'business_key': 'wa-bk-$i',
      });
      await maybeFlush();
    }
    await flush();
  });
  watch.stop();
  return DatasetInfo(
    subscribers: subscribers,
    transactions: transactions,
    ontReadings: ontReadings,
    notifications: notifications,
    waMessages: waMessages,
    generationMs: watch.elapsedMicroseconds / 1000,
  );
}
