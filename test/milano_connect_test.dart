// مركز الواتساب (المرحلة الرابعة): التوجيه حسب وضع الإرسال والموافقة، الإيقاف الطارئ، التجربة،
// اكتشاف التسديد/التجديد وإرسال الإلغاء، الحفظ المحلي، القوالب. كلها على خادم وهمي — لا رسائل حقيقية.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/ftth_api.dart';
import 'package:wakeel_app/services/messaging/gateway_models.dart';
import 'package:wakeel_app/services/messaging/hold_reasons.dart';
import 'package:wakeel_app/services/messaging/milano_catalog.dart';
import 'package:wakeel_app/services/messaging/milano_connect.dart';
import 'package:wakeel_app/services/messaging/milano_store.dart';
import 'package:wakeel_app/services/messaging/rules_engine.dart';

import 'package:wakeel_app/services/messaging/operation_delivery.dart';

import 'support/mock_gateway.dart';

final t0 = DateTime.utc(2026, 12, 3, 7); // 10:00 بغداد، الخميس

class Env {
  final gw = MockGateway();
  final persistence = MemoryMilanoPersistence();
  late final store = MilanoStore(persistence, debounce: Duration.zero);
  final vault = MemoryTokenVault();
  List<SubscriberFacts> subs = [];
  DateTime clock = t0.add(const Duration(minutes: 5));
  final launched = <Uri>[];
  OperationDelivery delivery = OperationDelivery.legacy;
  final confirmed = <String>[];
  late final MilanoConnect m;

  Env({bool connected = true, http.Client? client}) {
    if (connected) {
      store.serverUrl = 'https://gw.example.ts.net';
      vault.token = 'secret';
    }
    m = MilanoConnect(
      store: store,
      vault: vault,
      facts: () => subs,
      delivery: () => delivery,
      now: () => clock,
      launch: (u) async {
        launched.add(u);
        return true;
      },
      httpClient: client ?? gw.client,
      onReminderConfirmed: (id) async => confirmed.add(id),
      office: () => const {'officeName': 'سما بغداد', 'officePhone': '07709797317'},
    );
    store.quietEnabled = false; // ساعات الهدوء لها اختبارها الخاص
  }

  void enable(String type, {RuleMode mode = RuleMode.auto}) {
    final r = store.rules[type]!;
    // 10:00 بغداد صراحةً (الافتراضي لتذكير الدين 11:00، والساعة بالاختبار 10:05)
    store.rules = {
      ...store.rules,
      type: r.copyWith(enabled: true, mode: mode, minDebt: 0, sendAtMinutes: 600)
    };
  }

  void consent(String id, String status, [Set<String> types = const {'debtReminder'}]) =>
      store.setConsent(id, Consent(status: status, types: types, at: t0, source: 'المكتب'));
}

SubscriberFacts fact(String id,
        {double debt = 0, DateTime? exp, String phone = '9647700000000', bool confirmed = true}) =>
    SubscriberFacts(
      id: id,
      revision: 1,
      sourceUpdatedAt: t0,
      portalDataAsOf: t0,
      name: 'مشترك $id',
      phone: phone,
      expiresAt: exp,
      currentDebt: debt,
      identityConfirmed: confirmed,
    );

