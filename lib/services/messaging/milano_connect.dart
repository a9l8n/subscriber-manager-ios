import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../../models/subscriber.dart';
import '../app_state.dart';
import '../message_templates.dart';
import '../reminder_flow.dart';
import 'gateway_client.dart';
import 'gateway_models.dart';
import 'milano_catalog.dart';
import 'milano_store.dart';
import 'outbox.dart';
import 'rules_engine.dart';

/// مخزن مفتاح الربط. التطبيق: Secure Storage (Keychain). الاختبارات: بالذاكرة.
abstract class TokenVault {
  Future<String?> read();
  Future<void> write(String token);
  Future<void> delete();
}

class SecureTokenVault implements TokenVault {
  static const _key = 'milano_connect_token';
  static const _s = FlutterSecureStorage();
  @override
  Future<String?> read() => _s.read(key: _key);
  @override
  Future<void> write(String token) => _s.write(key: _key, value: token);
  @override
  Future<void> delete() => _s.delete(key: _key);
}

class MemoryTokenVault implements TokenVault {
  String? token;
  MemoryTokenVault([this.token]);
  @override
  Future<String?> read() async => token;
  @override
  Future<void> write(String t) async => token = t;
  @override
  Future<void> delete() async => token = null;
}

class _StoreCredentials implements GatewayCredentials {
  final MilanoStore store;
  final TokenVault vault;
  _StoreCredentials(this.store, this.vault);
  @override
  Future<Uri?> baseUrl() async =>
      store.serverUrl.trim().isEmpty ? null : Uri.tryParse(store.serverUrl.trim());
  @override
  Future<String?> token() => vault.read();
}

/// عنصر بطابور العرض (رسالة بالسيرفر أو رسالة محلية تنتظر المراجعة).
class QueueItem {
  final String subscriberId, name, eventType;
  final DateTime? at;
  final MessageStatus status;
  final String? holdReason, error;
  final GatewayMessage? server;
  final Candidate? local;
  const QueueItem({
    required this.subscriberId,
    required this.name,
    required this.eventType,
    required this.at,
    required this.status,
    this.holdReason,
    this.error,
    this.server,
    this.local,
  });

  bool get manualOnly => local?.manualOnly == true;
  bool get needsAttention =>
      status == MessageStatus.held ||
      status == MessageStatus.failed ||
      status == MessageStatus.unknown ||
      manualOnly;
}

/// مركز الواتساب الذكي: يربط محرك القواعد والـ Outbox والعميل ببيانات التطبيق.
///
/// ضمانات:
/// - الإرسال التلقائي متوقف افتراضياً (وضع يدوي) ويُفعَّل يدوياً فقط.
/// - الإيقاف الطارئ يمنع أي إرسال جديد فوراً؛ الإلغاء والمزامنة يستمرون.
/// - موافقة غير محددة أو نوع غير موافق عليه = مراجعة وإرسال يدوي فقط (لا يمر بالسيرفر).
/// - التسديد أو التجديد يرسل طلب إلغاء للتذكيرات المعلّقة دائماً (حتى لو القاعدة متوقفة).
/// - وضع التجربة لا يرسل شيئاً، والحدث المُحاكى ما يرجع رسالة حقيقية.
/// - ما يُسجَّل المفتاح أو نص الرسالة بأي سجل.
class MilanoConnect extends ChangeNotifier {
  final MilanoStore store;
  final TokenVault vault;
  final List<SubscriberFacts> Function() facts;
  final Map<String, String> Function() office;
  final Map<String, dynamic>? Function() legacyTemplates;
  final DateTime Function() now;
  final Future<bool> Function(Uri) launch;
  final http.Client? _http;

  late final GatewayClient client;
  late final Outbox outbox;

  MilanoConnect({
    required this.store,
    required this.vault,
    required this.facts,
    Map<String, String> Function()? office,
    Map<String, dynamic>? Function()? legacyTemplates,
    DateTime Function()? now,
    Future<bool> Function(Uri)? launch,
    http.Client? httpClient,
  })  : office = office ?? (() => const {}),
        legacyTemplates = legacyTemplates ?? (() => null),
        now = now ?? (() => DateTime.now().toUtc()),
        launch = launch ?? _launchExternal,
        _http = httpClient {
    client = GatewayClient(_StoreCredentials(store, vault), client: _http, now: this.now);
    outbox = Outbox(StoreOutbox(store));
  }

