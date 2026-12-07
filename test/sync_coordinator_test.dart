// اختبارات SyncCoordinator بساعة افتراضية (fake_async) ومنفّذ وهمي: بلا إنترنت حقيقي ولا اعتماد على سرعة الجهاز.
//   flutter test test/sync_coordinator_test.dart
import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wakeel_app/services/ftth_api.dart';
import 'package:wakeel_app/services/notification_service.dart';
import 'package:wakeel_app/services/sync_coordinator.dart';

class MockPort implements SyncPort {
  @override
  String? partnerId = 'p1';
  @override
  DateTime? lastRefreshAt;
  @override
  int portalVersion = 0;
  @override
  bool lastSyncFailed = false;

  final DateTime Function() now;
  MockPort(this.now);

  int refreshCalls = 0;
  final List<bool> refreshSilent = [];
  final List<bool> ticketForce = [];
  final List<bool> fatForce = [];
  bool nextFails = false;
  bool bumpVersion = false;

  @override
  Future<void> refresh({bool silent = false}) async {
    refreshCalls++;
    refreshSilent.add(silent);
    if (nextFails) {
      lastSyncFailed = true;
      return;
    }
    lastSyncFailed = false;
    lastRefreshAt = now();
    if (bumpVersion) portalVersion++;
  }

  @override
  Future<void> syncTickets({bool force = false}) async => ticketForce.add(force);
  @override
  Future<void> syncFats({bool force = false}) async => fatForce.add(force);
}

class H {
  final FakeAsync async;
  late final MockPort port;
  late final SyncCoordinator c;
  final net = StreamController<List<ConnectivityResult>>.broadcast(sync: true);
  final DateTime t0 = DateTime(2026, 12, 1, 12);
  Set<String> delivered = {};
  H(this.async) {
    DateTime now() => t0.add(async.elapsed);
    port = MockPort(now);
    c = SyncCoordinator.forTest(
      port: port,
      now: now,
      connectivity: () => net.stream,
      delivered: () async {
        final d = delivered;
        delivered = {};
        return d;
      },
    );
  }
  void elapse(Duration d) {
    async.elapse(d);
    async.flushMicrotasks();
  }

  void dispose() {
    c.stop();
    net.close();
  }
}

void sim(String name, void Function(H h) body) {
  test(name, () {
    fakeAsync((async) {
      final h = H(async);
      body(h);
      h.dispose();
    });
  });
}

Duration mins(int n) => Duration(minutes: n);
Duration secs(int n) => Duration(seconds: n);

