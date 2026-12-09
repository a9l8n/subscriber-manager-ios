// الإشعارات بعد إغلاق التطبيق وإعادة تشغيله على قاعدة حقيقية: التوقيت الأصلي ثابت.
@Tags(['integration'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/core/notif_time.dart';
import 'package:wakeel_app/core/trusted_clock.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/ftth_api.dart';
import 'package:wakeel_app/services/notification_center.dart';

DateTime _u(String s) => DateTime.parse(s).toUtc();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await initializeDateFormatting('ar');
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  tearDown(TrustedClock.reset);

  AppState open(String db) {
    final s = AppState.forTest(
        api: FtthApi(client: MockClient((_) async => http.Response('{}', 404))),
        dbName: db);
    s.notifier = (id, t, b, {String payload = ''}) async {};
    return s;
  }

  test('الاكتشاف والوقوع يبقيان بعد إعادة التشغيل، والمزامنة لا تحرّكهما', () async {
    SharedPreferences.setMockInitialValues({});
    final db = 'notif_${DateTime.now().microsecondsSinceEpoch}.db';
    var now = _u('2026-12-09T08:00:00Z');
    TrustedClock.reset(device: () => now);

    final first = open(db);
    await first.loadLocal();
    const link = NotifLink(NotifKind.ticket, 'T-9');
    first.logActivity('تذكرة صيانة جديدة', 'عطل',
        type: NotifType.ticket,
        link: link,
        eventKey: 'new',
        occurredAt: _u('2026-12-09T05:30:00Z'));
    first.logActivity('نجح تجديد', 'س',
        type: NotifType.finance,
        link: const NotifLink(NotifKind.operation, 'op1'),
        eventKey: 'a');
    await Future<void>.delayed(const Duration(milliseconds: 1500));

    // إغلاق وإعادة تشغيل بعد 9 ساعات؛ نفس الحدث يُكتشف ثانية بالمزامنة
    now = _u('2026-12-09T17:00:00Z');
    final second = open(db);
    await second.loadLocal();
    final items = second.notifications.items;
    expect(items, hasLength(2));
    final ticket = items.firstWhere((e) => e.link.ref == 'T-9');
    expect(ticket.at, _u('2026-12-09T08:00:00Z'));
    expect(ticket.occurredAt, _u('2026-12-09T05:30:00Z'));
    expect(NotifTime.relative(ticket.eventTime, TrustedClock.now()),
        'قبل 11 ساعة');
    expect(NotifTime.absolute(ticket.eventTime), '2026/12/09 8:30 ص');

    second.notifications.record(
        link: link,
        title: 'تذكرة صيانة جديدة',
        body: 'عطل',
        eventKey: 'new',
        type: NotifType.ticket);
    expect(second.notifications.byId(ticket.id)!.at, _u('2026-12-09T08:00:00Z'));
    expect(second.notifications.byId(ticket.id)!.eventTime,
        _u('2026-12-09T05:30:00Z'));
  });
}