  static Future<bool> _launchExternal(Uri u) =>
      launchUrl(u, mode: LaunchMode.externalApplication);

  static MilanoConnect? _i;

  /// النسخة الحقيقية بالتطبيق (ملف محلي + Keychain + بيانات AppState).
  static MilanoConnect get i => _i ??= MilanoConnect(
        store: MilanoStore(FileMilanoPersistence()),
        vault: SecureTokenVault(),
        facts: appFacts,
        office: MessageTemplates.officeValues,
        legacyTemplates: () {
          final v = AppState.i.settings['messageTemplates'];
          return v is Map ? Map<String, dynamic>.from(v) : null;
        },
      );

  // ───────── الحالة ─────────
  bool ready = false;
  bool busy = false;
  bool hasToken = false;
  GatewayStatus? status;
  DateTime? statusAt;
  GatewayError? lastError;
  List<GatewayMessage> serverMessages = const [];
  List<Candidate> review = const [];
  List<Skip> skipped = const [];
  int pendingOps = 0;
  List<Map<String, dynamic>> rejectedOps = const [];
  bool needsSourceRefresh = false;
  DateTime? lastEvaluationAt;
  final Map<String, String> _names = {};
  Timer? _poll;
  Timer? _appDebounce;
  Future<void>? _initFuture;
  bool _listening = false;

  /// كل كتابة على الـ Outbox تمشي بالدور (ما تتسابق كتابتين فتضيع وحدة).
  Future<void> _chain = Future.value();
  Future<T> _serial<T>(Future<T> Function() f) {
    final r = _chain.then((_) => f());
    _chain = r.then((_) {}, onError: (_) {});
    return r;
  }

  /// رسائل العمليات المنتظرة للمراجعة (محفوظة بالملف).
  List<Candidate> get _opReview => [
        for (final j in store.opReview)
          if (j['m'] is Map)
            Candidate(OutgoingMessage.fromJson(Map<String, dynamic>.from(j['m'] as Map)),
                j['r'] != false,
                manualOnly: j['manual'] == true)
      ];

  void _keepOpReview(Candidate c) {
    final id = c.message.eventId;
    if (store.opReview.any((j) => (j['m'] as Map?)?['eventId'] == id)) return;
    store.opReview.add({'m': c.message.toJson(), 'r': c.needsReview, 'manual': c.manualOnly});
    store.save();
  }

  void _dropOpReview(String eventId) {
    final n = store.opReview.length;
    store.opReview.removeWhere((j) => (j['m'] as Map?)?['eventId'] == eventId);
    if (store.opReview.length != n) store.save();
  }

  bool get configured => store.serverUrl.trim().isNotEmpty && hasToken;
  bool get emergency => store.emergencyStop;
  SendMode get mode => store.sendMode;

  Future<void> init() => _initFuture ??= _init();

  Future<void> _init() async {
    await store.load();
    hasToken = ((await vault.read()) ?? '').isNotEmpty;
    await _countOutbox();
    ready = true;
    notifyListeners();
  }

  /// يتابع تغيّرات بيانات التطبيق (تسديد، تجديد، تعديل رقم…) ويرسل الإلغاء/المزامنة بسرعة.
  void attachToApp() {
    if (_listening) return;
    _listening = true;
    AppState.i.addListener(_onAppChanged);
  }

  void _onAppChanged() {
    if (!configured) return; // بلا ربط: التقييم المحلي يصير عند فتح المركز
    _appDebounce?.cancel();
    _appDebounce = Timer(const Duration(seconds: 3), () => unawaited(refresh(fetch: false)));
  }

  void startPolling([Duration every = const Duration(seconds: 30)]) {
    _poll?.cancel();
    _poll = Timer.periodic(every, (_) => unawaited(refresh()));
  }

  void stopPolling() {
    _poll?.cancel();
    _poll = null;
  }