void main() {
  for (final type in [
    'activation', 'renewal', 'extension', 'debtAdded', 'debtPartial',
    'debtPaid', 'archivedDebtPaid', 'serviceSuspended', 'serviceResumed',
  ]) {
    for (final route in [OperationDelivery.phone, OperationDelivery.gateway]) {
      test('$type uses ${route.name} without duplicate Gateway acceptance', () async {
        final e = Env()..delivery = route;
        addTearDown(e.m.dispose);
        e.enable(type);
        e.consent('a', 'granted', {type});
        final expiry = t0.add(const Duration(days: 1));
        e.subs = [fact('a', debt: 10000, exp: expiry)];
        await e.m.setSendMode(SendMode.auto);
        switch (type) {
          case 'activation' || 'renewal' || 'extension':
            e.m.noteOperation('a', type: type, paidAmount: 35000,
                subscriptionAmount: 35000);
            e.subs = [fact('a', debt: 10000,
                exp: expiry.add(const Duration(days: 30)))];
          case 'debtAdded':
            e.subs = [fact('a', debt: 15000, exp: expiry)];
            e.m.noteDebtCharge('a', 'op', 5000);
          case 'debtPartial' || 'debtPaid' || 'archivedDebtPaid':
            e.subs = [fact('a', debt: type == 'debtPaid' ? 0 : 5000, exp: expiry)];
            e.m.notePayment('a', 'op', 5000, archived: type == 'archivedDebtPaid');
          case 'serviceSuspended' || 'serviceResumed':
            e.m.noteServiceChange('a', 'op', type == 'serviceSuspended');
        }
        await e.m.refresh();
        await e.m.refresh();
        expect(e.launched, isEmpty);
        if (route == OperationDelivery.phone) {
          expect(e.gw.byKey, isEmpty);
        } else {
          final message = e.gw.byKey.values.single;
          expect(message['eventType'], type);
          expect(message['status'], 'queued');
        }
      });
    }
  }

  test('dispose while Gateway status is pending', () async {
    final response = Completer<http.Response>();
    final requested = Completer<void>();
    final e = Env(client: MockClient((_) {
      if (!requested.isCompleted) requested.complete();
      return response.future;
    }));
    final refresh = e.m.refresh();
    await requested.future;
    e.m.dispose();
    response.complete(http.Response('{}', 503));
    await refresh;
    expect(e.m.busy, isFalse);
  });

  test('dispose while an explicit sync waits for source data', () async {
    final requested = Completer<void>();
    final source = Completer<void>();
    final e = Env();
    final sync = e.m.syncNow(refreshSource: () {
      requested.complete();
      return source.future;
    });
    await requested.future;
    e.m.dispose();
    source.complete();
    await sync;
    expect(e.m.synchronizing, isFalse);
    expect(e.gw.requests, 0);
  });

  test('المزامنة المشتركة تثبت وقت القبول وتعيد إرسال البيانات عند طلب مزامنة كاملة', () async {
    final e = Env();
    final unblock = Completer<void>();
    var sourceCalls = 0;
    Future<void> updateSource() async {
      sourceCalls++;
      await unblock.future;
      e.subs = [fact('a')];
    }
    final first = e.m.syncNow(refreshSource: updateSource);
    final duplicate = e.m.syncNow(refreshSource: updateSource);
    expect(identical(first, duplicate), isTrue);
    expect(e.store.lastConfirmedSyncAt, isNull);
    unblock.complete();
    await first;
    expect(sourceCalls, 1);
    expect(e.store.lastConfirmedSyncAt, e.clock);
    expect(e.m.syncedSubscribers, 1);

    final initial = e.clock;
    e.clock = e.clock.add(const Duration(minutes: 1));
    await e.m.syncNow();
    expect(e.store.lastConfirmedSyncAt, initial);
    expect(e.m.syncedSubscribers, 0);
    await e.m.syncNow(full: true);
    expect(e.store.lastConfirmedSyncAt, e.clock);
    expect(e.store.lastFullSyncAt, e.clock);
    expect(e.m.syncedSubscribers, 1);
  });

  test('معاينة تذكير الغد ثم الإرسال مرة واحدة بعد تحديث بيانات البوابة', () async {
    final e = Env()..enable('expiry1d');
    final rule = e.store.rules['expiry1d']!;
    e.store.rules['expiry1d'] = rule.copyWith(days: const {1, 2, 3, 4, 5, 6, 7});
    e.consent('eligible', 'granted', const {'expiry1d'});
    e.consent('denied', 'denied', const {'expiry1d'});
    final expiry = t0.add(const Duration(days: 2));
    e.subs = [fact('eligible', exp: expiry), fact('denied', exp: expiry)];
    await e.m.setSendMode(SendMode.auto);
    final preview = e.m.queue.single;
    expect(preview.preview, isTrue);
    expect(preview.subscriberId, 'eligible');
    expect(e.m.excludedSubscribers, 1);
    expect(e.gw.byKey, isEmpty);

    e.clock = t0.add(const Duration(days: 1, minutes: 5));
    e.subs = [
      SubscriberFacts(id: 'eligible', revision: 1, sourceUpdatedAt: e.clock,
          portalDataAsOf: e.clock, expiresAt: expiry, phone: '9647700000000',
          name: 'مشترك eligible', identityConfirmed: true),
    ];
    await e.m.refresh();
    expect(e.gw.byKey, hasLength(1));
    expect(e.confirmed, isEmpty);
    e.gw.deliverPending(e.clock);
    await e.m.refresh();
    expect(e.gw.byKey, hasLength(1));
    expect(e.confirmed, ['eligible']);
  });

  test('حذف السيرفر الرئيسي أثناء تحديث الحالة يتجاهل الرد المتأخر', () async {
    final gateway = MockGateway();
    final started = Completer<void>();
    final release = Completer<void>();
    final e = Env(client: MockClient((request) async {
      expect(request.url.path, '/api/v1/status');
      started.complete();
      await release.future;
      return gateway.client.get(request.url, headers: request.headers);
    }));
    addTearDown(e.m.dispose);

    final refresh = e.m.refresh();
    await started.future;
    await e.m.removeServer('main');
    release.complete();
    await refresh;

    expect(e.m.configured, isFalse);
    expect(e.m.status, isNull);
    expect(e.m.serverStates, isEmpty);
    expect(e.m.busy, isFalse);
  });

  test('الافتراضي: يدوي، كل القواعد متوقفة، ولا طلب إرسال واحد', () async {
    final e = Env();
    expect(e.store.sendMode, SendMode.manual);
    expect(e.store.rules.values.every((r) => !r.enabled), isTrue);
    e.subs = [fact('a', debt: 5000)];
    e.consent('a', 'granted');
    await e.m.refresh();
    expect(e.m.review, isEmpty);
    expect(e.gw.byKey, isEmpty);
  });

  test('وضع يدوي + قاعدة مفعّلة: الرسالة للمراجعة فقط وما توصل السيرفر', () async {
    final e = Env()..enable('debtReminder');
    e.subs = [fact('a', debt: 5000)];
    e.consent('a', 'granted');
    await e.m.refresh();
    expect(e.m.review.single.needsReview, isTrue);
    expect(e.gw.byKey, isEmpty);
  });

  test('تلقائي: الموافق على النوع ينرسل، وغير المحددة يدوي فقط ولا تمر بالسيرفر', () async {
    final e = Env()..enable('debtReminder');
    e.subs = [fact('a', debt: 5000), fact('b', debt: 5000, phone: '9647711111111')];
    e.consent('a', 'granted');
    await e.m.setSendMode(SendMode.auto);
    expect(e.gw.byKey.keys.single, startsWith('debtReminder:a:'));
    e.gw.deliverPending(e.clock);
    expect(e.gw.sentLog.single, startsWith('debtReminder:a:'));

    final b = e.m.review.single;
    expect(b.message.subscriberId, 'b');
    expect(b.manualOnly, isTrue);
    expect(await e.m.approve(b), isNotNull, reason: 'اليدوي فقط ما ينرسل عبر السيرفر');
    expect(await e.m.sendManually(b), isTrue);
    expect(e.launched.single.host, 'wa.me');
    expect(e.launched.single.path, '/9647711111111');
    await e.m.refresh();
    expect(e.m.review, isEmpty, reason: 'الحدث المعالَج يدوياً ما يرجع');
    expect(e.m.commOf('b').first.status, 'opened');
  });

  test('الرافض ما ينبنى له شي، والموافقة لنوع آخر = يدوي فقط', () async {
    final e = Env()..enable('debtReminder');
    e.subs = [fact('d', debt: 5000), fact('x', debt: 5000)];
    e.consent('d', 'denied', const {});
    e.consent('x', 'granted', const {'expiry1d'});
    await e.m.setSendMode(SendMode.auto);
    expect(e.m.review.map((c) => c.message.subscriberId), ['x']);
    expect(e.m.review.single.manualOnly, isTrue);
    expect(e.m.skipped.single.reason, 'consent_denied');
    expect(e.gw.byKey, isEmpty);
  });

  test('الإيقاف الطارئ يمنع حتى الرسائل اللي بالصندوق، والإلغاء يستمر', () async {
    final e = Env()..enable('debtReminder');
    e.subs = [fact('a', debt: 5000)];
    e.consent('a', 'granted');
    e.gw.offline = true;
    await e.m.setSendMode(SendMode.auto); // الرسالة تنحط بالصندوق لأن السيرفر طافي
    expect(e.store.outboxOps.where((o) => o['kind'] == 'enqueue'), hasLength(1));
    expect(await e.m.setEmergency(true), isNotNull, reason: 'السيرفر ما استجاب بس الإيقاف المحلي فعّال');
    expect(e.m.emergency, isTrue);

    e.gw.offline = false;
    e.clock = e.clock.add(const Duration(minutes: 10)); // بعد مهلة قاطع الدائرة
    await e.m.refresh();
    expect(e.gw.paused, isTrue, reason: 'يعيد طلب إيقاف السيرفر');
    expect(e.gw.byKey, isEmpty, reason: 'ولا رسالة طلعت من الصندوق أثناء الإيقاف');

    // تسديد أثناء الإيقاف → الإلغاء ينفّذ
    e.subs = [fact('a', debt: 0)];
    e.clock = e.clock.add(const Duration(minutes: 1));
    await e.m.refresh();
    expect(e.gw.cancelRequests.any((r) => r.startsWith('cancel:pay:')), isTrue);
    expect(e.store.outboxOps.where((o) => o['kind'] == 'enqueue'), isEmpty,
        reason: 'الإلغاء شال الرسالة المعلّقة بالصندوق');

    await e.m.setEmergency(false);
    await e.m.refresh();
    e.gw.deliverPending(e.clock);
    expect(e.gw.sentLog, isEmpty);
  });

  test('وضع التجربة: محاكاة فقط، والحدث المُجرَّب ما يرجع حقيقي', () async {
    final e = Env()..enable('debtReminder');
    e.subs = [fact('a', debt: 5000)];
    e.consent('a', 'granted');
    await e.m.setSendMode(SendMode.dryRun);
    final key = e.gw.byKey.keys.single;
    expect(key, startsWith('dry:'));
    e.gw.deliverPending(e.clock);
    expect(e.gw.byKey[key]!['status'], 'simulated');
    expect(e.gw.sentLog, isEmpty);
    await e.m.setSendMode(SendMode.auto);
    expect(e.gw.byKey.keys, [key]);
  });

  test('إلغاء الموافقة: يلغي المعلّق بالسيرفر ويحفظ التاريخ والمصدر', () async {
    final e = Env()..enable('debtReminder');
    e.subs = [fact('a', debt: 5000)];
    e.consent('a', 'granted');
    await e.m.setSendMode(SendMode.auto);
    final key = e.gw.byKey.keys.single;
    await e.m.setConsent('a', 'denied', const {}, 'مكالمة');
    expect(e.gw.byKey[key]!['status'], 'cancelled');
    final c = e.m.consentOf('a');
    expect(c.status, 'denied');
    expect(c.source, 'مكالمة');
    expect(c.at, e.clock);
    expect(e.m.consentHistoryOf('a'), hasLength(2));
  });

  test('اكتشاف التسديد والتجديد يرسل الإلغاء حتى لو قواعد التأكيد متوقفة', () async {
    final e = Env();
    final exp = t0.add(const Duration(days: 3));
    e.subs = [fact('a', debt: 5000, exp: exp)];
    await e.m.refresh();
    e.subs = [fact('a', debt: 2000, exp: exp.add(const Duration(days: 30)))];
    await e.m.refresh();
    expect(e.gw.cancelRequests, contains('cancel:pay:pay-a-r2'));
    expect(e.gw.cancelRequests.any((r) => r.startsWith('cancel:renew:renew-a-')), isTrue);
    expect(e.gw.subscribers['a']!['revision'], 2);
  });

  test('حقل انتهاء مفقود أو تالف لا ينتج تذكير يوم الانتهاء', () async {
    final e = Env()..enable('expiryDay');
    final state = AppState.forTest(
      dbName: 'expiry-fixture',
      api: FtthApi(client: MockClient((_) async {
        throw StateError('لا شبكة لهذا الاختبار');
      })),
    );
    state.subs = [
      {'self': {'id': 'missing'}},
      {'self': {'id': 'invalid'}, 'expires': 'invalid'},
      {'self': {'id': 'valid'}, 'expires': '2026-12-03T19:00:00', 'phone': '07700000000'},
    ];
    e.subs = appFacts(state);
    expect(e.subs[0].expiresAt, isNull);
    expect(e.subs[1].expiresAt, isNull);
    expect(e.subs[2].expiresAt, DateTime.utc(2026, 12, 3, 16));
    await e.m.refresh();
    expect(e.gw.byKey, isEmpty);
    expect(e.m.skipped.where((skip) => skip.reason == 'no_expiry_date'), hasLength(2));
    expect(e.m.skipped.singleWhere((skip) => skip.subscriberId == 'valid').reason,
        'stale_portal_data');
  });

  test('انخفاض الدين لا يرسل تأكيد قبض دون إيصال محفوظ', () async {
    final e = Env()
      ..enable('debtPartial')
      ..enable('debtPaid');
    e.consent('a', 'granted', const {'debtPartial', 'debtPaid'});
    e.subs = [fact('a', debt: 5000)];
    await e.m.setSendMode(SendMode.auto);
    e.subs = [fact('a', debt: 3000)];
    await e.m.refresh();
    expect(e.gw.byKey, isEmpty);

    e.m.notePayment('a', 'receipt-1', 3000);
    e.subs = [fact('a')];
    await e.m.refresh();
    expect(e.gw.byKey.keys.single, 'debtPaid:a:receipt-1');
    await e.m.refresh();
    expect(e.gw.byKey, hasLength(1));
  });

  test('وضع المحاكاة يمنع تفريغ رسالة فعلية كانت معلّقة', () async {
    final e = Env()..enable('debtReminder');
    e.subs = [fact('a', debt: 5000)];
    e.consent('a', 'granted');
    e.gw.offline = true;
    await e.m.setSendMode(SendMode.auto);
    expect(e.store.outboxOps.where((op) => op['kind'] == 'enqueue'), hasLength(1));
    e.gw.offline = false;
    e.clock = e.clock.add(const Duration(minutes: 10));
    await e.m.setSendMode(SendMode.dryRun);
    expect(e.gw.byKey, isEmpty);
    expect(e.store.outboxOps.where((op) => op['kind'] == 'enqueue'), hasLength(1));
  });

  test('بدون ربط: ولا طلب شبكة، والمراجعة تشتغل محلياً', () async {
    final e = Env(connected: false)..enable('debtReminder');
    e.subs = [fact('a', debt: 5000)];
    e.consent('a', 'granted');
    await e.m.setSendMode(SendMode.auto);
    expect(e.gw.requests, 0);
    expect(e.m.review, hasLength(1));
    expect(e.store.outboxOps, isEmpty);
  });

  test('رسالة تأكيد عملية للمراجعة تبقى محفوظة بعد إعادة فتح التطبيق', () async {
    final e = Env()..enable('renewal', mode: RuleMode.review);
    final exp = t0.add(const Duration(days: 2));
    e.subs = [fact('a', exp: exp)];
    e.consent('a', 'granted', const {'renewal'});
    await e.m.refresh();
    e.subs = [fact('a', exp: exp.add(const Duration(days: 30)))];
    await e.m.refresh();
    expect(e.m.review.single.message.eventType, 'renewal');
    await e.store.flushNow();

    final store2 = MilanoStore(e.persistence, debounce: Duration.zero);
    final m2 = MilanoConnect(
        store: store2, vault: MemoryTokenVault('secret'), facts: () => e.subs,
        now: () => e.clock, httpClient: e.gw.client);
    await m2.refresh();
    expect(m2.review.single.message.eventType, 'renewal');
  });

  test('تجديد بالدين: رسالة تجديد وحدة بأرقام العملية المؤكدة (بلا رسالة إضافة دين مكررة)', () async {
    final e = Env()
      ..enable('renewal', mode: RuleMode.review)
      ..enable('debtAdded', mode: RuleMode.review);
    final exp = t0.add(const Duration(days: 2));
    e.subs = [fact('a', exp: exp, debt: 10000)];
    e.consent('a', 'granted', const {'renewal', 'debtAdded'});
    await e.m.refresh();
    e.m.noteOperation('a',
        type: 'renewal', paidAmount: 0, subscriptionAmount: 35000, previousDebt: 10000, addedDebt: 35000);
    e.subs = [fact('a', exp: exp.add(const Duration(days: 30)), debt: 45000)];
    await e.m.refresh();
    expect(e.m.review.map((c) => c.message.eventType).toList(), ['renewal']);
    final text = e.m.review.single.message.text;
    expect(text, contains('▪️ مبلغ الاشتراك: 35,000 د.ع'));
    expect(text, contains('▪️ المبلغ الواصل: 0 د.ع'));
    expect(text, contains('▪️ المبلغ المتبقي بذمتكم: 45,000 د.ع'));
  });

  test('تفعيل بالدين: رسالة تفعيل واحدة بالمبلغ والدين الصحيحين، والتفعيل المدفوع بلا دين', () async {
    final e = Env()..enable('activation', mode: RuleMode.review);
    final exp = t0.add(const Duration(days: 2));
    e.subs = [fact('a', exp: exp, debt: 0)];
    e.consent('a', 'granted', const {'activation'});
    await e.m.refresh();
    e.m.noteOperation('a',
        type: 'activation', paidAmount: 0, subscriptionAmount: 35000, previousDebt: 0, addedDebt: 35000);
    e.subs = [fact('a', exp: exp.add(const Duration(days: 30)), debt: 35000)];
    await e.m.refresh();
    await e.m.refresh(); // لا تكرار عند تحديث ثانٍ
    expect(e.m.review.map((c) => c.message.eventType).toList(), ['activation']);
    final text = e.m.review.single.message.text;
    expect(text, contains('35,000'));
    expect(text, isNot(contains('بذمتكم: 0 د.ع')));
  });

  test('رسالة تأكيد عملية لا تتأجل بساعات الهدوء', () async {
    final e = Env()..enable('activation', mode: RuleMode.review);
    e.store.quietEnabled = true;
    e.store.quietStart = 0;
    e.store.quietEnd = 1439; // اليوم كله هدوء تقريباً
    final exp = t0.add(const Duration(days: 2));
    e.subs = [fact('a', exp: exp, debt: 0)];
    e.consent('a', 'granted', const {'activation'});
    await e.m.refresh();
    e.m.noteOperation('a',
        type: 'activation', paidAmount: 35000, subscriptionAmount: 35000, previousDebt: 0, addedDebt: 0);
    e.subs = [fact('a', exp: exp.add(const Duration(days: 30)), debt: 0)];
    await e.m.refresh();
    final c = e.m.review.single;
    expect(c.message.scheduledAt.difference(e.clock).inMinutes.abs(), lessThan(2));
  });

  test('الإيقاف الطارئ يُكتب فوراً للتخزين الدائم', () async {
    final e = Env();
    final before = e.persistence.writes;
    await e.m.setEmergency(true);
    expect(e.persistence.writes, greaterThan(before));
    expect(e.persistence.data?['emergencyStop'] ?? e.persistence.data.toString(), isNotNull);
    final again = MilanoStore(e.persistence, debounce: Duration.zero);
    await again.load();
    expect(again.emergencyStop, isTrue);
  });

  test('دين مضاف مستقل (بلا تجديد) يبقى رسالة إضافة دين بأرقامها', () async {
    final e = Env()..enable('debtAdded', mode: RuleMode.review);
    e.subs = [fact('a', exp: t0.add(const Duration(days: 20)), debt: 10000)];
    e.consent('a', 'granted', const {'debtAdded'});
    await e.m.refresh();
    e.subs = [fact('a', exp: t0.add(const Duration(days: 20)), debt: 25000)];
    await e.m.refresh();
    expect(e.m.review, isEmpty);
    e.m.noteDebtCharge('a', 'charge-1', 15000);
    await e.m.refresh();
    final text = e.m.review.single.message.text;
    expect(e.m.review.single.message.eventType, 'debtAdded');
    expect(text, contains('▪️ المبلغ المضاف: 15,000 د.ع'));
    expect(text, contains('▪️ إجمالي المبلغ المستحق: 25,000 د.ع'));
  });

  test('الحفظ المحلي: كل الإعدادات ترجع، والمفتاح ما ينحفظ بالملف', () async {
    final e = Env()..enable('debtReminder');
    e.consent('a', 'granted');
    e.store.stopped.add('s');
    e.store.log('a', CommEntry(t0, 'debtReminder', 'manual', 'opened'));
    e.store.markHandled('debtReminder:a:w1', t0);
    e.m.saveVariant('expiry3d', const TemplateVariant('v1', 'قصير', 'مرحبا {name}'));
    await e.store.flushNow();
    final raw = jsonEncode(e.persistence.data);
    expect(raw.contains('secret'), isFalse);

    final s2 = MilanoStore(e.persistence);
    await s2.load();
    expect(s2.rules['debtReminder']!.enabled, isTrue);
    expect(s2.consentOf('a').allowsAuto('debtReminder'), isTrue);
    expect(s2.stopped, contains('s'));
    expect(s2.commOf('a').single.status, 'opened');
    expect(s2.handled.containsKey('debtReminder:a:w1'), isTrue);
    expect(s2.templateText('expiry3d'), 'مرحبا {name}');
    expect(s2.sendMode, SendMode.manual);
  });

  test('ملف تالف = إعدادات آمنة افتراضية', () async {
    final p = MemoryMilanoPersistence()..data = {'sendMode': 'auto??', 'rules': 'x', 'consents': 5};
    final s = MilanoStore(p);
    await s.load();
    expect(s.sendMode, SendMode.manual);
    expect(s.rules.values.every((r) => !r.enabled && r.mode == RuleMode.review), isTrue);
  });

  test('القوالب: القديم المخصص هو الافتراضي ولا يتعدل، والنسخ والاستعادة', () {
    final legacy = <String, dynamic>{'expiryReminder': 'قالبي القديم {name} {days}'};
    final e = Env();
    expect(MilanoStore.defaultTemplate('expiry3d', legacy: legacy), 'قالبي القديم {name} {days}');
    expect(MilanoStore.defaultTemplate('afterExpiry', legacy: legacy),
        MilanoCatalog.byType['afterExpiry']!.defaultText);
    e.m.saveVariant('expiry3d', const TemplateVariant('v1', 'نسخة', 'جديد {name}'));
    expect(e.store.templateText('expiry3d', legacy: legacy), 'جديد {name}');
    e.m.activateVariant('expiry3d', 'default');
    expect(e.store.templateText('expiry3d', legacy: legacy), 'قالبي القديم {name} {days}');
    e.m.activateVariant('expiry3d', 'v1');
    e.m.deleteVariant('expiry3d', 'v1');
    expect(e.store.templateText('expiry3d', legacy: legacy), 'قالبي القديم {name} {days}');
    expect(legacy['expiryReminder'], 'قالبي القديم {name} {days}');
  });

  test('كل القوالب الافتراضية سليمة وتعرض بلا متغيرات متبقية', () {
    for (final k in MilanoCatalog.kinds) {
      final text = MilanoCatalog.render(k.defaultText, MilanoCatalog.sample(t0),
          days: 3, amount: 1000, office: const {'officeName': 'سما بغداد', 'officePhone': '07709797317'});
      expect(RegExp(r'\{[A-Za-z]+\}').hasMatch(text), isFalse, reason: k.type);
      expect(text, isNotEmpty);
    }
  });

  test('كل أسباب الحجز بالعقد لها شرح وإجراء', () {
    for (final r in const [
      'no_subscriber_data', 'subscriber_changed', 'stale_data', 'stale_portal_data',
      'messaging_stopped', 'consent_denied', 'consent_required', 'phone_mismatch',
      'validation_failed', 'identity_unconfirmed', 'invalid_phone', 'outside_schedule',
    ]) {
      expect(HoldReasons.all.containsKey(r), isTrue, reason: r);
      expect(HoldReasons.of(r).why, isNotEmpty);
    }
  });

  test('handlesAutomatically: فقط تلقائي + قاعدة تلقائية + موافقة على النوع + بلا إيقاف', () async {
    final e = Env()..enable('renewal');
    e.consent('a', 'granted', const {'renewal'});
    await e.m.init();
    expect(e.m.handlesAutomatically('a', 'renewal'), isFalse, reason: 'الوضع يدوي');
    e.store.sendMode = SendMode.auto;
    expect(e.m.handlesAutomatically('a', 'renewal'), isTrue);
    expect(e.m.handlesAutomatically('b', 'renewal'), isFalse, reason: 'بلا موافقة');
    e.store.emergencyStop = true;
    expect(e.m.handlesAutomatically('a', 'renewal'), isFalse);
  });
  test('ساعات الهدوء: الرسالة تتأجل لنهايتها وتنرسل بعدها', () async {
    final e = Env()..enable('debtReminder');
    e.store.quietEnabled = true;
    e.store.quietStart = 10 * 60;
    e.store.quietEnd = 11 * 60; // 10:00–11:00 بغداد، والساعة 10:05
    e.subs = [fact('a', debt: 5000)];
    e.consent('a', 'granted');
    await e.m.setSendMode(SendMode.auto);
    expect(e.gw.byKey, isEmpty);
    expect(e.m.review.single.message.scheduledAt, DateTime.utc(2026, 12, 3, 8));
    e.clock = DateTime.utc(2026, 12, 3, 8, 1);
    await e.m.refresh();
    expect(e.gw.byKey, hasLength(1));
  });

  test('وضع «متوقف»: ولا رسالة تنبني، والإلغاء بعد التسديد يمشي', () async {
    final e = Env()..enable('debtReminder');
    e.subs = [fact('a', debt: 5000)];
    e.consent('a', 'granted');
    await e.m.setSendMode(SendMode.off);
    expect(e.m.review, isEmpty);
    expect(e.gw.byKey, isEmpty);
    e.subs = [fact('a', debt: 0)];
    await e.m.refresh();
    expect(e.gw.cancelRequests.any((r) => r.startsWith('cancel:pay:')), isTrue);
  });

  test('انتهاء جلسة واتساب: الإرسال يتوقف والمزامنة تستمر، وبعد الرجوع ينرسل', () async {
    final e = Env()..enable('debtReminder');
    e.gw.waState = 'qr_required';
    e.subs = [fact('a', debt: 5000)];
    e.consent('a', 'granted');
    await e.m.setSendMode(SendMode.auto);
    expect(e.gw.byKey, isEmpty);
    expect(e.gw.subscribers.containsKey('a'), isTrue, reason: 'المزامنة ما توقفت');
    expect(e.m.lastError, isA<GatewayWaUnavailable>());
    e.gw.waState = 'connected';
    await e.m.refresh();
    expect(e.gw.byKey, hasLength(1));
  });

  test('فشل المصادقة: يوقف كل شي ويحتفظ بالصندوق', () async {
    final e = Env()..enable('debtReminder');
    e.gw.token = 'changed';
    e.subs = [fact('a', debt: 5000)];
    e.consent('a', 'granted');
    await e.m.setSendMode(SendMode.auto);
    expect(e.m.lastError, isA<GatewayAuthFailed>());
    expect(e.gw.byKey, isEmpty);
    expect(e.store.outboxOps, isNotEmpty);
  });

  test('رسالة انتهت صلاحيتها بالصندوق ما تنرسل أبداً', () async {
    final e = Env()..enable('debtReminder');
    e.gw.offline = true;
    e.subs = [fact('a', debt: 5000)];
    e.consent('a', 'granted');
    await e.m.setSendMode(SendMode.auto);
    expect(e.store.outboxOps.where((o) => o['kind'] == 'enqueue'), hasLength(1));
    e.gw.offline = false;
    e.clock = e.clock.add(const Duration(days: 2));
    await e.m.refresh();
    expect(e.gw.byKey.keys.where((k) => k.startsWith('debtReminder:a:w')), hasLength(lessThanOrEqualTo(1)));
    expect(e.store.outboxOps.where((o) => o['kind'] == 'enqueue'), isEmpty);
    expect(e.m.commOf('a').any((c) => c.status == 'expired'), isTrue);
  });

  test('إعادة المحاولة: للفاشلة فقط وبشرط دعم السيرفر، والمجهولة ما تنعاد', () async {
    final e = Env()..enable('debtReminder');
    e.subs = [fact('a', debt: 5000)];
    e.consent('a', 'granted');
    await e.m.setSendMode(SendMode.auto);
    final key = e.gw.byKey.keys.single;
    e.gw.byKey[key]!['status'] = 'unknown';
    await e.m.refresh();
    expect(await e.m.retryServer(e.m.serverMessages.single), isNotNull);
    e.gw.byKey[key]!['status'] = 'failed';
    await e.m.refresh();
    expect(await e.m.retryServer(e.m.serverMessages.single), isNull);
    expect(e.gw.byKey[key]!['status'], 'queued');
    e.gw.byKey[key]!['status'] = 'failed';
    e.gw.capabilities.remove('retry');
    await e.m.refresh();
    final before = e.gw.requests;
    expect(await e.m.retryServer(e.m.serverMessages.single), isNotNull);
    expect(e.gw.requests, before, reason: 'ما نستدعي وظيفة ما يدعمها السيرفر');
  });

  test('قدرات إلزامية ناقصة: ما يرسل عبر السيرفر ويوضح السبب', () async {
    final e = Env()..enable('debtReminder');
    e.gw.capabilities.remove('cancel_by');
    e.subs = [fact('a', debt: 5000)];
    e.consent('a', 'granted');
    await e.m.setSendMode(SendMode.auto);
    expect(e.m.unsupported, contains('cancel_by'));
    expect(e.gw.byKey, isEmpty);
    expect(e.m.review, hasLength(1));
  });

  test('الإيقاف الطارئ مع سيرفر ما يدعم pause: الإيقاف المحلي فعّال وما ينطلب', () async {
    final e = Env();
    e.gw.capabilities.remove('pause');
    await e.m.refresh();
    expect(await e.m.setEmergency(true), isNotNull);
    expect(e.m.emergency, isTrue);
    expect(e.gw.paused, isFalse);
  });

  test('تذكير عبر السيرفر: «آخر تذكير» يتحدث بس بعد ثبوت الإرسال', () async {
    final e = Env()..enable('debtReminder');
    e.subs = [fact('a', debt: 5000)];
    e.consent('a', 'granted');
    await e.m.setSendMode(SendMode.auto);
    await e.m.refresh();
    expect(e.confirmed, isEmpty, reason: 'قبول السيرفر مو دليل إرسال');
    e.gw.deliverPending(e.clock);
    await e.m.refresh();
    expect(e.confirmed, ['a']);
    expect(e.m.commOf('a').first.status, 'sent_confirmed');
  });

  test('إرسال يدوي: التذكير ما يتسجل إلا بتأكيد المستخدم', () async {
    final e = Env(connected: false)..enable('debtReminder');
    e.subs = [fact('a', debt: 5000)];
    await e.m.refresh();
    final c = e.m.review.single;
    await e.m.sendManually(c);
    expect(e.confirmed, isEmpty);
    await e.m.confirmManualSent('a', c.message.eventType);
    expect(e.confirmed, ['a']);
  });

  test('رسالة جديدة/تذكير عبر السيرفر: يحتاج موافقة على النوع، ومرة وحدة باليوم', () async {
    final e = Env();
    e.subs = [fact('a', debt: 5000)];
    await e.m.refresh();
    expect(await e.m.sendViaServer('a', 'debtReminder', 'تذكير'), isNotNull);
    e.consent('a', 'granted', const {'debtReminder', 'notice'});
    await e.m.refresh();
    expect(await e.m.sendViaServer('a', 'debtReminder', 'تذكير'), isNull);
    expect(await e.m.sendViaServer('a', 'debtReminder', 'تذكير'), isNotNull);
    expect(await e.m.sendViaServer('a', 'notice', 'هلا'), isNull);
    await e.m.refresh();
    expect(e.gw.byKey.keys, containsAll([startsWith('debtReminder:a:m'), startsWith('notice:a:n')]));
  });

  test('موافقة جماعية: الخدمية بدون الإعلانية، بمصدر وتاريخ', () async {
    final e = Env(connected: false);
    e.subs = [fact('a'), fact('b'), fact('c')];
    await e.m.refresh();
    final types = {for (final t in consentableEventTypes) if (t != 'broadcast') t};
    expect(await e.m.bulkConsent(['a', 'b'], 'granted', types, 'موافقة سابقة'), 2);
    expect(e.m.consentOf('a').allowsAuto('debtReminder'), isTrue);
    expect(e.m.consentOf('a').allowsAuto('broadcast'), isFalse);
    expect(e.m.consentOf('b').source, 'موافقة سابقة');
    expect(e.m.consentOf('c').status, 'unknown');
  });

  test('التذكير القادم يتحسب من قاعدة الانتهاء المفعّلة', () async {
    final e = Env(connected: false)..enable('expiry3d', mode: RuleMode.review);
    e.subs = [fact('a', exp: DateTime.utc(2026, 12, 8, 18))]; // 8/12 بغداد 21:00
    await e.m.refresh();
    final n = e.m.nextReminder('a')!;
    expect(n.type, 'expiry3d');
    expect(n.at, DateTime.utc(2026, 12, 5, 7)); // 5/12 الساعة 10:00 بغداد
  });

  test('التبديل بين حاسبتين: ولا رسالة تنرسل مرتين', () async {
    final a = MockGateway(), b = MockGateway();
    // موجّه: كل حاسبة خادم وهمي مستقل (نسخة جديدة من الطلب لكل خادم)
    final router = MockClient((req) async {
      final copy = http.Request(req.method, req.url)
        ..headers.addAll(req.headers)
        ..bodyBytes = req.bodyBytes;
      return http.Response.fromStream(
          await (req.url.host == 'home.ts.net' ? a.client : b.client).send(copy));
    });
    final e = Env(connected: false, client: router)..enable('debtReminder');
    await e.m.saveServer(name: 'البيت', url: 'https://home.ts.net', token: 'secret');
    await e.m.saveServer(name: 'العمل', url: 'https://work.ts.net', token: 'secret');
    expect(e.store.primary!.name, 'البيت');
    e.subs = [fact('x', debt: 5000)];
    e.consent('x', 'granted');
    await e.m.setSendMode(SendMode.auto);
    expect(a.byKey, hasLength(1));
    expect(b.byKey, isEmpty, reason: 'الاحتياطي ما يستلم رسائل');

    a.offline = true;
    expect(await e.m.makePrimary(e.store.servers.last.id), 'old_unreachable');
    expect(e.store.primary!.name, 'البيت');
    a.offline = false;
    expect(await e.m.makePrimary(e.store.servers.last.id), isNull);
    expect(e.store.primary!.name, 'العمل');
    expect(a.paused, isTrue, reason: 'القديم انوقف قبل التبديل');
    await e.m.refresh();
    expect(b.subscribers.containsKey('x'), isTrue, reason: 'مزامنة كاملة للجديد');
    expect(b.byKey, isEmpty, reason: 'نفس الحدث ما ينعاد للجديد');
    a.deliverPending(e.clock);
    b.deliverPending(e.clock);
    expect(a.sentLog.length + b.sentLog.length, 0);
  });
}

