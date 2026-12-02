// تعليق/استئناف يدوي مؤكَّد من البوابة يسجَّل صامتاً بمركز الإشعارات؛ المزامنة العادية لا تسجّل.
@Tags(['integration'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/notification_center.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  void seed() {
    final s = AppState.i;
    s.notifier = (id, t, b, {String payload = ''}) async {};
    s.localState = {
      'customers': [],
      'transactions': [],
      'closedPeriods': [],
      'settings': <String, dynamic>{},
    };
    s.subs = [
      {
        'self': {'id': 'p1'},
        'customer': {'id': 'c1', 'displayValue': 'علي'},
      }
    ];
    s.notifications.load(const []);
  }

  test('الإجراء اليدوي يسجّل تعليقاً ثم استئنافاً مرة واحدة لكل تغيير حالة', () async {
    seed();
    final c = AppState.i.notifications;
    await AppState.i.setSubscriptionSuspended('p1', true, logName: '');
    expect(c.items.length, 1);
    expect(c.items.first.type, NotifType.suspended);
    expect(c.items.first.title, 'تم تعليق اشتراك');
    expect(c.items.first.body, contains('علي'));
    expect(c.items.first.link.kind, NotifKind.subscriber);
    expect(c.items.first.link.ref, 'p1');

    // نفس الحالة مرة ثانية: لا تغيّر → لا حدث
    await AppState.i.setSubscriptionSuspended('p1', true, logName: '');
    expect(c.items.length, 1);

    await AppState.i.setSubscriptionSuspended('p1', false, logName: '');
    expect(c.items.length, 2);
    expect(c.items.first.title, 'تم استئناف اشتراك');
  });

  test('تحديث الحالة من المزامنة (بلا logName) لا يسجّل شيئاً', () async {
    seed();
    await AppState.i.setSubscriptionSuspended('p1', true);
    await AppState.i.setSubscriptionSuspended('p1', false);
    expect(AppState.i.notifications.items, isEmpty);
  });

  test('النوع المعطَّل بالإعدادات لا يسجَّل', () async {
    seed();
    AppState.i.localState['settings'] = <String, dynamic>{
      'notifTypes': {'suspended': false}
    };
    await AppState.i.setSubscriptionSuspended('p1', true, logName: '');
    expect(AppState.i.notifications.items, isEmpty);
  });
}