  @override
  void dispose() {
    stopPolling();
    _appDebounce?.cancel();
    if (_listening) AppState.i.removeListener(_onAppChanged);
    store.dispose();
    super.dispose();
  }

  Future<void> _countOutbox() async {
    pendingOps = (await outbox.pending()).length;
    rejectedOps = await outbox.rejected();
  }

  String nameOf(String id) => _names[id] ?? id;

  // ───────── الدورة الكاملة ─────────
  bool _running = false;

  /// [fetch]: جلب الحالة والرسائل من السيرفر. [evaluate]: تقييم القواعد.
  Future<void> refresh({bool fetch = true, bool evaluate = true}) async {
    await init();
    if (_running) return;
    _running = true;
    busy = true;
    notifyListeners();
    try {
      final list = facts();
      for (final f in list) {
        _names[f.id] = f.name;
      }
      final tracked = _track(list);
      if (evaluate) {
        _evaluate(tracked);
      } else {
        _routeOps();
      }
      if (configured) {
        try {
          if (fetch) {
            status = await client.status();
            statusAt = now();
            // الإيقاف الطارئ محلي مفعّل والسيرفر ما زال شغّال (مثلاً فشل الطلب سابقاً): نعيده
            if (store.emergencyStop && status?.paused == false) {
              await client.pause('emergency_stop');
              status = await client.status();
            }
          }
          final rep = await _serial(() => outbox.flush(client,
              onConflicts: (c) => _onConflicts(c, tracked), sends: !store.emergencyStop));
          if (rep.done > 0) {
            store.lastFlushAt = now();
            store.save();
          }
          lastError = rep.stoppedBy;
          if (fetch) {
            serverMessages = (await client.messages(limit: 200)).items;
          }
        } on GatewayError catch (e) {
          lastError = e;
        }
      } else {
        lastError = null;
      }
      await _chain;
      await _countOutbox();
    } finally {
      _running = false;
      busy = false;
      notifyListeners();
    }
  }

  // ───────── تتبّع المراجعات والأحداث المالية ─────────
  String _fp(SubscriberFacts f) => [
        f.name,
        f.phone,
        f.expiresAt?.toUtc().toIso8601String() ?? '',
        f.currentDebt.toStringAsFixed(0),
        f.consent.status,
        (f.consent.types.toList()..sort()).join(','),
        f.messagingStopped,
        f.identityConfirmed,
      ].join('|');

  SubscriberSnapshot _snap(SubscriberFacts f) => SubscriberSnapshot(
        subscriberId: f.id,
        revision: f.revision,
        sourceUpdatedAt: f.sourceUpdatedAt,
        name: f.name,
        phone: f.phone,
        expiresAt: f.expiresAt,
        portalDataAsOf: f.portalDataAsOf,
        currentDebt: f.currentDebt,
        consent: f.consent,
        messagingStopped: f.messagingStopped,
      );

  SubscriberFacts _withRev(SubscriberFacts f, int rev, DateTime at) => SubscriberFacts(
        id: f.id,
        revision: rev,
        sourceUpdatedAt: at,
        name: f.name,
        phone: f.phone,
        portalDataAsOf: f.portalDataAsOf,
        expiresAt: f.expiresAt,
        promiseAt: f.promiseAt,
        startAt: f.startAt,
        price: f.price,
        currentDebt: f.currentDebt,
        identityConfirmed: f.identityConfirmed,
        consent: store.consentOf(f.id),
        messagingStopped: store.stopped.contains(f.id),
      );

