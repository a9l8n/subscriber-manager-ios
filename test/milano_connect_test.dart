// مركز الواتساب (المرحلة الرابعة): التوجيه حسب وضع الإرسال والموافقة، الإيقاف الطارئ، التجربة،
// اكتشاف التسديد/التجديد وإرسال الإلغاء، الحفظ المحلي، القوالب. كلها على خادم وهمي — لا رسائل حقيقية.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/messaging/gateway_models.dart';
import 'package:wakeel_app/services/messaging/hold_reasons.dart';
import 'package:wakeel_app/services/messaging/milano_catalog.dart';
import 'package:wakeel_app/services/messaging/milano_connect.dart';
import 'package:wakeel_app/services/messaging/milano_store.dart';
import 'package:wakeel_app/services/messaging/rules_engine.dart';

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
  late final MilanoConnect m;

  Env({bool connected = true}) {
    if (connected) {
      store.serverUrl = 'https://gw.example.ts.net';
      vault.token = 'secret';
    }
    m = MilanoConnect(
      store: store,
      vault: vault,
      facts: () => subs,
      now: () => clock,
      launch: (u) async {
        launched.add(u);
        return true;
      },
      httpClient: gw.client,
      office: () => const {'officeName': 'سما بغداد', 'officePhone': '07709797317'},
    );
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
}
