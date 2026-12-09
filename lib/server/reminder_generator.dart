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
import 'portal_sync.dart';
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

/// مولّد التذكيرات الزمنية وتأكيدات التسديد/الدين/التجديد على السيرفر الرئيسي، بنفس
/// [RulesEngine] المستعمل في التطبيق (لا قواعد موازية).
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
    'afterExpiry',
    'debtReminder',
    'promiseDue',
  ];

  /// تأكيدات تُبنى من عمليات مالية ملتزمة.
  static const List<String> operationTypes = [
    'debtPaid',
    'debtPartial',
    'debtAdded',
    'archivedDebtPaid',
  ];

  /// تُبنى من تقدّم تاريخ الانتهاء الذي رصدته مزامنة البوابة، وأرقامها من
  /// عملية التفعيل المسجلة قرب ذلك الوقت. بلا عملية = مراجعة يدوية.
  static const List<String> renewalTypes = ['renewal', 'activation'];

  /// أقصى فرق بين رصد البوابة وتسجيل العملية (نفس مهلة التطبيق).
  static const Duration renewalMatchWindow = Duration(hours: 6);

  static const Set<String> _debtTypes = {'debtReminder', 'promiseDue'};
  static const String enabledAtKey = 'reminders_enabled_at';

  DateTime? _lastAttempt;

  WhatsappService get _wa => WhatsappService(db: db, now: clock);

  Future<bool> enabled() async => await _wa.stateValue(enabledKey) == true;

  /// وقت التفعيل يُحفظ: لا تأكيد لعملية سبقته.
  Future<void> setEnabled(bool value) async {
    final was = await enabled();
    final stamp = clock().toUtc().toIso8601String();
    await UnitOfWork(db).run((txn) async {
      Future<void> put(String key, Object? v) => txn.insert(
            'wa_state',
            {'key': key, 'value_json': jsonEncode(v), 'updated_at': stamp},
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
      await put(enabledKey, value);
      if (value && !was) await put(enabledAtKey, stamp);
    });
  }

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

  Future<({Renderer timed, OpRenderer operation})> _renderer() async {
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
    String text(String key) {
      final id = active[key];
      final custom =
          id == null || id == 'default' ? null : variants['$key\u0000$id'];
      return custom ?? MilanoStore.defaultTemplate(key, legacy: legacy);
    }

    String timed(String key, SubscriberFacts f,
            {required int days,
            double amount = 0,
            double remainingDebt = 0}) =>
        MilanoCatalog.render(text(key), f,
            days: days,
            amount: amount,
            remainingDebt: remainingDebt,
            office: office,
            eventType: key);

    ({String text, bool missingData}) operation(
        String key, SubscriberFacts f, OpFigures x) {
      final template = text(key);
      // نفس شرط التطبيق: رقم يحتاجه القالب وغير معروف = مراجعة يدوية.
      final missing =
          (template.contains('{paidAmount}') && x.paidAmount == null) ||
              (template.contains('{subscriptionAmount}') &&
                  (x.subscriptionAmount ?? f.price) <= 0);
      return (
        text: MilanoCatalog.render(template, f,
            days: 0,
            amount: x.amount,
            remainingDebt: f.currentDebt,
            office: office,
            eventType: x.eventType,
            paidAmount: x.paidAmount,
            subscriptionAmount: x.subscriptionAmount,
            previousDebt: x.previousDebt,
            addedDebt: x.addedDebt),
        missingData: missing,
      );
    }

    return (timed: timed, operation: operation);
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
      final promises = await money.debtPromises();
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
          promiseAt: _promiseInstant(promises[id]),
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

  /// ظهر يوم الوعد بتوقيت بغداد (نفس `appFacts` في التطبيق).
  static DateTime? _promiseInstant(Object? promise) {
    final day = promise is Map ? DateTime.tryParse('${promise['d']}') : null;
    return day == null
        ? null
        : DateTime.utc(day.year, day.month, day.day, 12)
            .subtract(Baghdad.offset);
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
      for (final type in [...timedTypes, ...operationTypes, ...renewalTypes])
        if (!disabled.contains(type) &&
            active[type]!.enabled &&
            active[type]!.mode != RuleMode.off)
          type: active[type]!,
    };
    if (usable.isEmpty) return const Evaluation([], []);
    final mode = await _wa.stateValue(WhatsappService.sendModeKey);
    final renderer = await _renderer();
    final engine = RulesEngine(
      rules: usable,
      render: renderer.timed,
      renderOp: renderer.operation,
      autoSend: true,
      dryRun: mode == 'dryRun',
      handledEventIds: await _handled(),
    );
    final confirms = usable.keys.any(operationTypes.contains);
    final renews = usable.keys.any(renewalTypes.contains);
    final subs = await facts(
        withDebt: confirms || renews || usable.keys.any(_debtTypes.contains));
    final timed = engine.evaluate(clock().toUtc(), subs, preview: preview);
    if (!confirms && !renews) return timed;
    final extra = [
      if (confirms) await _confirmations(engine, subs),
      if (renews) await _renewals(engine, subs),
    ];
    return Evaluation(
      [...timed.candidates, for (final e in extra) ...e.candidates],
      [...timed.skipped, for (final e in extra) ...e.skipped],
      timed.forecast,
    );
  }

  /// لا تأكيد لما سبق التفعيل ولا لما هو أقدم من 24 ساعة. null = لم تُفعَّل.
  Future<DateTime?> _confirmationsSince() async {
    final enabledAt =
        DateTime.tryParse('${await _wa.stateValue(enabledAtKey) ?? ''}')
            ?.toUtc();
    if (enabledAt == null) return null;
    final dayAgo = clock().toUtc().subtract(const Duration(hours: 24));
    return enabledAt.isAfter(dayAgo) ? enabledAt : dayAgo;
  }

  Future<Map<String, Object?>?> _activationNear(
      Set<String> subjects, DateTime seen, DateTime since) async {
    final marks = List.filled(subjects.length, '?').join(',');
    for (final row in await db.query('operations',
        where: "status = 'committed' AND kind = 'activation' "
            'AND subject_id IN ($marks) AND committed_at >= ?',
        whereArgs: [...subjects, since.toIso8601String()],
        orderBy: 'committed_at DESC')) {
      final at = DateTime.tryParse('${row['committed_at']}')?.toUtc();
      if (at != null && at.difference(seen).abs() <= renewalMatchWindow) {
        return row;
      }
    }
    return null;
  }

  /// أرقام الرسالة من العملية. المقبوض = المبلغ ناقص ما أضافته على الدين.
  static OpFigures? _activationFigures(
      String type, Map<String, Object?> op, double currentDebt) {
    final amount = (op['amount'] as num?)?.toDouble() ?? 0;
    try {
      final result = jsonDecode('${op['result_json']}');
      if (result is! Map) return null;
      final before = result['previousDebt'], after = result['balanceAfter'];
      if (before is! num || after is! num) return null;
      if ((after - currentDebt).abs() > 0.0001) return null;
      final added = after.toDouble() - before.toDouble();
      return OpFigures(type,
          amount: amount,
          paidAmount: amount - added,
          subscriptionAmount: amount,
          previousDebt: before.toDouble(),
          addedDebt: added);
    } on FormatException {
      return null;
    }
  }

  Future<Evaluation> _renewals(
      RulesEngine engine, List<SubscriberFacts> subs) async {
    final since = await _confirmationsSince();
    if (since == null) return const Evaluation([], []);
    final byId = {for (final f in subs) f.id: f};
    final localIds = <String, Set<String>>{};
    for (final row in await db
        .query('subscribers', columns: ['id', 'portal_subscription_id'])) {
      (localIds['${row['portal_subscription_id'] ?? ''}'] ??= {})
          .add('${row['id']}');
    }
    final out = <Candidate>[];
    final skipped = <Skip>[];
    for (final row in await db.query('wa_state',
        where: 'key LIKE ?',
        whereArgs: ['${PortalSync.renewalPrefix}%'],
        orderBy: 'key')) {
      final id = '${row['key']}'.substring(PortalSync.renewalPrefix.length);
      final f = byId[id];
      Object? event;
      try {
        event = jsonDecode('${row['value_json']}');
      } on FormatException {
        event = null;
      }
      if (f == null || event is! Map) continue;
      final seen = DateTime.tryParse('${event['at']}')?.toUtc();
      if (seen == null || seen.isBefore(since)) continue;
      final kind = '${event['kind']}';
      final type = kind == 'renewal' ? 'renewal' : 'activation';
      final expires = f.expiresAt;
      if (expires == null || expires != _portalInstant(event['expires'])) {
        skipped.add(Skip(f.id, type, 'expiry_changed'));
        continue;
      }
      final op =
          await _activationNear({id, ...?localIds[id]}, seen, since);
      if (op == null && kind == 'new') continue;
      OpFigures? figures;
      if (op != null) {
        figures = _activationFigures(type, op, f.currentDebt);
        if (figures == null) {
          skipped.add(Skip(f.id, type, 'balance_changed'));
          continue;
        }
      }
      final result = engine.onRenewal(f,
          opId: 'renew-$id-${Baghdad.dayKey(expires)}',
          now: clock().toUtc(),
          type: type,
          figures: figures);
      if (result.confirm != null) out.add(result.confirm!);
      if (result.skipped != null) skipped.add(result.skipped!);
    }
    return Evaluation(out, skipped);
  }

  Future<bool> _reversed(String opId) async => (await db.rawQuery(
        'SELECT 1 FROM audit_corrections WHERE instr(raw_json, ?) > 0 '
        'AND instr(raw_json, ?) > 0 LIMIT 1',
        ['"kind":"reversal"', '"targetOpId":${jsonEncode(opId)}'],
      ))
          .isNotEmpty;

  /// تأكيد لكل تسديد أو إضافة دين ملتزمة خلال آخر 24 ساعة وبعد التفعيل، فقط
  /// إذا بقي الرصيد كما تركته العملية (وإلا فأرقام الرسالة قديمة). تأكيد الدين
  /// المؤرشف لا يذكر رصيداً، فيكفيه ألا تكون العملية معكوسة.
  Future<Evaluation> _confirmations(
      RulesEngine engine, List<SubscriberFacts> subs) async {
    final now = clock().toUtc();
    final since = await _confirmationsSince();
    if (since == null) return const Evaluation([], []);
    final byId = {for (final f in subs) f.id: f};
    final portalIdOf = {
      for (final row in await db.query('subscribers',
          columns: ['id', 'portal_subscription_id']))
        '${row['id']}': '${row['portal_subscription_id'] ?? ''}'
    };
    final out = <Candidate>[];
    final skipped = <Skip>[];
    for (final row in await db.query('operations',
        where: "status = 'committed' "
            "AND kind IN ('payment', 'charge', 'archived_debt_payment') "
            'AND committed_at >= ?',
        whereArgs: [since.toIso8601String()],
        orderBy: 'committed_at ASC')) {
      final subject = '${row['subject_id'] ?? ''}';
      final f = byId[subject] ?? byId[portalIdOf[subject]];
      final amount = (row['amount'] as num?)?.toDouble() ?? 0;
      if (f == null || amount <= 0) continue;
      if (row['kind'] == 'archived_debt_payment') {
        const type = 'archivedDebtPaid';
        if (await _reversed('${row['op_id']}')) {
          skipped.add(Skip(f.id, type, 'reversed'));
          continue;
        }
        final archived = engine.onOperation(
          f,
          type: type,
          opId: '${row['op_id']}',
          now: now,
          amount: amount,
          figures: OpFigures(type, amount: amount, paidAmount: amount),
        );
        if (archived.c != null) out.add(archived.c!);
        if (archived.s != null) skipped.add(archived.s!);
        continue;
      }
      double? after;
      try {
        final result = jsonDecode('${row['result_json']}');
        final raw = result is Map ? result['balanceAfter'] : null;
        if (raw is num) after = raw.toDouble();
      } on FormatException {
        after = null;
      }
      final charge = row['kind'] == 'charge';
      final type = charge
          ? 'debtAdded'
          : (after != null && after <= 0 ? 'debtPaid' : 'debtPartial');
      if (after == null || (after - f.currentDebt).abs() > 0.0001) {
        skipped.add(Skip(f.id, type, 'balance_changed'));
        continue;
      }
      final result = engine.onOperation(
        f,
        type: type,
        opId: '${row['op_id']}',
        now: now,
        amount: amount,
        figures: OpFigures(
          type,
          amount: amount,
          paidAmount: charge ? null : amount,
          addedDebt: charge ? amount : null,
          previousDebt: charge ? after - amount : after + amount,
        ),
      );
      if (result.c != null) out.add(result.c!);
      if (result.s != null) skipped.add(result.s!);
    }
    return Evaluation(out, skipped);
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
          kind: operationTypes.contains(message.eventType) ||
                  renewalTypes.contains(message.eventType)
              ? 'operation'
              : 'reminder',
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