  /// يحدّث رقم المراجعة لكل مشترك تغيّرت بياناته فعلاً (بصمة)، ويكتشف التسديد والتجديد
  /// فيرسل طلبات الإلغاء ورسائل التأكيد. يرجع البيانات بأرقام المراجعة المحدّثة.
  List<SubscriberFacts> _track(List<SubscriberFacts> raw) {
    final t = now();
    final out = <SubscriberFacts>[];
    final changes = <SubscriberSnapshot>[];
    final eng = _engine();
    final firstSync = configured && store.lastFullSyncAt == null;
    var changed = false;
    for (final r in raw) {
      final f0 = _withRev(r, 1, t);
      final fp = _fp(f0);
      final rec = store.revisions[r.id];
      if (rec == null) {
        final f = _withRev(r, 1, r.sourceUpdatedAt);
        store.revisions[r.id] = {
          'rev': 1, 'fp': fp, 'at': f.sourceUpdatedAt.toIso8601String(),
          'exp': r.expiresAt?.toIso8601String(), 'debt': r.currentDebt,
        };
        changed = true;
        out.add(f);
        if (configured) changes.add(_snap(f));
        continue;
      }
      var rev = (rec['rev'] as num?)?.toInt() ?? 1;
      var at = DateTime.tryParse('${rec['at']}') ?? t;
      if (rec['fp'] != fp) {
        changed = true;
        rev++;
        at = t;
        final f = _withRev(r, rev, at);
        final oldDebt = (rec['debt'] as num?)?.toDouble() ?? 0;
        final oldExp = DateTime.tryParse('${rec['exp'] ?? ''}');
        store.revisions[r.id] = {
          'rev': rev, 'fp': fp, 'at': at.toIso8601String(),
          'exp': r.expiresAt?.toIso8601String(), 'debt': r.currentDebt,
        };
        if (configured) changes.add(_snap(f));
        // تسديد: الدين نزل → إلغاء تذكيرات الدين المعلّقة (+ تأكيد إن كانت قاعدته مفعّلة)
        if (r.currentDebt < oldDebt - 0.5) {
          final x = eng.onPayment(f,
              opId: 'pay-${r.id}-r$rev', amount: oldDebt - r.currentDebt, now: t);
          _queueCancel(x.cancel);
          if (x.confirm != null) _immediate.add(x.confirm!);
        } else if (r.currentDebt > oldDebt + 0.5) {
          final x = eng.onOperation(f,
              type: 'debtAdded', opId: 'debt-${r.id}-r$rev', now: t,
              amount: r.currentDebt - oldDebt);
          if (x.c != null) _immediate.add(x.c!);
        }
        // تجديد: تاريخ الانتهاء تقدّم فعلاً → إلغاء تذكيرات الانتهاء (+ تأكيد التجديد)
        final exp = r.expiresAt;
        if (oldExp != null && exp != null && exp.isAfter(oldExp.add(const Duration(hours: 1)))) {
          final x = eng.onRenewal(f, opId: 'renew-${r.id}-${Baghdad.dayKey(exp)}', now: t);
          _queueCancel(x.cancel);
          if (x.confirm != null) _immediate.add(x.confirm!);
        }
        out.add(f);
      } else {
        final f = _withRev(r, rev, at);
        out.add(f);
        if (firstSync) changes.add(_snap(f));
      }
    }
    // مشترك انحذف من البيانات (والقائمة محمّلة فعلاً) → لقطة حذف
    if (raw.isNotEmpty) {
      final ids = {for (final r in raw) r.id};
      final gone = store.revisions.keys.where((k) => !ids.contains(k)).toList();
      for (final id in gone) {
        changed = true;
        final rec = store.revisions.remove(id)!;
        if (configured) {
          changes.add(SubscriberSnapshot(
              subscriberId: id,
              revision: ((rec['rev'] as num?)?.toInt() ?? 1) + 1,
              sourceUpdatedAt: t,
              deleted: true));
        }
      }
    }
    if (changes.isNotEmpty) {
      for (var i = 0; i < changes.length; i += 200) {
        final part = changes.sublist(i, i + 200 > changes.length ? changes.length : i + 200);
        _serial(() => outbox.addSync('b${t.millisecondsSinceEpoch}-$i', part));
      }
      if (firstSync) store.lastFullSyncAt = t;
      changed = true;
    }
    if (changed) store.save();
    return out;
  }

  /// رسائل التأكيد الناتجة عن آخر تتبّع (تُوجَّه بعد التقييم).
  final List<Candidate> _immediate = [];

  void _queueCancel(CancelRequest c) {
    if (!configured) return;
    _serial(() => outbox.addCancel(
        requestId: c.requestId,
        subscriberId: c.subscriberId,
        eventTypes: c.eventTypes,
        reason: c.reason,
        sourceOpId: c.sourceOpId));
    store.log(c.subscriberId,
        CommEntry(now(), c.eventTypes.first, 'local', 'cancel_requested', c.reason));
  }

