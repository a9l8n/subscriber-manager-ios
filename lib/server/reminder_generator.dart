import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../data/db/unit_of_work.dart';
import '../data/whatsapp/whatsapp_service.dart';
import '../data/write/financial_write_session.dart';
import '../services/finance/finance_time.dart';
import '../services/messaging/gateway_models.dart';
import '../services/messaging/milano_catalog.dart';
import '../services/messaging/milano_store.dart';
import '../services/messaging/office_values.dart';
import '../services/messaging/rules_engine.dart';
import '../services/reminder_flow.dart';
import 'clock.dart';
import 'domain/domain_support.dart';
import 'wa_gateway.dart';

/// حصيلة دورة توليد: أعداد وأسباب فقط، بلا نص أو هاتف.
class ReminderRun {
  const ReminderRun({
    this.skippedReason,
    this.created = 0,
    this.duplicates = 0,
    this.review = 0,
    this.rejected = 0,
    this.skipped = const {},
  });

  final String? skippedReason;
  final int created;
  final int duplicates;

  /// مرشحات تحتاج مراجعة يدوية: لا تدخل طابور الإرسال.
  final int review;

  /// رفضتها البوابة في المزامنة أو الموافقة وقت الإضافة.
  final int rejected;
  final Map<String, int> skipped;

  Map<String, Object?> toJson() => {
        if (skippedReason != null) 'skippedReason': skippedReason,
        'created': created,
        'duplicates': duplicates,
        'review': review,
        'rejected': rejected,
        'skipped': skipped,
      };
}

/// مولّد التذكيرات الزمنية على السيرفر الرئيسي، بنفس [RulesEngine] المستعمل في
/// التطبيق (لا قواعد موازية).
///
/// - متوقف افتراضياً (`reminders_enabled`)، والقواعد نفسها متوقفة افتراضياً.
/// - لا يضيف للطابور إلا قواعد الوضع التلقائي مع موافقة صريحة؛ الباقي للمراجعة.
/// - لا يرسل بنفسه: الإرسال يبقى لـ`WaDispatcher` بكل حواجزه.
/// - بيانات المشترك تُزامن للبوابة وفق عقدها قبل إضافة رسالته؛ بلا قبول لا رسالة.
/// - هوية ملتبسة (أكثر من مشترك محلي لنفس الاشتراك) = لا رسالة مالية.
class ReminderGenerator {
  ReminderGenerator({
    required this.db,
    required this.clock,
    this.sync,
    this.interval = const Duration(minutes: 5),
    this.primary = true,
    this.mayWrite,
  });

  final Database db;
  final Clock clock;
  final WaSubscriberSync? sync;
  final Duration interval;
  final bool primary;
  final Future<bool> Function()? mayWrite;

  static const String enabledKey = 'reminders_enabled';

  /// الأنواع الزمنية التي يقيّمها المحرك.
  static const List<String> timedTypes = [
    'expiry3d',
    'expiry1d',
    'expiryDay',
    'debtReminder',
    'promiseDue',
  ];

  static const Set<String> _debtTypes = {'debtReminder', 'promiseDue'};

  DateTime? _lastAttempt;

  WhatsappService get _wa => WhatsappService(db: db, now: clock);

  Future<bool> enabled() async => await _wa.stateValue(enabledKey) == true;

