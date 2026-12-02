// تعليق/استئناف يدوي مؤكَّد من البوابة يسجَّل صامتاً بمركز الإشعارات؛ المزامنة العادية لا تسجّل.
// الحفظ فعلي على قاعدة sqlite مؤقتة (نفس أسلوب باقي اختبارات التكامل).
@Tags(['integration'])
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/ftth_api.dart';
import 'package:wakeel_app/services/notification_center.dart';

int _n = 0;

Future<String> _seed(Map<String, dynamic> state) async {
  final name = 'susp_${DateTime.now().microsecondsSinceEpoch}_${_n++}.db';
  final path = '${await getDatabasesPath()}/$name';
  final db = await openDatabase(path, version: 1);
  await db.execute(
      'CREATE TABLE IF NOT EXISTS app_state (id TEXT PRIMARY KEY, json TEXT NOT NULL, updated_at TEXT NOT NULL)');
  await db.insert('app_state', {
    'id': 'app',
    'json': jsonEncode(state),
    'updated_at': DateTime.now().toUtc().toIso8601String(),
  });
  await db.close();
  return name;
}

Future<AppState> _open({Map<String, dynamic>? settings}) async {
  final db = await _seed({
    'customers': [],
    'transactions': [],
    'closedPeriods': [],
    'settings': settings ?? <String, dynamic>{},
  });
  final s = AppState.forTest(
      api: FtthApi(client: MockClient((r) async => http.Response('{}', 404))),
      dbName: db);
  s.notifier = (id, t, b, {String payload = ''}) async {};
  await s.loadLocal();
  s.subs = [
    {
      'self': {'id': 'p1'},
      'customer': {'id': 'c1', 'displayValue': 'علي'},
    }
  ];
  s.notifications.load(const []);
  return s;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await initializeDateFormatting('en');
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('الإجراء اليدوي يسجّل تعليقاً ثم استئنافاً مرة واحدة لكل تغيير حالة', () async {
    final s = await _open();
    final c = s.notifications;
    await s.setSubscriptionSuspended('p1', true, logName: '');
    expect(c.items.length, 1);
    expect(c.items.first.type, NotifType.suspended);
    expect(c.items.first.title, 'تم تعليق اشتراك');
    expect(c.items.first.body, contains('علي'));
    expect(c.items.first.link.kind, NotifKind.subscriber);
    expect(c.items.first.link.ref, 'p1');

    // نفس الحالة مرة ثانية: لا تغيّر → لا حدث
    await s.setSubscriptionSuspended('p1', true, logName: '');
    expect(c.items.length, 1);

    await s.setSubscriptionSuspended('p1', false, logName: '');
    expect(c.items.length, 2);
    expect(c.items.first.title, 'تم استئناف اشتراك');
  });

  test('تحديث الحالة من المزامنة (بلا logName) لا يسجّل شيئاً', () async {
    final s = await _open();
    await s.setSubscriptionSuspended('p1', true);
    await s.setSubscriptionSuspended('p1', false);
    expect(s.notifications.items, isEmpty);
  });

  test('النوع المعطَّل بالإعدادات لا يسجَّل', () async {
    final s = await _open(settings: {
      'notifTypes': {'suspended': false}
    });
    await s.setSubscriptionSuspended('p1', true, logName: '');
    expect(s.notifications.items, isEmpty);
  });
}