  void _onConflicts(List<SyncConflict> cs, List<SubscriberFacts> tracked) {
    final byId = {for (final f in tracked) f.id: f};
    for (final c in cs) {
      final f = byId[c.id];
      if (f == null) continue;
      final r = resolveConflict(_snap(f), c);
      if (r.action == ConflictAction.resendNewer) {
        final rec = store.revisions[c.id];
        if (rec != null) rec['rev'] = r.revision;
        _serial(() => outbox.addSync('conflict-${c.id}-${r.revision}',
            [_snap(_withRev(f, r.revision, f.sourceUpdatedAt))]));
      } else {
        needsSourceRefresh = true; // نحدّث من البوابة أولاً؛ ما نرفع الرقم عشوائياً
      }
    }
  }

  // ───────── التقييم والتوجيه ─────────
  RulesEngine _engine() => RulesEngine(
        rules: store.rules,
        render: _render,
        autoSend: store.sendMode == SendMode.auto && !store.emergencyStop,
        dryRun: store.sendMode == SendMode.dryRun,
        handledEventIds: store.handled.keys.toSet(),
      );

  String _render(String key, SubscriberFacts f,
          {required int days, double amount = 0, double remainingDebt = 0}) =>
      MilanoCatalog.render(store.templateText(key, legacy: legacyTemplates()), f,
          days: days, amount: amount, remainingDebt: remainingDebt, office: office());

  void _evaluate(List<SubscriberFacts> list) {
    final e = _engine().evaluate(now(), list);
    skipped = e.skipped;
    // المراجعة تُبنى من جديد كل تقييم (ما معالَج يطلع، والمتغيّر يتحدث نصه)
    review = [];
    _route(e.candidates);
    _routeOps();
    lastEvaluationAt = now();
  }

  /// رسائل العمليات: الجديدة + المحفوظة للمراجعة (المنتهية صلاحيتها تنشال).
  void _routeOps() {
    final t = now();
    store.opReview.removeWhere((j) {
      final exp = DateTime.tryParse('${(j['m'] as Map?)?['expiresAt'] ?? ''}');
      return exp == null || exp.isBefore(t);
    });
    final saved = _opReview;
    final fresh = [..._immediate];
    _immediate.clear();
    review = [
      for (final c in review)
        if (!saved.any((x) => x.message.eventId == c.message.eventId)) c
    ];
    _route([...saved, ...fresh], immediate: true, ops: true);
  }

  /// التوجيه: تلقائي → Outbox، تجربة → محاكاة، غير ذلك → المراجعة.
  void _route(List<Candidate> cs, {bool immediate = false, bool ops = false}) {
    final t = now();
    final next = [...review];
    void keep(Candidate c) {
      next.add(c);
      if (ops) _keepOpReview(c);
    }

    for (final c in cs) {
      final m = c.message;
      if (store.handled.containsKey(m.eventId)) {
        if (ops) _dropOpReview(m.eventId);
        continue;
      }
      // الإرسال الفعلي يبدأ بوقته فقط؛ المبكر يبقى بالمراجعة/الطابور القادم
      final due = immediate || !m.scheduledAt.isAfter(t);
      if (c.manualOnly) {
        keep(c);
        continue;
      }
      if (m.dryRun) {
        if (!due) {
          keep(c);
          continue;
        }
        if (configured) _serial(() => outbox.addEnqueue(m));
        store.markHandled(m.eventId, t);
        if (ops) _dropOpReview(m.eventId);
        store.log(m.subscriberId,
            CommEntry(t, m.eventType, 'dry', configured ? 'simulated_sent' : 'simulated_local'));
        continue;
      }
      if (!c.needsReview && configured && !store.emergencyStop && store.sendMode == SendMode.auto) {
        if (!due) {
          keep(c);
          continue;
        }
        _serial(() => outbox.addEnqueue(m));
        store.markHandled(m.eventId, t);
        if (ops) _dropOpReview(m.eventId);
        store.log(m.subscriberId, CommEntry(t, m.eventType, 'gateway', 'queued'));
        continue;
      }
      keep(c);
    }
    next.sort((a, b) => a.message.scheduledAt.compareTo(b.message.scheduledAt));
    review = next;
  }