void main() {
  setUpAll(() => TestWidgetsFlutterBinding.ensureInitialized());

  group('جلسة بوابة FTTH', () {
    setUp(() {
      FlutterSecureStorage.setMockInitialValues({
        'ftth_user': 'fixture-user',
        'ftth_pass': 'fixture-password',
      });
    });

    test('قراءات متزامنة تشترك في طلب تسجيل دخول واحد', () async {
      final pending = Completer<http.Response>();
      final started = Completer<void>();
      var logins = 0;
      final api = FtthApi(client: MockClient((request) async {
        if (request.url.path.endsWith('/token')) {
          if (++logins == 1) started.complete();
          return pending.future;
        }
        expect(request.headers['Authorization'], 'Bearer fixture-token');
        return http.Response('{"model":{"balance":10}}', 200);
      }));

      final wallet = Future.wait([api.walletBalance('1'), api.walletBalance('1')]);
      await started.future;
      pending.complete(http.Response('{"access_token":"fixture-token"}', 200));
      expect(await wallet, [10, 10]);
      expect(logins, 1);
    });

    test('رد تسجيل دخول قديم لا يعيد الجلسة بعد الخروج', () async {
      final pending = Completer<http.Response>();
      final started = Completer<void>();
      final api = FtthApi(client: MockClient((request) {
        expect(request.url.path, endsWith('/token'));
        started.complete();
        return pending.future;
      }));

      final restoring = api.restoreSession();
      await started.future;
      await api.logout();
      pending.complete(http.Response('{"access_token":"old-fixture-token"}', 200));
      expect(await restoring, isFalse);
      expect(await api.savedUser(), isNull);
      await expectLater(api.walletBalance('1'), throwsA(isA<FtthApiException>()));
    });
  });

  tearDown(() => NotificationService.onPayload = null);

  group('الفتح والجدولة', () {
    sim('فتح التطبيق لا يطلب API: البيانات المحلية تظهر أولاً ثم أول مزامنة بعد 3 دقائق', (h) {
      h.c.start();
      expect(h.port.refreshCalls, 0, reason: 'لا طلب شبكة عند الفتح');
      h.elapse(const Duration(minutes: 2, seconds: 59));
      expect(h.port.refreshCalls, 0);
      h.elapse(secs(1));
      expect(h.port.refreshCalls, 1);
      expect(h.port.refreshSilent.single, isTrue, reason: 'المزامنة الدورية صامتة');
      expect(h.port.ticketForce, [false]);
      expect(h.port.fatForce, [false]);
    });

    test('markCacheShown يسجّل ظهور البيانات مرة واحدة', () {
      SyncStats.markCacheShown();
      final first = SyncStats.coldToDataMs;
      expect(first, isNotNull);
      SyncStats.markCacheShown();
      expect(SyncStats.coldToDataMs, first);
    });

    sim('التباطؤ التدريجي 3 ثم 5 ثم 8 ثم 12 دقيقة عند عدم التغيّر', (h) {
      h.c.start();
      expect(h.c.currentInterval, mins(3));
      h.elapse(mins(3));
      expect(h.c.quietStep, 1);
      expect(h.c.currentInterval, mins(5));
      h.elapse(mins(5));
      expect(h.c.quietStep, 2);
      expect(h.c.currentInterval, mins(8));
      h.elapse(mins(8));
      expect(h.c.quietStep, 3);
      expect(h.c.currentInterval, mins(12));
      h.elapse(mins(12));
      expect(h.c.quietStep, 3, reason: 'لا يتجاوز 12 دقيقة');
      expect(h.port.refreshCalls, 4);
    });

    sim('ظهور تغيير يعيد الفاصل إلى 3 دقائق', (h) {
      h.c.start();
      h.elapse(mins(3));
      expect(h.c.quietStep, 1);
      h.port.bumpVersion = true;
      h.elapse(mins(5));
      expect(h.c.quietStep, 0);
      expect(h.c.currentInterval, mins(3));
    });

    sim('صفحة التذاكر: الفاصل لا يزيد عن 3 دقائق', (h) {
      h.c.start();
      h.elapse(mins(3));
      h.elapse(mins(5));
      h.elapse(mins(8));
      expect(h.c.currentInterval, mins(12));
      h.c.setFocus('tickets');
      expect(h.c.currentInterval, mins(3));
      expect(h.port.ticketForce.isNotEmpty, isTrue);
    });
  });

  group('منع تكرار الطلبات', () {
    sim('صلاحية 60 ثانية: طلب ثانٍ قبلها يُتخطّى', (h) {
      h.port.lastRefreshAt = h.t0; // بيانات طازجة
      final skippedBefore = SyncStats.skipped;
      unawaited(h.c.syncPortal());
      h.async.flushMicrotasks();
      expect(h.port.refreshCalls, 0);
      expect(SyncStats.skipped, skippedBefore + 1);
      h.elapse(secs(61));
      unawaited(h.c.syncPortal());
      h.async.flushMicrotasks();
      expect(h.port.refreshCalls, 1);
    });

    sim('force يتجاوز الصلاحية (طلب المستخدم أو الإشعار)', (h) {
      h.port.lastRefreshAt = h.t0;
      unawaited(h.c.syncPortal(force: true));
      h.async.flushMicrotasks();
      expect(h.port.refreshCalls, 1);
    });

    sim('بلا حساب مربوط (partnerId=null) لا يوجد أي طلب حتى مع force', (h) {
      h.port.partnerId = null;
      unawaited(h.c.syncPortal(force: true));
      h.async.flushMicrotasks();
      expect(h.port.refreshCalls, 0);
    });
  });

  group('انقطاع الإنترنت وعودته', () {
    sim('بعد عودة الاتصال: مزامنة واحدة بعد ثانيتين فقط', (h) {
      h.c.start();
      h.net.add([ConnectivityResult.none]);
      h.elapse(secs(10));
      expect(h.port.refreshCalls, 0, reason: 'بلا اتصال لا طلبات');
      final rc = SyncStats.reconnects;
      h.net.add([ConnectivityResult.wifi]);
      h.elapse(const Duration(milliseconds: 1900));
      expect(h.port.refreshCalls, 0);
      h.elapse(const Duration(milliseconds: 100));
      expect(h.port.refreshCalls, 1);
      expect(SyncStats.reconnects, rc + 1);
      // تغيّر شبكة آخر بدون انقطاع وبدون فشل سابق: لا مزامنة إضافية
      h.net.add([ConnectivityResult.mobile]);
      h.elapse(secs(5));
      expect(h.port.refreshCalls, 1);
    });

    sim('بعد فشل مزامنة سابقة: أي اتصال جديد يحفّز مزامنة حتى بلا انقطاع', (h) {
      h.port.lastSyncFailed = true;
      h.c.start();
      h.net.add([ConnectivityResult.wifi]);
      h.elapse(secs(3));
      expect(h.port.refreshCalls, 1);
    });

    sim('تذبذب الاتصال يؤخر التحديث حتى تستقر الشبكة', (h) {
      h.c.start();
      h.net.add([ConnectivityResult.none]);
      h.net.add([ConnectivityResult.wifi]);
      h.elapse(secs(1));
      h.net.add([ConnectivityResult.none]);
      h.elapse(secs(2));
      expect(h.port.refreshCalls, 0);
      h.net.add([ConnectivityResult.mobile]);
      h.elapse(secs(2));
      expect(h.port.refreshCalls, 1);
    });

    sim('فشل المزامنة: إعادة محاولة واحدة بعد 30 ثانية', (h) {
      h.port.nextFails = true;
      h.c.start();
      h.elapse(mins(3));
      expect(h.port.refreshCalls, 1);
      h.elapse(const Duration(seconds: 29));
      expect(h.port.refreshCalls, 1);
      h.elapse(secs(1));
      expect(h.port.refreshCalls, 2);
      // الفشل لا يزيد التباطؤ
      expect(h.c.quietStep, 0);
    });

    sim('عودة الاتصال قبل بدء المنسّق/بعد إيقافه لا تفعل شيئاً', (h) {
      h.net.add([ConnectivityResult.none]);
      h.net.add([ConnectivityResult.wifi]);
      h.elapse(secs(5));
      expect(h.port.refreshCalls, 0);
    });
  });

  group('فحص الإنترنت (إيقاف واستئناف المزامنة)', () {
    sim('أثناء الفحص: المؤقت لا يزامن، وعند الانتهاء مزامنة واحدة فقط', (h) {
      h.c.start();
      h.c.holdForDiagnostics();
      expect(h.c.diagHeld, isTrue);
      h.elapse(mins(3));
      h.elapse(mins(3));
      expect(h.port.refreshCalls, 0, reason: 'لا تداخل مع القياس');
      h.c.releaseDiagnostics();
      h.async.flushMicrotasks();
      expect(h.port.refreshCalls, 1);
      expect(h.c.diagHeld, isFalse);
    });

    sim('عودة الاتصال أثناء الفحص تُؤجَّل', (h) {
      h.c.start();
      h.c.holdForDiagnostics();
      h.net.add([ConnectivityResult.none]);
      h.net.add([ConnectivityResult.wifi]);
      h.elapse(secs(10));
      expect(h.port.refreshCalls, 0);
    });

    sim('فحصان متداخلان: يبقى الإيقاف حتى ينتهي الأخير', (h) {
      h.c.start();
      h.c.holdForDiagnostics();
      h.c.holdForDiagnostics();
      h.c.releaseDiagnostics();
      expect(h.c.diagHeld, isTrue);
      h.elapse(mins(3));
      expect(h.port.refreshCalls, 0);
      h.c.releaseDiagnostics();
      h.async.flushMicrotasks();
      expect(h.port.refreshCalls, 1);
    });

    sim('الضغط على إشعار (نية المستخدم) لا يتأثر بإيقاف الفحص', (h) {
      h.c.holdForDiagnostics();
      h.c.onNotificationPayload('sync:portal');
      h.async.flushMicrotasks();
      expect(h.port.refreshCalls, 1);
    });

    sim('release بلا hold لا يكسر العدّاد', (h) {
      h.c.releaseDiagnostics();
      h.c.releaseDiagnostics();
      expect(h.c.diagHeld, isFalse);
      h.c.holdForDiagnostics();
      expect(h.c.diagHeld, isTrue);
    });
  });

  group('الإشعارات والمزامنة المرتبطة بها', () {
    sim('sync:tickets يحدّث التذاكر فقط وبـ force', (h) {
      h.c.onNotificationPayload('sync:tickets');
      h.async.flushMicrotasks();
      expect(h.port.ticketForce, [true]);
      expect(h.port.refreshCalls, 0);
      expect(h.port.fatForce, isEmpty);
    });

    sim('sync:fats يحدّث البوابة ثم الفات', (h) {
      h.c.onNotificationPayload('sync:fats');
      h.async.flushMicrotasks();
      expect(h.port.refreshCalls, 1);
      expect(h.port.fatForce, [true]);
      expect(h.port.ticketForce, isEmpty);
    });

    sim('sync:portal وأي حمولة sync: غير معروفة تحدّث البوابة', (h) {
      h.c.onNotificationPayload('sync:portal');
      h.c.onNotificationPayload('sync:unknown');
      h.async.flushMicrotasks();
      expect(h.port.refreshCalls, 2);
    });

    sim('حمولة null أو غير sync: تُهمل', (h) {
      h.c.onNotificationPayload(null);
      h.c.onNotificationPayload('other:1');
      h.c.onNotificationPayload('');
      h.async.flushMicrotasks();
      expect(h.port.refreshCalls, 0);
      expect(h.port.ticketForce, isEmpty);
    });

    sim('الإشعار يعيد الفاصل إلى 3 دقائق', (h) {
      h.c.start();
      h.elapse(mins(3));
      h.elapse(mins(5));
      expect(h.c.quietStep, 2);
      h.port.bumpVersion = true; // الإشعار يعني تغييراً جديداً
      h.c.onNotificationPayload('sync:portal');
      h.async.flushMicrotasks();
      expect(h.c.quietStep, 0);
      expect(h.c.currentInterval, mins(3));
    });

    sim('start يربط حمولة الإشعارات وstop يفكّها', (h) {
      h.c.start();
      expect(NotificationService.onPayload, isNotNull);
      NotificationService.onPayload!('sync:tickets');
      h.async.flushMicrotasks();
      expect(h.port.ticketForce.contains(true), isTrue);
      h.c.stop();
      expect(NotificationService.onPayload, isNull);
    });
  });

  group('الخلفية والعودة', () {
    sim('في الخلفية لا مزامنة دورية', (h) {
      h.c.start();
      h.c.didChangeAppLifecycleState(AppLifecycleState.paused);
      h.elapse(mins(60));
      expect(h.port.refreshCalls, 0);
    });

    sim('العودة: مزامنة إن كانت البيانات قديمة ثم التذاكر والفات', (h) {
      h.c.start();
      h.c.didChangeAppLifecycleState(AppLifecycleState.paused);
      h.elapse(mins(10));
      h.c.didChangeAppLifecycleState(AppLifecycleState.resumed);
      h.async.flushMicrotasks();
      expect(h.port.refreshCalls, 1);
      expect(h.port.ticketForce, [false]);
      expect(h.port.fatForce, [false]);
    });

    sim('العودة السريعة (أقل من 60 ثانية) لا تطلب البوابة', (h) {
      h.c.start();
      h.port.lastRefreshAt = h.t0;
      h.c.didChangeAppLifecycleState(AppLifecycleState.paused);
      h.elapse(secs(20));
      h.c.didChangeAppLifecycleState(AppLifecycleState.resumed);
      h.async.flushMicrotasks();
      expect(h.port.refreshCalls, 0);
    });

    sim('العودة أثناء فحص الشبكة لا تزامن', (h) {
      h.c.start();
      h.c.holdForDiagnostics();
      h.c.didChangeAppLifecycleState(AppLifecycleState.paused);
      h.elapse(mins(10));
      h.c.didChangeAppLifecycleState(AppLifecycleState.resumed);
      h.async.flushMicrotasks();
      expect(h.port.refreshCalls, 0);
    });

    sim('إشعارات وصلت وأنت خارج التطبيق تُعالَج عند العودة مرة واحدة', (h) {
      h.c.start();
      h.delivered = {'sync:tickets'};
      h.c.didChangeAppLifecycleState(AppLifecycleState.resumed);
      h.async.flushMicrotasks();
      expect(h.port.ticketForce.where((f) => f).length, 1);
      h.c.didChangeAppLifecycleState(AppLifecycleState.resumed);
      h.async.flushMicrotasks();
      expect(h.port.ticketForce.where((f) => f).length, 1,
          reason: 'لا معالجة مكررة لنفس الإشعار');
    });

    sim('بعد stop لا مزامنة', (h) {
      h.c.start();
      h.c.stop();
      h.elapse(mins(30));
      expect(h.port.refreshCalls, 0);
    });
  });
}