  Future<void> setEnabled(bool value) => UnitOfWork(db).run((txn) => txn.insert(
        'wa_state',
        {
          'key': enabledKey,
          'value_json': jsonEncode(value),
          'updated_at': clock().toUtc().toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      ));

  /// القواعد الفعلية: الافتراضي (متوقف + مراجعة) تعلوه المحفوظة.
  Future<Map<String, RuleConfig>> rules() async {
    final out = MilanoCatalog.defaultRules();
    for (final row in await db.query('wa_rules')) {
      final type = '${row['event_type']}';
      if (!out.containsKey(type)) continue;
      try {
        final json = jsonDecode('${row['config_json']}');
        if (json is Map) {
          out[type] = RuleConfig.fromJson(
              {...out[type]!.toJson(), ...Map<String, dynamic>.from(json)},
              eventType: type);
        }
      } on FormatException {
        // قاعدة تالفة: يبقى الافتراضي المتوقف.
      }
    }
    return out;
  }

  Future<void> putRule(RuleConfig rule) =>
      UnitOfWork(db).run((txn) => txn.insert(
            'wa_rules',
            {
              'event_type': rule.eventType,
              'config_json': jsonEncode(rule.toJson()),
              'updated_at': clock().toUtc().toIso8601String(),
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          ));

  Future<Map<String, dynamic>> _settings() async {
    final out = <String, dynamic>{};
    for (final row in await db.query('settings')) {
      final key = '${row['key']}';
      if (key != 'messageTemplates' &&
          !key.startsWith('office') &&
          !key.startsWith('pay')) {
        continue;
      }
      try {
        out[key] = jsonDecode('${row['value_json']}');
      } on FormatException {
        // قيمة تالفة: يُستعمل الاحتياطي.
      }
    }
    return out;
  }

  Future<Renderer> _renderer() async {
    final settings = await _settings();
    final office = OfficeValues.from(settings);
    final legacyRaw = settings['messageTemplates'];
    final legacy =
        legacyRaw is Map ? Map<String, dynamic>.from(legacyRaw) : null;
    final active = {
      for (final row in await db.query('wa_active_templates'))
        '${row['event_type']}': '${row['variant_id']}'
    };
    final variants = {
      for (final row in await db.query('wa_templates'))
        '${row['event_type']}\u0000${row['variant_id']}': '${row['text']}'
    };
    return (templateKey, facts,
        {required int days, double amount = 0, double remainingDebt = 0}) {
      final id = active[templateKey];
      final custom = id == null || id == 'default'
          ? null
          : variants['$templateKey\u0000$id'];
      return MilanoCatalog.render(
        custom ?? MilanoStore.defaultTemplate(templateKey, legacy: legacy),
        facts,
        days: days,
        amount: amount,
        remainingDebt: remainingDebt,
        office: office,
        eventType: templateKey,
      );
    };
  }

  static DateTime? _portalInstant(Object? raw) {
    final wall = BaghdadTime.parse(raw);
    if (wall == null) return null;
    return DateTime.utc(wall.year, wall.month, wall.day, wall.hour,
            wall.minute, wall.second)
        .subtract(Baghdad.offset);
  }

  /// بيانات المشتركين من القاعدة المركزية. [withDebt] يتجنّب حساب الدين حين لا
  /// توجد قاعدة تحتاجه.
  Future<List<SubscriberFacts>> facts({required bool withDebt}) async {
    final now = clock().toUtc();
    return UnitOfWork(db).run((txn) async {
      final portal = await txn.query('portal_subscriptions');
      final locals = <String, List<Map<String, Object?>>>{};
      for (final row in await txn.query('subscribers')) {
        final id = '${row['portal_subscription_id'] ?? ''}';
        if (id.isNotEmpty) (locals[id] ??= []).add(row);
      }
      final consents = {
        for (final row in await txn.query('wa_consents'))
          '${row['subscriber_id']}': row
      };
      final stopped = {
        for (final row in await txn.query('wa_stopped'))
          '${row['subscriber_id']}'
      };
      final money = FinancialWriteSession(txn);
      final out = <SubscriberFacts>[];
      for (final row in portal) {
        final id = '${row['subscription_id']}';
        final matches = locals[id];
        if (matches == null) continue; // بلا سجل محلي لا يوجد هاتف
        var confirmed = matches.length == 1;
        final local = matches.first;
        var debt = 0.0;
        if (withDebt) {
          try {
            debt = await money.totalDebtFor(id);
          } catch (_) {
            confirmed = false;
          }
        }
        final consentRow = consents[id] ?? consents['${local['id']}'];
        out.add(SubscriberFacts(
          id: id,
          revision: 1,
          sourceUpdatedAt: now,
          name: '${local['name'] ?? ''}',
          phone:
              ReminderFlow.normalizePhone('${local['phone'] ?? ''}') ?? '',
          portalDataAsOf: DateTime.tryParse('${row['synced_at']}')?.toUtc(),
          expiresAt: _portalInstant(row['expires_at']),
          currentDebt: debt,
          identityConfirmed: confirmed,
          consent: _consent(consentRow),
          messagingStopped: stopped.contains(id) ||
              stopped.contains('${local['id']}') ||
              consentRow?['status'] == 'stopped',
        ));
      }
      return out;
    });
  }

  static Consent _consent(Map<String, Object?>? row) {
    if (row == null) return Consent.unknown;
    final status = switch ('${row['status']}') {
      'optedIn' => 'granted',
      'optedOut' || 'stopped' => 'denied',
      _ => 'unknown',
    };
    Set<String> types = consentableEventTypes;
    final raw = row['types_json'];
    if (raw != null) {
      try {
        final list = jsonDecode('$raw');
        types = list is List ? {for (final t in list) '$t'} : const {};
      } on FormatException {
        types = const {};
      }
    }
    return Consent(status: status, types: types);
  }

  Future<Set<String>> _handled() async {
    String strip(String key) => key.startsWith('dry:') ? key.substring(4) : key;
    return {
      for (final row in await db.query('wa_handled_events'))
        strip('${row['event_id']}'),
      for (final row in await db.query('wa_outbox',
          columns: ['business_key'], where: 'business_key IS NOT NULL'))
        strip('${row['business_key']}'),
    };
  }

  /// تقييم بلا أي كتابة ولا اتصال بالبوابة.
  Future<Evaluation> evaluate({bool preview = false}) async {
    final disabled = await _wa.disabledTypes();
    final active = await rules();
    final usable = <String, RuleConfig>{
      for (final type in timedTypes)
        if (!disabled.contains(type) &&
            active[type]!.enabled &&
            active[type]!.mode != RuleMode.off)
          type: active[type]!,
    };
    if (usable.isEmpty) return const Evaluation([], []);
    final mode = await _wa.stateValue(WhatsappService.sendModeKey);
    final engine = RulesEngine(
      rules: usable,
      render: await _renderer(),
      autoSend: true,
      dryRun: mode == 'dryRun',
      handledEventIds: await _handled(),
    );
    return engine.evaluate(
        clock().toUtc(),
        await facts(withDebt: usable.keys.any(_debtTypes.contains)),
        preview: preview);
  }

  /// دورة توليد واحدة. [force] يتجاوز الفاصل الزمني فقط، لا مفتاح التفعيل.
  Future<ReminderRun> run({bool force = false}) async {
    if (!primary) return const ReminderRun(skippedReason: 'backup_role');
    final gate = mayWrite;
    if (gate != null && !await gate()) {
      return const ReminderRun(skippedReason: 'write_fenced');
    }
    if (!await enabled()) return const ReminderRun(skippedReason: 'disabled');
    final target = sync;
    if (target == null) {
      return const ReminderRun(skippedReason: 'gateway_not_configured');
    }
    if (await _wa.emergencyStopActive()) {
      return const ReminderRun(skippedReason: 'emergency_stop');
    }
    final mode = await _wa.stateValue(WhatsappService.sendModeKey);
    if (mode != 'auto' && mode != 'dryRun') {
      return const ReminderRun(skippedReason: 'send_mode');
    }
    final now = clock().toUtc();
    final last = _lastAttempt;
    if (!force && last != null && now.difference(last) < interval) {
      return const ReminderRun(skippedReason: 'throttled');
    }
    _lastAttempt = now;

    final evaluation = await evaluate();
    final skipped = <String, int>{};
    for (final skip in evaluation.skipped) {
      skipped[skip.reason] = (skipped[skip.reason] ?? 0) + 1;
    }
    final ready = [
      for (final c in evaluation.candidates)
        if (!c.needsReview && c.message.violation == null) c.message
    ];
    final review = evaluation.candidates.length - ready.length;
    if (ready.isEmpty) return ReminderRun(review: review, skipped: skipped);

    final byId = {
      for (final f in await facts(withDebt: true)) f.id: f,
    };
    final revisions = await _syncSubscribers(
        target, [for (final id in {for (final m in ready) m.subscriberId}) byId[id]!]);

    var created = 0, duplicates = 0, rejected = 0;
    for (final message in ready) {
      final revision = revisions[message.subscriberId];
      if (revision == null) {
        rejected++;
        continue;
      }
      final payload = message.toJson()
        ..['subscriberRevision'] = revision
        ..['sourceUpdatedAt'] = now.toIso8601String();
      try {
        final outcome = await _wa.enqueuePrepared(
          opId: await ApiOperationId.derive(
              deviceId: 'server-reminders',
              idempotencyKey: message.idempotencyKey),
          subscriberId: message.subscriberId,
          kind: 'reminder',
          eventType: message.eventType,
          payload: payload,
          scheduledAt: message.scheduledAt,
          expiresAt: message.expiresAt,
          businessKey: message.idempotencyKey,
        );
        outcome.created ? created++ : duplicates++;
      } on StateError {
        rejected++;
      }
    }
    return ReminderRun(
        created: created,
        duplicates: duplicates,
        rejected: rejected,
        review: review,
        skipped: skipped);
  }

  /// يزامن المشتركين أصحاب الرسائل الجديدة فقط، ويحفظ المراجعة بعد قبولها.
  /// يرجع معرّف المشترك ← رقم المراجعة المقبولة.
  Future<Map<String, int>> _syncSubscribers(
      WaSubscriberSync target, List<SubscriberFacts> subs) async {
    final now = clock().toUtc();
    final known = {
      for (final row in await db.query('wa_revisions'))
        '${row['subscriber_id']}': ((row['rev'] as num?) ?? 0).toInt()
    };
    SubscriberSnapshot snapshot(SubscriberFacts f, int revision) =>
        SubscriberSnapshot(
          subscriberId: f.id,
          revision: revision,
          sourceUpdatedAt: now,
          name: f.name,
          phone: f.phone,
          expiresAt: f.expiresAt,
          portalDataAsOf: f.portalDataAsOf,
          currentDebt: f.currentDebt,
          consent: f.consent,
          messagingStopped: f.messagingStopped,
        );

    final accepted = <String, int>{};
    for (var start = 0; start < subs.length; start += 100) {
      final end = start + 100 < subs.length ? start + 100 : subs.length;
      var batch = [
        for (final f in subs.sublist(start, end))
          snapshot(f, (known[f.id] ?? 0) + 1)
      ];
      // محاولة ثانية واحدة فقط للتعارضات التي بياناتنا فيها أحدث فعلاً.
      for (var attempt = 0; attempt < 2 && batch.isNotEmpty; attempt++) {
        final result = await target.syncSubscribers(
            'rem-${now.microsecondsSinceEpoch}-$start-$attempt', batch);
        final sent = {for (final s in batch) s.subscriberId: s};
        for (final id in result.accepted) {
          final s = sent[id];
          if (s != null) accepted[id] = s.revision;
        }
        final retry = <SubscriberSnapshot>[];
        for (final conflict in result.conflicts) {
          final local = sent[conflict.id];
          if (local == null) continue;
          final decision = resolveConflict(local, conflict);
          if (decision.action != ConflictAction.resendNewer) continue;
          final f = subs.firstWhere((s) => s.id == conflict.id);
          retry.add(snapshot(f, decision.revision));
        }
        batch = retry;
      }
    }

    await UnitOfWork(db).run((txn) async {
      for (final f in subs) {
        final revision = accepted[f.id];
        if (revision == null) continue;
        await txn.insert(
          'wa_revisions',
          {
            'subscriber_id': f.id,
            'rev': revision,
            'at': now.toIso8601String(),
            'expires': f.expiresAt?.toIso8601String(),
            'debt': f.currentDebt,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
    return accepted;
  }
}