  // ───────── إجراءات المراجعة ─────────
  /// إرسال يدوي: يفتح واتساب بالنص الجاهز للمراجعة. فتح واتساب ليس دليل إرسال.
  Future<bool> sendManually(Candidate c) async {
    final m = c.message;
    final phone = ReminderFlow.normalizePhone(m.phone);
    if (phone == null) return false;
    final ok = await launch(Uri.https('wa.me', '/$phone', {'text': m.text}));
    if (ok) {
      store.markHandled(m.eventId, now());
      store.log(m.subscriberId, CommEntry(now(), m.eventType, 'manual', 'opened'));
      _dropOpReview(m.eventId);
      review = [for (final x in review) if (x.message.eventId != m.eventId) x];
      notifyListeners();
    }
    return ok;
  }

  /// موافقة على رسالة مراجعة لترسل عبر السيرفر (مسموح فقط بموافقة المشترك على النوع).
  Future<String?> approve(Candidate c) async {
    if (c.manualOnly) return 'هذي الرسالة يدوية فقط: موافقة المشترك ما تشمل هذا النوع';
    if (store.emergencyStop) return 'الإيقاف الطارئ مفعّل';
    if (!configured) return 'السيرفر غير مربوط';
    final m = c.message;
    await _serial(() => outbox.addEnqueue(m));
    store.markHandled(m.eventId, now());
    _dropOpReview(m.eventId);
    store.log(m.subscriberId, CommEntry(now(), m.eventType,
        m.dryRun ? 'dry' : 'gateway', m.dryRun ? 'simulated_sent' : 'queued'));
    review = [for (final x in review) if (x.message.eventId != m.eventId) x];
    notifyListeners();
    unawaited(refresh(evaluate: false));
    return null;
  }

  /// تجاهل رسالة مراجعة (ما ترجع لنفس الحدث).
  void dismiss(Candidate c) {
    store.markHandled(c.message.eventId, now());
    _dropOpReview(c.message.eventId);
    store.log(c.message.subscriberId,
        CommEntry(now(), c.message.eventType, 'local', 'dismissed'));
    review = [for (final x in review) if (x.message.eventId != c.message.eventId) x];
    notifyListeners();
  }

  Future<String?> cancelServer(GatewayMessage m) async {
    try {
      await client.cancel(m.id);
      store.log(m.subscriberId, CommEntry(now(), m.eventType, 'gateway', 'cancelled'));
      await refresh(evaluate: false);
      return null;
    } on GatewayError catch (e) {
      return e.message;
    }
  }

  /// إسقاط عملية مرفوضة نهائياً من الصندوق بعد مراجعتها.
  Future<void> dropRejected(String opId) async {
    store.outboxOps.removeWhere((o) => o['id'] == opId);
    store.save();
    await _countOutbox();
    notifyListeners();
  }

  // ───────── التحكم ─────────
  Future<void> setSendMode(SendMode m) async {
    store.sendMode = m;
    store.save();
    notifyListeners();
    await refresh(fetch: false);
  }

  /// الإيقاف الطارئ: محلياً فوراً (يمنع أي إرسال جديد) + طلب إيقاف السيرفر إن أمكن.
  /// يرجع رسالة خطأ السيرفر إن فشل (الإيقاف المحلي يبقى فعال).
  Future<String?> setEmergency(bool on) async {
    store.emergencyStop = on;
    store.emergencyAt = on ? now() : null;
    store.save();
    notifyListeners();
    if (!configured) return null;
    try {
      if (on) {
        await client.pause('emergency_stop');
      } else {
        await client.resume();
      }
      status = await client.status();
      statusAt = now();
      notifyListeners();
      return null;
    } on GatewayError catch (e) {
      lastError = e;
      notifyListeners();
      return e.message;
    }
  }

  void setRule(RuleConfig r) {
    store.rules = {...store.rules, r.eventType: r};
    store.save();
    notifyListeners();
  }

  // ───────── القوالب ─────────
  String templateText(String type) => store.templateText(type, legacy: legacyTemplates());
  String defaultTemplate(String type) =>
      MilanoStore.defaultTemplate(type, legacy: legacyTemplates());

  List<TemplateVariant> variantsOf(String type) => store.variants[type] ?? const [];
  String activeVariant(String type) => store.activeTemplate[type] ?? 'default';

  /// حفظ نسخة (جديدة أو تعديل). القالب القديم للمستخدم ما يُعدَّل أبداً.
  void saveVariant(String type, TemplateVariant v, {bool activate = true}) {
    final l = [...variantsOf(type)];
    final i = l.indexWhere((x) => x.id == v.id);
    if (i >= 0) {
      l[i] = v;
    } else {
      l.add(v);
    }
    store.variants[type] = l;
    if (activate) store.activeTemplate[type] = v.id;
    store.save();
    notifyListeners();
  }

  void activateVariant(String type, String id) {
    store.activeTemplate[type] = id;
    store.save();
    notifyListeners();
  }

  void deleteVariant(String type, String id) {
    store.variants[type] = [for (final v in variantsOf(type)) if (v.id != id) v];
    if (activeVariant(type) == id) store.activeTemplate[type] = 'default';
    store.save();
    notifyListeners();
  }

  String newVariantId() => 'v${now().microsecondsSinceEpoch}';

  String preview(String type, String text) {
    final k = MilanoCatalog.byType[type];
    final days = switch (type) {
      'expiry3d' => 3,
      'expiry1d' => 1,
      'afterExpiry' => -1,
      _ => 0,
    };
    final amount = k?.group == 'الديون' || type == 'renewal' ? 10000.0 : 0.0;
    return MilanoCatalog.render(text, MilanoCatalog.sample(now()),
        days: days, amount: amount, remainingDebt: 5000, office: office());
  }

  // ───────── الربط ─────────
  /// فحص اتصال بقيم مؤقتة (ما تنحفظ). يرجع (نجاح، رسالة).
  Future<({bool ok, String text})> testConnection(String url, String token) async {
    final u = Uri.tryParse(url.trim());
    if (u == null || !GatewayClient.isAllowedUrl(u)) {
      return (ok: false, text: 'العنوان لازم يكون https، أو http لعنوان شبكة محلية فقط');
    }
    final t = token.trim().isEmpty ? await vault.read() : token.trim();
    if (t == null || t.isEmpty) return (ok: false, text: 'اكتب مفتاح الربط');
    final c = GatewayClient(MemoryCredentials(u, t), client: _http, now: now);
    try {
      final s = await c.status();
      final wa = switch (s.whatsapp) {
        WaSessionState.connected => 'واتساب متصل',
        WaSessionState.qrRequired => 'واتساب يحتاج مسح QR',
        WaSessionState.disconnected => 'واتساب مفصول',
        WaSessionState.restricted => 'واتساب مقيّد',
        WaSessionState.unknown => 'حالة واتساب غير معروفة',
      };
      return (ok: true, text: 'الاتصال ناجح: ${s.serverName} ${s.serverVersion} — $wa');
    } on GatewayAuthFailed {
      return (ok: false, text: 'المفتاح مرفوض');
    } on GatewayError catch (e) {
      return (ok: false, text: 'فشل الاتصال: ${e.message}');
    }
  }

  Future<void> saveConnection(String url, String token) async {
    store.serverUrl = url.trim();
    if (token.trim().isNotEmpty) await vault.write(token.trim());
    hasToken = ((await vault.read()) ?? '').isNotEmpty;
    store.save();
    notifyListeners();
  }

  Future<void> forgetToken() async {
    await vault.delete();
    hasToken = false;
    status = null;
    notifyListeners();
  }

  // ───────── المشترك: الموافقة والإيقاف والسجل ─────────
  Consent consentOf(String id) => store.consentOf(id);
  bool isStopped(String id) => store.stopped.contains(id);
  List<CommEntry> commOf(String id) => store.commOf(id);
  List<Map<String, dynamic>> consentHistoryOf(String id) => store.consentHistory[id] ?? const [];

  /// تسجيل الموافقة بتاريخها ومصدرها. الرفض/الإلغاء يرسل إلغاء فوري للرسائل المعلّقة.
  Future<void> setConsent(String id, String status, Set<String> types, String source) async {
    final c = Consent(
        status: status,
        types: status == 'granted' ? types : const {},
        at: now(),
        source: source.trim());
    store.setConsent(id, c);
    if (status != 'granted') {
      _queueCancel(CancelRequest('consent:$id:${now().millisecondsSinceEpoch}', id,
          consentableEventTypes.toList(), 'consent_$status', ''));
    }
    await refresh(fetch: false);
  }

  Future<void> setStopped(String id, bool stop) async {
    if (stop) {
      store.stopped.add(id);
      _queueCancel(CancelRequest('stop:$id:${now().millisecondsSinceEpoch}', id,
          consentableEventTypes.toList(), 'messaging_stopped', ''));
    } else {
      store.stopped.remove(id);
    }
    store.log(id, CommEntry(now(), '', 'local', stop ? 'stopped' : 'resumed'));
    await refresh(fetch: false);
  }

  Future<List<GatewayMessage>> serverHistory(String id) async {
    if (!configured) return const [];
    try {
      return (await client.messages(subscriberId: id, limit: 50)).items;
    } on GatewayError {
      return const [];
    }
  }

  /// هل نفس الحدث راح يتولاه MILANO تلقائياً (حتى ما تنفتح نافذة واتساب يدوية مكررة)؟
  bool handlesAutomatically(String subscriberId, String eventType) {
    final r = store.rules[eventType];
    return configured &&
        store.sendMode == SendMode.auto &&
        !store.emergencyStop &&
        r != null &&
        r.enabled &&
        r.mode == RuleMode.auto &&
        !store.stopped.contains(subscriberId) &&
        store.consentOf(subscriberId).allowsAuto(eventType);
  }

  // ───────── الطابور الموحّد للعرض ─────────
  List<QueueItem> get queue {
    final out = <QueueItem>[
      for (final c in review)
        QueueItem(
          subscriberId: c.message.subscriberId,
          name: nameOf(c.message.subscriberId),
          eventType: c.message.eventType,
          at: c.message.scheduledAt,
          status: MessageStatus.scheduled,
          holdReason: c.manualOnly ? 'consent_required' : null,
          local: c,
        ),
      for (final m in serverMessages)
        QueueItem(
          subscriberId: m.subscriberId,
          name: nameOf(m.subscriberId),
          eventType: m.eventType,
          at: m.scheduledAt ?? m.createdAt,
          status: m.status,
          holdReason: m.holdReason,
          error: m.errorMessage,
          server: m,
        ),
    ];
    out.sort((a, b) => (a.at ?? DateTime(2000)).compareTo(b.at ?? DateTime(2000)));
    return out;
  }
}

/// بيانات المشتركين من التطبيق كما يقرأها المحرك (قراءة فقط — ما تعدّل أي شي).
List<SubscriberFacts> appFacts() {
  final a = AppState.i;
  if (a.subs.isEmpty) return const [];
  final m = MilanoConnect._i;
  final promises = a.debtPromises;
  final asOf = a.lastRefreshAt?.toUtc();
  final t = DateTime.now().toUtc();
  final out = <SubscriberFacts>[];
  for (final row in a.subs) {
    final s = Subscriber.fromPortal(row);
    if (s.id.isEmpty) continue;
    final p = AppState.promiseIn(promises, s.id);
    out.add(SubscriberFacts(
      id: s.id,
      revision: 1,
      sourceUpdatedAt: asOf ?? t,
      name: s.name,
      phone: ReminderFlow.normalizePhone(s.phone) ?? '',
      portalDataAsOf: asOf,
      expiresAt: s.end.toUtc(),
      startAt: s.start.toUtc(),
      price: s.price,
      promiseAt: p == null
          ? null
          : DateTime.utc(p.year, p.month, p.day, 12).subtract(Baghdad.offset),
      currentDebt: a.debtFor(s.id, username: s.username),
      identityConfirmed: a.identityConfirmedFor(row),
      consent: m?.store.consentOf(s.id) ?? Consent.unknown,
      messagingStopped: m?.store.stopped.contains(s.id) ?? false,
    ));
  }
  return out;
}
