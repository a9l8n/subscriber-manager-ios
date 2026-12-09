import 'operation_delivery.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../../models/subscriber.dart';
import '../app_state.dart';
import '../finance/finance_time.dart';
import '../ftth_api.dart';
import '../message_templates.dart';
import '../reminder_flow.dart';
import '../reminder_log.dart';
import 'gateway_client.dart';
import 'gateway_models.dart';
import 'milano_catalog.dart';
import 'milano_store.dart';
import 'outbox.dart';
import 'rules_engine.dart';

/// مخزن مفاتيح الربط (مفتاح لكل سيرفر). التطبيق: Keychain. الاختبارات: بالذاكرة.
abstract class TokenVault {
  Future<String?> read(String serverId);
  Future<void> write(String serverId, String token);
  Future<void> delete(String serverId);

  /// نسخة غير سرية من قائمة السيرفرات (بلا مفاتيح) لاستعادتها بعد إعادة التثبيت.
  Future<String?> readProfile();
  Future<void> writeProfile(String json);
}

class SecureTokenVault implements TokenVault {
  static const _s = FlutterSecureStorage();
  // السيرفر الأول يحتفظ بنفس اسم المفتاح القديم
  static String _key(String id) =>
      id == 'main' ? 'milano_connect_token' : 'milano_connect_token_$id';
  @override
  Future<String?> read(String id) => _s.read(key: _key(id));
  @override
  Future<void> write(String id, String token) => _s.write(key: _key(id), value: token);
  @override
  Future<void> delete(String id) => _s.delete(key: _key(id));
  @override
  Future<String?> readProfile() => _s.read(key: 'milano_connect_profile');
  @override
  Future<void> writeProfile(String json) => _s.write(key: 'milano_connect_profile', value: json);
}

class MemoryTokenVault implements TokenVault {
  final Map<String, String> tokens = {};
  MemoryTokenVault([String? mainToken]) {
    if (mainToken != null) tokens['main'] = mainToken;
  }
  String? get token => tokens['main'];
  set token(String? v) => v == null ? tokens.remove('main') : tokens['main'] = v;
  @override
  Future<String?> read(String id) async => tokens[id];
  @override
  Future<void> write(String id, String t) async => tokens[id] = t;
  @override
  Future<void> delete(String id) async => tokens.remove(id);
  String? profile;
  @override
  Future<String?> readProfile() async => profile;
  @override
  Future<void> writeProfile(String json) async => profile = json;
}

/// بيانات الاعتماد لسيرفر معيّن، وتبقى هوية السيرفر ثابتة خلال الطلب.
class _StoreCredentials implements GatewayCredentials {
  final MilanoStore store;
  final TokenVault vault;
  final String serverId;
  _StoreCredentials(this.store, this.vault, this.serverId);

  GatewayServer? get _server {
    for (final s in store.servers) {
      if (s.id == serverId) return s;
    }
    return null;
  }

  @override
  Future<Uri?> baseUrl() async {
    final u = GatewayInput.url(_server?.url ?? '');
    return u.isEmpty ? null : Uri.tryParse(u);
  }

  @override
  Future<String?> token() async {
    final s = _server;
    return s == null ? null : vault.read(s.id);
  }

  /// آخر مسار ناجح أولاً؛ وإلا المحلي (http خاص) قبل البعيد.
  @override
  Future<List<Uri>> candidates() async {
    final s = _server;
    if (s == null) return const [];
    final main = Uri.tryParse(GatewayInput.url(s.url));
    final alt = s.altUrl.isEmpty ? null : Uri.tryParse(GatewayInput.url(s.altUrl));
    final all = [
      if (main != null && s.url.trim().isNotEmpty) main,
      if (alt != null && alt != main) alt,
    ];
    if (all.length < 2) return all;
    bool local(Uri u) => u.scheme == 'http';
    final last = s.lastGood == 'alt' ? alt : main;
    all.sort((a, b) {
      if (local(a) != local(b)) return local(a) ? -1 : 1; // تفضيل المحلي عند توفره
      return 0;
    });
    // إن لم يكن أحدهما محلياً، نبدأ بآخر ناجح.
    if (local(all.first) == local(all.last) && last != null) {
      all.remove(last);
      all.insert(0, last);
    }
    return all;
  }

  @override
  void markGood(Uri base) {
    final s = _server;
    if (s == null || s.altUrl.isEmpty) return;
    final alt = Uri.tryParse(GatewayInput.url(s.altUrl));
    final which = base == alt ? 'alt' : 'url';
    if (which == s.lastGood) return;
    store.servers = [for (final x in store.servers) x.id == s.id ? s.copyWith(lastGood: which) : x];
    store.save();
  }
}

/// عنصر بطابور العرض (رسالة بالسيرفر أو رسالة محلية تنتظر المراجعة).
class QueueItem {
  final String subscriberId, name, eventType;
  final DateTime? at;
  final MessageStatus status;
  final String? holdReason, error;
  final GatewayMessage? server;
  final Candidate? local;
  final bool preview;
  const QueueItem({
    this.preview = false,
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

/// حالة سيرفر واحد بلوحة السيرفرات.
class ServerState {
  final GatewayStatus? status;
  final GatewayError? error;
  final DateTime? checkedAt;
  const ServerState({this.status, this.error, this.checkedAt});
}

/// القدرات الإلزامية حتى يرسل السيرفر الرئيسي (بدونها لا إرسال عبره).
const requiredCapabilities = ['messages', 'cancel_by', 'sync_subscribers'];

/// أنواع التذكير اللي تحدّث «آخر تذكير» بعد التأكيد الفعلي.
const reminderEventTypes = {'debtReminder', 'expiry3d', 'expiry1d', 'expiryDay', 'afterExpiry', 'promiseDue'};

/// مركز الواتساب الذكي: يربط محرك القواعد والـ Outbox والعميل ببيانات التطبيق.
///
/// ضمانات:
/// - الإرسال التلقائي متوقف افتراضياً (وضع يدوي) ويُفعَّل يدوياً فقط.
/// - سيرفر رئيسي واحد فقط يرسل؛ الاحتياطي للمراقبة. التبديل يدوي ويوقف القديم أولاً.
/// - الإيقاف الطارئ يمنع أي إرسال جديد فوراً؛ الإلغاء والمزامنة يستمرون.
/// - موافقة غير محددة أو نوع غير موافق عليه = مراجعة وإرسال يدوي فقط (لا يمر بالسيرفر).
/// - التسديد أو التجديد يرسل طلب إلغاء للتذكيرات المعلّقة دائماً (حتى لو القاعدة متوقفة).
/// - وضع التجربة لا يرسل شيئاً، والحدث المُحاكى ما يرجع رسالة حقيقية.
/// - ما تُستدعى وظيفة ما يعلنها السيرفر بـ capabilities.
/// - ما يُسجَّل المفتاح أو نص الرسالة بأي سجل.
class MilanoConnect extends ChangeNotifier {
  final MilanoStore store;
  final TokenVault vault;
  final List<SubscriberFacts> Function() facts;
  final Map<String, String> Function() office;
  final Map<String, dynamic>? Function() legacyTemplates;
  final DateTime Function() now;
  final Future<bool> Function(Uri) launch;

  /// يُستدعى بعد التأكيد الفعلي لتذكير (إرسال مؤكد من السيرفر أو تأكيد المستخدم بعد الإرسال اليدوي).
  final Future<void> Function(String subscriberId) onReminderConfirmed;
  final http.Client? _http;
  final OperationDelivery Function() _operationDelivery;
  bool _disposed = false;

  late final GatewayClient _unconfiguredClient =
      GatewayClient(MemoryCredentials(), client: _http, now: now);
  late final Outbox outbox;
  final Map<String, GatewayClient> _clients = {};

  MilanoConnect({
    required this.store,
    required this.vault,
    required this.facts,
    Map<String, String> Function()? office,
    Map<String, dynamic>? Function()? legacyTemplates,
    DateTime Function()? now,
    Future<bool> Function(Uri)? launch,
    Future<void> Function(String)? onReminderConfirmed,
    http.Client? httpClient,
    OperationDelivery Function()? delivery,
  })  : office = office ?? (() => const {}),
        legacyTemplates = legacyTemplates ?? (() => null),
        now = now ?? (() => DateTime.now().toUtc()),
        launch = launch ?? _launchExternal,
        onReminderConfirmed = onReminderConfirmed ?? ((_) async {}),
        _http = httpClient,
        _operationDelivery = delivery ?? (() => OperationDelivery.legacy) {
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
        delivery: () => operationDelivery(AppState.i.settings),
        office: MessageTemplates.officeValues,
        legacyTemplates: () {
          final v = AppState.i.settings['messageTemplates'];
          return v is Map ? Map<String, dynamic>.from(v) : null;
        },
        onReminderConfirmed: ReminderLog.record,
      );

  GatewayClient clientFor(String serverId) => _clients.putIfAbsent(serverId,
      () => GatewayClient(_StoreCredentials(store, vault, serverId), client: _http, now: now));

  GatewayClient get client {
    final primary = store.primary;
    return primary == null ? _unconfiguredClient : clientFor(primary.id);
  }

  // ───────── الحالة ─────────
  bool ready = false;
  bool busy = false;
  final Map<String, bool> _tokenSet = {};
  final Map<String, ServerState> serverStates = {};
  GatewayStatus? status;
  DateTime? statusAt;
  GatewayError? lastError;

  /// سبب عدم صلاحية السيرفر الرئيسي للإرسال (قدرات ناقصة)، أو null.
  String? unsupported;
  List<GatewayMessage> serverMessages = const [];
  List<Candidate> review = const [];
  List<QueueItem> _forecast = const [];
  int evaluatedSubscribers = 0;
  int eligibleSubscribers = 0;
  int excludedSubscribers = 0;
  List<Skip> skipped = const [];
  int pendingOps = 0;
  List<Map<String, dynamic>> rejectedOps = const [];
  bool needsSourceRefresh = false;
  DateTime? lastEvaluationAt;
  final Map<String, String> _names = {};
  Map<String, SubscriberFacts> _facts = const {};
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

  bool hasTokenFor(String id) => _tokenSet[id] == true;
  bool get hasToken {
    final primary = store.primary;
    return primary != null && hasTokenFor(primary.id);
  }
  bool get configured => store.serverUrl.trim().isNotEmpty && hasToken;
  bool get emergency => store.emergencyStop;
  SendMode get mode => store.sendMode;

  /// السيرفر الرئيسي يعلن القدرة؟ (قبل أول فحص نعتبرها غير معروفة = لا).
  bool supports(String capability) => status?.supports(capability) == true;

  /// جاهز للاتصال بالسيرفر: مربوط + الحالة معروفة + القدرات الإلزامية موجودة.
  bool get canUseServer => configured && status != null && unsupported == null;

  /// نكدر نحط رسائل بالصندوق للسيرفر (حتى لو منقطع هسه — تنرسل لمن يرجع ويثبت دعمه).
  bool get _canQueue => configured && unsupported == null;

  Future<void> init() => _initFuture ??= _init();

  Future<void> _init() async {
    await store.load();
    if (_disposed) return;
    await _restoreProfile();
    if (_disposed) return;
    for (final s in store.servers) {
      final token = await vault.read(s.id);
      if (_disposed) return;
      _tokenSet[s.id] = (token ?? '').isNotEmpty;
    }
    await _countOutbox();
    if (_disposed) return;
    ready = true;
    notifyListeners();
  }

  /// بعد حذف التطبيق يبقى Keychain: نستعيد عناوين السيرفرات (بلا أسرار) إن فُقد الملف المحلي.
  Future<void> _restoreProfile() async {
    if (store.servers.isNotEmpty) return;
    try {
      final raw = await vault.readProfile();
      if (raw == null || raw.isEmpty) return;
      final d = jsonDecode(raw);
      if (d is! List) return;
      final list = d.map(GatewayServer.fromJson).whereType<GatewayServer>().toList();
      if (list.isEmpty) return;
      store.servers = list;
      store.save();
    } catch (_) {}
  }

  Future<void> _saveProfile() async {
    try {
      await vault.writeProfile(jsonEncode([for (final s in store.servers) s.toJson()]));
    } catch (_) {}
  }

  /// يتابع تغيّرات بيانات التطبيق (تسديد، تجديد، تعديل رقم…) ويرسل الإلغاء/المزامنة بسرعة.
  void attachToApp() {
    if (_disposed || _listening) return;
    _listening = true;
    AppState.i.addListener(_onAppChanged);
    AppState.i.onCashReceipt = notePayment;
    AppState.i.onDebtCharge = noteDebtCharge;
    AppState.i.onConfirmedServiceChange = noteServiceChange;
    // تقييم دوري خفيف حتى لا تتأخر التذكيرات المجدولة إن لم يتغير شيء بالتطبيق.
    if (_poll == null) startPolling(const Duration(seconds: 60));
    _onAppChanged();
  }

  void _onAppChanged() {
    _appDebounce?.cancel();
    _appDebounce = Timer(const Duration(seconds: 3), () => unawaited(refresh(fetch: false, auto: true)));
  }

  void startPolling([Duration every = const Duration(seconds: 30)]) {
    _poll?.cancel();
    _poll = Timer.periodic(every, (_) => unawaited(refresh(auto: true)));
  }

  void stopPolling() {
    _poll?.cancel();
    _poll = null;
  }

  @override
  void dispose() {
    _disposed = true;
    stopPolling();
    _appDebounce?.cancel();
    if (_listening) {
      AppState.i.removeListener(_onAppChanged);
      if (AppState.i.onCashReceipt == notePayment) {
        AppState.i.onCashReceipt = null;
      }
      if (AppState.i.onDebtCharge == noteDebtCharge) {
        AppState.i.onDebtCharge = null;
      }
      if (AppState.i.onConfirmedServiceChange == noteServiceChange) {
        AppState.i.onConfirmedServiceChange = null;
      }
    }
    store.dispose();
    super.dispose();
  }

  Future<void> _countOutbox() async {
    pendingOps = (await outbox.pending()).length;
    rejectedOps = await outbox.rejected();
  }

  String nameOf(String id) => _names[id] ?? id;
  SubscriberFacts? factsOf(String id) => _facts[id];

  /// كل المشتركين المعروفين بآخر تحديث (الحاليين والجدد تلقائياً).
  List<SubscriberFacts> get knownSubscribers => _facts.values.toList();

  // ───────── الدورة الكاملة ─────────
  Future<void>? _inflight;
  Future<void>? _syncNowFlight;
  bool get synchronizing => _syncNowFlight != null;
  int syncedSubscribers = 0;
  int syncConflicts = 0;
  int _syncBatchSequence = 0;
  String? sourceSyncError;

  Future<void> syncNow({Future<void> Function()? refreshSource, bool full = false}) {
    if (_disposed) return Future<void>.value();
    final active = _syncNowFlight;
    if (active != null) return active;
    final operation = Future<void>.microtask(() async {
      if (_disposed) return;
      sourceSyncError = null;
      notifyListeners();
      try {
        if (refreshSource != null) {
          await refreshSource();
          if (_disposed) return;
          needsSourceRefresh = false;
        }
        await refresh(full: full);
      } catch (e) {
        sourceSyncError = e.toString();
      }
    });
    _syncNowFlight = operation.whenComplete(() {
      _syncNowFlight = null;
      if (!_disposed) notifyListeners();
    });
    return _syncNowFlight!;
  }


  /// [fetch]: جلب الحالة والرسائل من السيرفر. [evaluate]: تقييم القواعد.
  /// [auto]: تحديث تلقائي (مؤقت/تغيّر بيانات) — يتأجل أثناء عملية مالية بالبوابة حتى ما يتزاحمون،
  /// ويُتخطّى إذا أكو تحديث شغّال. الطلب اليدوي ينتظر الجاري ثم يشتغل (ما يضيع).
  Future<void> refresh({bool fetch = true, bool evaluate = true, bool auto = false, bool full = false}) async {
    await init();
    if (_disposed) return;
    // الوضع المركزي: الإرسال التلقائي من السيرفر وحده؛ لا طابور مرسِل على الجهاز.
    if (auto && AppState.i.centralMode) return;
    if (auto && (FtthApi.changesActive > 0 || synchronizing)) return;
    while (_inflight != null) {
      if (auto) return;
      await _inflight;
      if (_disposed) return;
    }
    final done = Completer<void>();
    _inflight = done.future;
    try {
      await _refreshNow(fetch: fetch, evaluate: evaluate, full: full);
    } finally {
      _inflight = null;
      done.complete();
    }
  }

  Future<void> _refreshNow({required bool fetch, required bool evaluate, required bool full}) async {
    busy = true;
    notifyListeners();
    try {
      final primary = store.primary;
      final primaryClient = primary == null ? null : clientFor(primary.id);
      // تغيير الربط أثناء انتظار الاستجابة يبطل نتائج هذه الدورة.
      bool primaryIsCurrent() => !_disposed && identical(store.primary, primary) && configured;
      if (primary != null && primaryClient != null &&
          primaryIsCurrent() && (fetch || status == null)) {
        try {
          var currentStatus = await primaryClient.status();
          if (!primaryIsCurrent()) return;
          // الإيقاف الطارئ محلي مفعّل والسيرفر ما زال شغّال: نعيد طلب الإيقاف.
          if (store.emergencyStop && !currentStatus.paused && currentStatus.supports('pause')) {
            await primaryClient.pause('emergency_stop');
            if (!primaryIsCurrent()) return;
            currentStatus = await primaryClient.status();
            if (!primaryIsCurrent()) return;
          }
          status = currentStatus;
          statusAt = now();
          lastError = null;
          final miss = [for (final c in requiredCapabilities) if (!currentStatus.supports(c)) c];
          unsupported = miss.isEmpty ? null : 'السيرفر ما يدعم: ${miss.join('، ')}';
          serverStates[primary.id] = ServerState(status: currentStatus, checkedAt: statusAt);
        } on GatewayError catch (e) {
          if (!primaryIsCurrent()) return;
          lastError = e;
          serverStates[primary.id] = ServerState(error: e, checkedAt: now(), status: status);
        }
      }
      final list = facts();
      for (final f in list) {
        _names[f.id] = f.name;
      }
      final wantsFull = configured && (full || store.lastFullSyncAt == null);
      final queueHasSync = store.outboxOps.any((op) =>
          op['kind'] == 'sync' && op['rejected'] != true);
      final fullBatch = wantsFull && !queueHasSync;
      final tracked = _track(list, full: fullBatch);
      syncedSubscribers = 0;
      syncConflicts = 0;
      final accepted = <String>{};
      if (evaluate) {
        _evaluate(tracked);
      } else {
        _routeOps();
      }
      if (primaryClient != null && primaryIsCurrent() && canUseServer) {
        try {
          final rep = await _serial(() => outbox.flush(primaryClient,
              onSync: (result) {
                if (!primaryIsCurrent()) return;
                accepted.addAll(result.accepted);
                syncedSubscribers = accepted.length;
                syncConflicts += result.conflicts.length;
                notifyListeners();
              },
              onConflicts: (c) {
                if (primaryIsCurrent()) _onConflicts(c, tracked);
              },
              canSend: (message) => primaryIsCurrent() && !store.emergencyStop &&
                  store.sendMode != SendMode.off &&
                  message.dryRun == (store.sendMode == SendMode.dryRun) &&
                  (message.ruleId == 'manual' ||
                      _ruleEnabled(message.eventType)) &&
                  _reminderStillEligible(message.subscriberId, message.eventType) &&
                  !store.stopped.contains(message.subscriberId) &&
                  store.consentOf(message.subscriberId).allowsAuto(message.eventType),
              now: now()));
          if (!primaryIsCurrent()) return;
          if (accepted.isNotEmpty) {
            store.lastConfirmedSyncAt = now();
            if (wantsFull && tracked.isNotEmpty &&
                tracked.every((f) => accepted.contains(f.id))) {
              store.lastFullSyncAt = store.lastConfirmedSyncAt;
            }
            store.save();
          }
          for (final e in rep.expired) {
            store.log('${e['subscriberId']}', CommEntry(now(), '${e['eventType']}', 'local', 'expired'));
          }
          if (rep.done > 0) {
            store.lastFlushAt = now();
            store.save();
          }
          if (rep.stoppedBy != null) lastError = rep.stoppedBy;
          if (fetch) {
            final messages = await primaryClient.messages(limit: 200);
            if (!primaryIsCurrent()) return;
            serverMessages = messages.items;
            _checkReminderWatch();
          }
        } on GatewayError catch (e) {
          if (!primaryIsCurrent()) return;
          lastError = e;
        }
      } else if (!configured) {
        lastError = null;
      }
      if (_disposed) return;
      if (fetch) await _checkBackups();
      await _chain;
      await _countOutbox();
    } finally {
      busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// حالة السيرفرات غير الرئيسية (فحص الحالة فقط — ما يرسل لها أي شي).
  Future<void> _checkBackups() async {
    for (final s in store.servers) {
      if (s.id == store.primary?.id || s.url.trim().isEmpty || !hasTokenFor(s.id)) continue;
      try {
        final st = await clientFor(s.id).status();
        serverStates[s.id] = ServerState(status: st, checkedAt: now());
      } on GatewayError catch (e) {
        serverStates[s.id] = ServerState(error: e, checkedAt: now(), status: serverStates[s.id]?.status);
      }
    }
  }

  // ───────── تتبّع المراجعات والأحداث المالية ─────────
  String _fp(SubscriberFacts f) => [
        f.name,
        f.phone,
        f.expiresAt?.toUtc().toIso8601String() ?? '',
        f.portalDataAsOf?.toUtc().toIso8601String() ?? '',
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
  List<SubscriberFacts> _track(List<SubscriberFacts> raw, {required bool full}) {
    final t = now();
    final out = <SubscriberFacts>[];
    final changes = <SubscriberSnapshot>[];
    final eng = _engine();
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
      if (rec['fp'] != fp || full) {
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
        final exp = r.expiresAt;
        final renewed =
            oldExp != null && exp != null && exp.isAfter(oldExp.add(const Duration(hours: 1)));
        // تسديد: الدين نزل → إلغاء تذكيرات الدين المعلّقة (+ تأكيد إن كانت قاعدته مفعّلة)
        if (r.currentDebt < oldDebt - 0.5) {
          final x = eng.onPayment(f,
              opId: 'pay-${r.id}-r$rev', amount: oldDebt - r.currentDebt, now: t);
          _queueCancel(x.cancel);
        }
        // تجديد: تاريخ الانتهاء تقدّم فعلاً → إلغاء تذكيرات الانتهاء (+ تأكيد التجديد)
        if (renewed) {
          final op = _ops.remove(r.id);
          final known = op != null && t.difference(op.at).inHours < 6 ? op : null;
          final x = eng.onRenewal(f,
              opId: 'renew-${r.id}-${Baghdad.dayKey(exp)}',
              now: t,
              type: known?.type ?? 'renewal',
              figures: known?.figures);
          _queueCancel(x.cancel);
          if (x.confirm != null && !_phoneOperations) _immediate.add(x.confirm!);
        }
        out.add(f);
      } else {
        final f = _withRev(r, rev, at);
        out.add(f);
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
        _serial(() => outbox.addSync('b${t.microsecondsSinceEpoch}-${_syncBatchSequence++}-$i', part));
      }
      changed = true;
    }
    if (changed) store.save();
    _facts = {for (final f in out) f.id: f};
    _receipts.removeWhere((_, receipt) {
      if (t.difference(receipt.at) >= const Duration(hours: 24)) return true;
      final f = _facts[receipt.subscriberId];
      if (f == null) return false;
      final result = eng.onPayment(f,
          opId: receipt.opId, amount: receipt.amount, now: receipt.at,
          archived: receipt.archived);
      _queueCancel(result.cancel);
      if (result.confirm != null && !_phoneOperations) _immediate.add(result.confirm!);
      return true;
    });
    _recordedOperations.removeWhere((opId, charge) {
      if (t.difference(charge.at) >= const Duration(hours: 24)) return true;
      final f = _facts[charge.subscriberId];
      if (f == null) return false;
      final result = eng.onOperation(f, type: charge.type, opId: opId,
          amount: charge.amount, now: charge.at,
          figures: charge.type == 'debtAdded'
              ? OpFigures(charge.type, amount: charge.amount,
                  previousDebt: f.currentDebt - charge.amount, addedDebt: charge.amount)
              : null);
      if (result.c != null && !_phoneOperations) _immediate.add(result.c!);
      return true;
    });
    return out;
  }

  /// رسائل التأكيد الناتجة عن آخر تتبّع (تُوجَّه بعد التقييم).
  final List<Candidate> _immediate = [];
  final _receipts =
      <String, ({String subscriberId, String opId, double amount, DateTime at, bool archived})>{};
  final _recordedOperations =
      <String, ({String subscriberId, String type, double amount, DateTime at})>{};

  void notePayment(String subscriberId, String opId, double amount, {bool archived = false}) {
    if (!amount.isFinite || amount <= 0 || subscriberId.isEmpty) return;
    _receipts[opId] =
        (subscriberId: subscriberId, opId: opId, amount: amount, at: now(), archived: archived);
  }

  void noteDebtCharge(String subscriberId, String opId, double amount) {
    if (!amount.isFinite || amount <= 0 || subscriberId.isEmpty) return;
    _recordedOperations[opId] = (
      subscriberId: subscriberId, type: 'debtAdded', amount: amount, at: now()
    );
  }

  void noteServiceChange(String subscriberId, String opId, bool suspended) {
    if (subscriberId.isEmpty || opId.isEmpty) return;
    _recordedOperations[opId] = (
      subscriberId: subscriberId,
      type: suspended ? 'serviceSuspended' : 'serviceResumed',
      amount: 0,
      at: now(),
    );
  }

  bool get _phoneOperations => _operationDelivery() == OperationDelivery.phone;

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
        renderOp: _renderOp,
        autoSend: store.sendMode == SendMode.auto && !store.emergencyStop,
        dryRun: store.sendMode == SendMode.dryRun,
        handledEventIds: store.handled.keys.toSet(),
      );

  String _render(String key, SubscriberFacts f,
          {required int days, double amount = 0, double remainingDebt = 0}) =>
      MilanoCatalog.render(store.templateText(key, legacy: legacyTemplates()), f,
          days: days,
          amount: amount,
          remainingDebt: remainingDebt,
          office: office(),
          eventType: key);

  /// رسالة عملية بأرقامها المؤكدة. القالب اللي يحتاج المبلغ الواصل وهو غير معروف = بيانات ناقصة
  /// (تروح للمراجعة اليدوية، ما تنرسل تلقائياً).
  ({String text, bool missingData}) _renderOp(String key, SubscriberFacts f, OpFigures x) {
    final tpl = store.templateText(key, legacy: legacyTemplates());
    final missing = (tpl.contains('{paidAmount}') && x.paidAmount == null) ||
        (tpl.contains('{subscriptionAmount}') && (x.subscriptionAmount ?? f.price) <= 0);
    final text = MilanoCatalog.render(tpl, f,
        days: 0,
        amount: x.amount,
        remainingDebt: f.currentDebt,
        office: office(),
        eventType: x.eventType,
        paidAmount: x.paidAmount,
        subscriptionAmount: x.subscriptionAmount,
        previousDebt: x.previousDebt,
        addedDebt: x.addedDebt,
        unpaid: x.unpaid);
    return (text: text, missingData: missing);
  }

  /// أرقام آخر عملية مؤكدة نفّذها التطبيق لكل مشترك (تفعيل/تجديد/تمديد): تُستعمل لرسالة التأكيد
  /// التلقائية بدل تخمين المبلغ الواصل من تغيّر الدين. بالذاكرة فقط وتنتهي بعد 6 ساعات.
  final Map<String, ({String type, OpFigures figures, DateTime at})> _ops = {};

  void noteOperation(String subscriberId,
      {required String type,
      required double paidAmount,
      required double subscriptionAmount,
      double? previousDebt,
      double? addedDebt}) {
    if (subscriberId.isEmpty) return;
    _ops[subscriberId] = (
      type: type,
      figures: OpFigures(type,
          amount: subscriptionAmount,
          paidAmount: paidAmount,
          subscriptionAmount: subscriptionAmount,
          previousDebt: previousDebt,
          addedDebt: addedDebt,
          unpaid: paidAmount <= 0 && subscriptionAmount > 0),
      at: now(),
    );
  }

  void _evaluate(List<SubscriberFacts> list) {
    evaluatedSubscribers = list.map((f) => f.id).toSet().length;
    eligibleSubscribers = 0;
    excludedSubscribers = 0;
    _forecast = [];
    if (store.sendMode == SendMode.off) {
      // متوقف: ولا رسالة تنبني (الإلغاء والمزامنة تمشي بالـ _track)
      review = [];
      skipped = [];
      _immediate.clear();
      lastEvaluationAt = now();
      return;
    }
    final e = _engine().evaluate(now(), list, preview: true);
    skipped = e.skipped;
    // المراجعة تُبنى من جديد كل تقييم (ما معالَج يطلع، والمتغيّر يتحدث نصه)
    review = [];
    _route(e.candidates);
    _routeOps();
    final eligible = {
      for (final c in e.candidates)
        if (quietAdjust(c.message.scheduledAt).isBefore(c.message.expiresAt))
          c.message.subscriberId,
    };
    for (final c in e.forecast) {
      final message = c.message;
      final at = quietAdjust(message.scheduledAt);
      if (!at.isBefore(message.expiresAt)) {
        skipped = [...skipped, Skip(message.subscriberId, message.eventType, 'quiet_hours')];
        continue;
      }
      eligible.add(message.subscriberId);
      _forecast.add(QueueItem(subscriberId: message.subscriberId,
          name: nameOf(message.subscriberId), eventType: message.eventType,
          at: at, status: MessageStatus.scheduled, preview: true,
          holdReason: c.manualOnly ? 'consent_required' : null));
    }
    eligibleSubscribers = eligible.length;
    excludedSubscribers = skipped.map((s) => s.subscriberId).toSet()
        .difference(eligible).length;
    lastEvaluationAt = now();
  }

  /// ساعات الهدوء: وقت داخل الفترة يتأجل لنهايتها (بتوقيت بغداد).
  DateTime quietAdjust(DateTime at) {
    if (!store.quietEnabled || store.quietStart == store.quietEnd) return at;
    final l = Baghdad.local(at);
    final m = l.hour * 60 + l.minute;
    final s = store.quietStart, e = store.quietEnd;
    final inside = s < e ? (m >= s && m < e) : (m >= s || m < e);
    if (!inside) return at;
    final day = Baghdad.dayStartUtc(at);
    var end = day.add(Duration(minutes: e));
    if (!end.isAfter(at)) end = end.add(const Duration(days: 1));
    return end;
  }

  OutgoingMessage _reschedule(OutgoingMessage m, DateTime at) => OutgoingMessage(
        idempotencyKey: m.idempotencyKey,
        subscriberId: m.subscriberId,
        phone: m.phone,
        text: m.text,
        eventType: m.eventType,
        ruleId: m.ruleId,
        eventId: m.eventId,
        scheduledAt: at,
        expiresAt: m.expiresAt,
        sourceUpdatedAt: m.sourceUpdatedAt,
        subscriberRevision: m.subscriberRevision,
        validationRequired: m.validationRequired,
        dryRun: m.dryRun,
        maxDataAgeMinutes: m.maxDataAgeMinutes,
        requiresPortalData: m.requiresPortalData,
      );

  /// رسائل العمليات: الجديدة + المحفوظة للمراجعة (المنتهية صلاحيتها تنشال).
  void _routeOps() {
    final t = now();
    store.opReview.removeWhere((j) {
      final exp = DateTime.tryParse('${(j['m'] as Map?)?['expiresAt'] ?? ''}');
      return exp == null || exp.isBefore(t);
    });
    if (store.sendMode == SendMode.off) {
      _immediate.clear();
      return;
    }
    final saved = _opReview;
    final fresh = [..._immediate];
    _immediate.clear();
    review = [
      for (final c in review)
        if (!saved.any((x) => x.message.eventId == c.message.eventId)) c
    ];
    _route([...saved, ...fresh], immediate: true, ops: true);
  }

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

  void _watchReminder(OutgoingMessage m) {
    if (!reminderEventTypes.contains(m.eventType) || m.dryRun) return;
    store.reminderWatch[m.eventId] = '${m.subscriberId}|${now().toIso8601String()}';
  }

  /// التوجيه: تلقائي → Outbox، تجربة → محاكاة، غير ذلك → المراجعة. مع ساعات الهدوء.
  void _route(List<Candidate> cs, {bool immediate = false, bool ops = false}) {
    final t = now();
    final next = [...review];
    void keep(Candidate c) {
      next.add(c);
      if (ops) _keepOpReview(c);
    }

    for (final c0 in cs) {
      final m0 = c0.message;
      if (ops && _phoneOperations) {
        _dropOpReview(m0.eventId);
        continue;
      }
      if (store.handled.containsKey(m0.eventId)) {
        if (ops) _dropOpReview(m0.eventId);
        continue;
      }
      // تأكيد عملية نفّذها المستخدم للتو (تفعيل/تجديد/تسديد) لا يتأجل لنهاية ساعات الهدوء؛
      // التذكيرات المجدولة فقط تحترمها. هذا كان سبب تأخر رسائل العمليات لساعات.
      final base = immediate && m0.scheduledAt.isBefore(t) ? t : m0.scheduledAt;
      final at = ops ? base : quietAdjust(base);
      if (!at.isBefore(m0.expiresAt)) {
        // وقت القاعدة داخل ساعات الهدوء وما يلحق قبل انتهاء صلاحية الرسالة
        skipped = [...skipped, Skip(m0.subscriberId, m0.eventType, 'quiet_hours')];
        if (ops) _dropOpReview(m0.eventId);
        continue;
      }
      final m = at == m0.scheduledAt ? m0 : _reschedule(m0, at);
      final c = at == m0.scheduledAt ? c0 : Candidate(m, c0.needsReview, manualOnly: c0.manualOnly);
      // الإرسال الفعلي يبدأ بوقته فقط؛ المبكر يبقى بالمراجعة/الطابور القادم
      final due = !m.scheduledAt.isAfter(t);
      if (c.manualOnly) {
        keep(c);
        continue;
      }
      if (m.dryRun) {
        if (!due) {
          keep(c);
          continue;
        }
        // محاكاة عبر السيرفر فقط إذا يدعمها؛ وإلا محاكاة محلية (ما يوصل السيرفر شي)
        final viaServer = canUseServer && supports('dry_run');
        if (viaServer) _serial(() => outbox.addEnqueue(m));
        store.markHandled(m.eventId, t);
        if (ops) _dropOpReview(m.eventId);
        store.log(m.subscriberId,
            CommEntry(t, m.eventType, 'dry', viaServer ? 'simulated_sent' : 'simulated_local'));
        continue;
      }
      if (!c.needsReview && _canQueue && !store.emergencyStop && store.sendMode == SendMode.auto) {
        if (!due) {
          keep(c);
          continue;
        }
        _serial(() => outbox.addEnqueue(m));
        store.markHandled(m.eventId, t);
        _watchReminder(m);
        if (ops) _dropOpReview(m.eventId);
        store.log(m.subscriberId, CommEntry(t, m.eventType, 'gateway', 'queued'));
        continue;
      }
      keep(c);
    }
    next.sort((a, b) => a.message.scheduledAt.compareTo(b.message.scheduledAt));
    review = next;
  }

  /// تذكير أُرسل عبر السيرفر: «آخر تذكير» يتحدث فقط بعد ما يثبت الإرسال فعلاً (sent/delivered/read).
  void _checkReminderWatch() {
    if (store.reminderWatch.isEmpty) return;
    final byEvent = {for (final m in serverMessages) m.eventId: m};
    final t = now();
    final done = <String>[];
    store.reminderWatch.forEach((eventId, v) {
      final parts = v.split('|');
      final sub = parts.first;
      final since = DateTime.tryParse(parts.length > 1 ? parts[1] : '') ?? t;
      final m = byEvent[eventId];
      if (m != null && m.status.done) {
        done.add(eventId);
        unawaited(onReminderConfirmed(sub));
        store.log(sub, CommEntry(t, m.eventType, 'gateway', 'sent_confirmed'));
      } else if (m != null &&
          (m.status == MessageStatus.failed || m.status == MessageStatus.cancelled ||
              m.status == MessageStatus.simulated)) {
        done.add(eventId);
      } else if (t.difference(since).inDays > 3) {
        done.add(eventId); // ما ظهر تأكيد خلال 3 أيام: نتوقف عن الانتظار بدون تسجيل
      }
    });
    if (done.isNotEmpty) {
      for (final e in done) {
        store.reminderWatch.remove(e);
      }
      store.save();
    }
  }

  // ───────── إجراءات المراجعة ─────────
  /// إرسال يدوي: يفتح واتساب بالنص الجاهز. فتح واتساب ليس دليل إرسال — التأكيد بـ [confirmManualSent].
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

  /// المستخدم أكّد إن الرسالة اليدوية انرسلت فعلاً.
  Future<void> confirmManualSent(String subscriberId, String eventType) async {
    store.log(subscriberId, CommEntry(now(), eventType, 'manual', 'manual_sent'));
    if (reminderEventTypes.contains(eventType)) await onReminderConfirmed(subscriberId);
    notifyListeners();
  }

  /// موافقة على رسالة مراجعة لترسل عبر السيرفر (مسموح فقط بموافقة المشترك على النوع).
  Future<String?> approve(Candidate c) async {
    if (c.manualOnly) return 'هذي الرسالة يدوية فقط: موافقة المشترك ما تشمل هذا النوع';
    if (c.message.dryRun != (store.sendMode == SendMode.dryRun)) {
      return 'تغيّر وضع الإرسال — حدّث الطابور وراجع الرسالة من جديد';
    }
    final why = _serverBlock();
    if (why != null) return why;
    final m = c.message;
    final updated = facts().where((f) => f.id == m.subscriberId).toList();
    if (updated.length != 1 ||
        _fp(_withRev(updated.single, m.subscriberRevision, now())) !=
            store.revisions[m.subscriberId]?['fp'] ||
        !_ruleEnabled(m.eventType) ||
        !m.expiresAt.isAfter(now()) ||
        !store.consentOf(m.subscriberId).allowsAuto(m.eventType) ||
        store.stopped.contains(m.subscriberId)) {
      return 'تغيّرت أهلية الرسالة — حدّث الطابور وراجع الرسالة من جديد';
    }
    await _serial(() => outbox.addEnqueue(m));
    store.markHandled(m.eventId, now());
    _watchReminder(m);
    _dropOpReview(m.eventId);
    store.log(m.subscriberId, CommEntry(now(), m.eventType,
        m.dryRun ? 'dry' : 'gateway', m.dryRun ? 'simulated_sent' : 'queued'));
    review = [for (final x in review) if (x.message.eventId != m.eventId) x];
    notifyListeners();
    unawaited(refresh(evaluate: false));
    return null;
  }

  String? _serverBlock() {
    if (AppState.i.centralMode) return 'الإرسال يتم من السيرفر المركزي';
    if (store.emergencyStop) return 'الإيقاف الطارئ مفعّل';
    if (store.sendMode == SendMode.off) return 'الإرسال متوقف';
    if (!configured) return 'السيرفر غير مربوط';
    if (unsupported != null) return unsupported;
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
    if (!supports('cancel')) return 'السيرفر ما يدعم إلغاء رسالة مفردة';
    try {
      await client.cancel(m.id);
      store.log(m.subscriberId, CommEntry(now(), m.eventType, 'gateway', 'cancelled'));
      await refresh(evaluate: false);
      return null;
    } on GatewayError catch (e) {
      return e.message;
    }
  }

  /// إعادة محاولة يدوية لرسالة ثبت فشلها فقط (unknown ما يُعاد أبداً).
  Future<String?> retryServer(GatewayMessage m) async {
    if (!m.status.retryable) return 'تنعاد فقط الرسائل اللي ثبت فشلها';
    if (!supports('retry')) return 'السيرفر ما يدعم إعادة المحاولة';
    final why = _serverBlock();
    if (why != null) return why;
    try {
      await client.retry(m.id);
      store.log(m.subscriberId, CommEntry(now(), m.eventType, 'gateway', 'retried'));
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

  // ───────── رسالة جديدة / تذكير لمشترك ─────────
  OutgoingMessage? _oneOff(String subscriberId, String type, String text, String tag) {
    final f = _facts[subscriberId];
    if (f == null) return null;
    final t = now();
    final eventId = '$type:$subscriberId:$tag';
    final dryRun = store.sendMode == SendMode.dryRun;
    final schedule = quietAdjust(t);
    final usualExpiry = t.add(const Duration(hours: 24));
    final expiry = f.expiresAt;
    final deadline = const {'expiry3d','expiry1d','expiryDay'}.contains(type) &&
        expiry != null && expiry.isBefore(usualExpiry) ? expiry : usualExpiry;
    if (!schedule.isBefore(deadline)) return null;
    return OutgoingMessage(
      dryRun: dryRun,
      idempotencyKey: dryRun ? 'dry:$eventId' : eventId,
      subscriberId: subscriberId,
      phone: f.phone,
      text: text,
      eventType: type,
      ruleId: 'manual',
      eventId: eventId,
      scheduledAt: schedule,
      expiresAt: deadline,
      sourceUpdatedAt: f.sourceUpdatedAt,
      subscriberRevision: f.revision,
      maxDataAgeMinutes: store.rules[type]?.maxDataAgeMinutes ?? 720,
      requiresPortalData: portalDependentEventTypes.contains(type),
    );
  }

  /// يرسل رسالة لمشترك عبر السيرفر (تذكير أو رسالة حرة `notice`) بشرط موافقته على النوع.
  /// التذكير يُسجَّل «آخر تذكير» فقط بعد ثبوت الإرسال من السيرفر.
  Future<String?> sendViaServer(String subscriberId, String type, String text) async {
    final why = _serverBlock();
    if (why != null) return why;
    if (store.stopped.contains(subscriberId)) return 'المراسلات موقوفة لهذا المشترك';
    final c = store.consentOf(subscriberId);
    if (!c.allowsAuto(type)) return 'موافقة المشترك ما تشمل هذا النوع — أرسلها يدوياً';
    final f = _facts[subscriberId];
    if (f == null) return 'بيانات المشترك مو محمّلة بعد — حدّث أولاً';
    if (!_reminderStillEligible(subscriberId, type)) return 'التذكير لم يعد مؤهلاً';
    if (financialEventTypes.contains(type) && !f.identityConfirmed) {
      return 'هوية المشترك غير مؤكدة';
    }
    final tag = type == 'notice'
        ? 'n${now().millisecondsSinceEpoch}'
        : 'm${Baghdad.dayKey(now())}'; // تذكير يدوي واحد باليوم لكل نوع
    final m = _oneOff(subscriberId, type, text, tag);
    if (m == null) return 'بيانات المشترك ناقصة';
    if (store.handled.containsKey(m.eventId)) return 'انرسل نفس التذكير اليوم';
    await _serial(() => outbox.addEnqueue(m));
    store.markHandled(m.eventId, now());
    _watchReminder(m);
    store.log(subscriberId, CommEntry(now(), type, 'gateway', 'queued'));
    notifyListeners();
    unawaited(refresh(evaluate: false));
    return null;
  }

  /// هل نكدر نرسل هذا النوع لهذا المشترك عبر السيرفر الآن؟ (للأزرار)
  bool canSendViaServer(String subscriberId, String type) =>
      _serverBlock() == null &&
      _reminderStillEligible(subscriberId, type) &&
      !store.stopped.contains(subscriberId) &&
      store.consentOf(subscriberId).allowsAuto(type);

  /// فتح واتساب برسالة حرة لمشترك (يدوي — التأكيد بعدين).
  Future<bool> openManual(String phone, String text) async {
    final p = ReminderFlow.normalizePhone(phone);
    if (p == null) return false;
    return launch(Uri.https('wa.me', '/$p', {'text': text}));
  }

  // ───────── التحكم ─────────
  Future<void> setSendMode(SendMode m) async {
    store.sendMode = m;
    store.save();
    notifyListeners();
    await refresh(fetch: false);
  }

  /// الإيقاف الطارئ: محلياً فوراً (يمنع أي إرسال جديد) + طلب إيقاف السيرفر إن كان يدعمه.
  /// يرجع رسالة إن ما نجح طلب السيرفر (الإيقاف المحلي يبقى فعال).
  Future<String?> setEmergency(bool on) async {
    store.emergencyStop = on;
    store.emergencyAt = on ? now() : null;
    // يُكتب فوراً (بلا انتظار الـ debounce): إغلاق التطبيق مباشرة بعد الضغط لا يُفقد الإيقاف.
    store.save();
    await store.flushNow();
    notifyListeners();
    if (!configured) return null;
    if (status != null && !supports('pause')) {
      return 'السيرفر ما يدعم الإيقاف من التطبيق — أوقفه من برنامج الويندوز. الإيقاف المحلي فعّال.';
    }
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

  /// إعادة الربط: يلغي مهلة الانتظار بعد الانقطاع ويحدّث فوراً.
  Future<void> reconnect() async {
    client.resetBackoff();
    for (final c in _clients.values) {
      c.resetBackoff();
    }
    await refresh();
  }

  bool _reminderStillEligible(String id, String type) {
    final facts = _facts[id];
    return switch (type) {
      'afterExpiry' => _ruleEnabled(type) &&
        (store.rules[type]?.afterDays ?? 0) > 0 &&
        facts?.expiresAt?.isAfter(now()) == false,
      'expiry3d' || 'expiry1d' || 'expiryDay' =>
        facts?.expiresAt?.isAfter(now()) == true,
      'debtReminder' || 'promiseDue' => (facts?.currentDebt ?? 0) > 0,
      _ => true,
    };
  }

  bool _ruleEnabled(String type) {
    final rule = store.rules[type];
    return rule != null && rule.enabled && rule.mode != RuleMode.off;
  }

  void setRule(RuleConfig rule) {
    // تفعيل تذكير ما بعد الانتهاء بلا عدد أيام يعني اليوم التالي.
    final r = rule.eventType == 'afterExpiry' &&
            rule.enabled &&
            rule.afterDays == 0
        ? rule.copyWith(afterDays: 1)
        : rule;
    store.rules = {...store.rules, r.eventType: r};
    store.save();
    notifyListeners();
    unawaited(refresh(fetch: false));
  }

  void setQuietHours({required bool enabled, int? start, int? end}) {
    store.quietEnabled = enabled;
    if (start != null) store.quietStart = start;
    if (end != null) store.quietEnd = end;
    store.save();
    notifyListeners();
    unawaited(refresh(fetch: false));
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

  /// اعتماد القوالب الرسمية: كل الأنواع ترجع للقالب الافتراضي (النسخ المحفوظة تبقى ولا تنحذف).
  /// يرجع الاختيارات السابقة حتى تنحفظ ضمن النسخة الاحتياطية.
  Map<String, String> resetActiveTemplates() {
    final before = Map<String, String>.from(store.activeTemplate);
    store.activeTemplate.clear();
    store.save();
    notifyListeners();
    return before;
  }

  /// استعادة اختيارات القوالب السابقة (من النسخة الاحتياطية) — النسخ غير الموجودة تُتجاهل.
  void restoreActiveTemplates(Map<String, dynamic> saved) {
    saved.forEach((type, id) {
      final v = '$id';
      if (v == 'default' || variantsOf(type).any((x) => x.id == v)) {
        store.activeTemplate[type] = v;
      }
    });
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
    // معاينة بأرقام تجريبية واضحة: تفعيل/تجديد/تمديد واصل بسعر الاشتراك، وتسديد 10,000
    final paid = switch (type) {
      'renewal' || 'extension' || 'activation' => 35000.0,
      'debtPartial' || 'debtPaid' || 'archivedDebtPaid' => 10000.0,
      _ => null,
    };
    return MilanoCatalog.render(text, MilanoCatalog.sample(now()),
        days: days,
        amount: amount,
        remainingDebt: 5000,
        office: office(),
        eventType: type,
        paidAmount: paid);
  }

  /// نص مُعبّأ لمشترك حقيقي (للإرسال الجديد من تفاصيل المشترك).
  String renderFor(String subscriberId, String type) {
    final f = _facts[subscriberId];
    if (f == null) return '';
    final days = f.expiresAt == null ? 0 : Baghdad.daysBetween(now(), f.expiresAt!);
    return _render(type, f, days: days, remainingDebt: f.currentDebt);
  }

  // ───────── السيرفرات والربط ─────────
  /// فحص اتصال بقيم مؤقتة (ما تنحفظ). يرجع (نجاح، رسالة).
  Future<({bool ok, String text})> testConnection(String url, String token,
      {String? serverId}) async {
    final u = Uri.tryParse(GatewayInput.url(url));
    if (u == null || !GatewayClient.isAllowedUrl(u)) {
      return (ok: false, text: 'العنوان لازم يكون https، أو http لعنوان شبكة محلية فقط');
    }
    final clean = GatewayInput.token(token);
    final t = clean.isEmpty && serverId != null ? await vault.read(serverId) : clean;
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
      final miss = [for (final c in requiredCapabilities) if (!s.supports(c)) c];
      return (
        ok: true,
        text: 'الاتصال ناجح: ${s.serverName} ${s.serverVersion} — $wa'
            '${miss.isEmpty ? '' : ' — ناقص: ${miss.join('، ')}'}'
      );
    } on GatewayAuthFailed {
      return (ok: false, text: 'المفتاح مرفوض');
    } on GatewayError catch (e) {
      return (ok: false, text: 'فشل الاتصال: ${e.message}');
    }
  }

  /// إضافة/تعديل سيرفر. أول سيرفر يصير رئيسي، والباقي احتياطي (للمراقبة فقط).
  Future<GatewayServer> saveServer(
      {String? id, required String name, required String url, String token = '', String? altUrl}) async {
    final existing = store.servers.where((s) => s.id == id).firstOrNull;
    final GatewayServer s;
    if (existing != null) {
      s = existing.copyWith(
          name: name.trim(),
          url: GatewayInput.url(url),
          altUrl: altUrl == null ? null : GatewayInput.url(altUrl));
      store.servers = [for (final x in store.servers) x.id == s.id ? s : x];
    } else {
      final newId = store.servers.isEmpty ? 'main' : 's${now().microsecondsSinceEpoch}';
      s = GatewayServer(newId, name.trim().isEmpty ? 'سيرفر' : name.trim(), GatewayInput.url(url),
          store.primary == null ? 'primary' : 'backup',
          altUrl: GatewayInput.url(altUrl ?? ''));
      store.servers = [...store.servers, s];
    }
    final cleanToken = GatewayInput.token(token);
    if (cleanToken.isNotEmpty) await vault.write(s.id, cleanToken);
    _tokenSet[s.id] = ((await vault.read(s.id)) ?? '').isNotEmpty;
    _clients.remove(s.id);
    store.save();
    await _saveProfile();
    notifyListeners();
    return s;
  }

  /// توافق: ربط سيرفر واحد (الرئيسي).
  Future<void> saveConnection(String url, String token) async {
    final p = store.primary;
    await saveServer(id: p?.id, name: p?.name ?? 'الحاسبة الرئيسية', url: url, token: token);
  }

  Future<void> removeServer(String id) async {
    final wasPrimary = store.primary?.id == id;
    store.servers = [for (final s in store.servers) if (s.id != id) s];
    await vault.delete(id);
    _tokenSet.remove(id);
    _clients.remove(id);
    serverStates.remove(id);
    if (wasPrimary) {
      status = null;
      serverMessages = const [];
      store.lastConfirmedSyncAt = null;
      store.lastFullSyncAt = null;
    }
    store.save();
    notifyListeners();
  }

  Future<void> forgetToken() async {
    final p = store.primary;
    if (p == null) return;
    await vault.delete(p.id);
    _tokenSet[p.id] = false;
    status = null;
    notifyListeners();
  }

  /// تبديل السيرفر الرئيسي يدوياً بدون إرسال مزدوج:
  /// 1) يوقف إرسال الرئيسي القديم (pause). إذا ما استجاب، ما نكمل إلا إذا أكدت إنه طافي
  ///    أو مفصول عن واتساب ([oldIsOff]).
  /// 2) الرسائل اللي وصلت القديم تبقى عنده موقوفة (ما تنعاد للجديد لأن أحداثها معالَجة)،
  ///    واللي ما وصلت (بالصندوق) تروح للجديد فقط.
  /// 3) مزامنة كاملة للجديد. لا تحويل تلقائي أبداً.
  /// يرجع null عند النجاح، أو 'old_unreachable'، أو رسالة خطأ.
  Future<String?> makePrimary(String id, {bool oldIsOff = false}) async {
    final target = store.servers.where((s) => s.id == id).firstOrNull;
    if (target == null) return 'السيرفر غير موجود';
    if (!hasTokenFor(id)) return 'ضيف مفتاح الربط لهذا السيرفر أولاً';
    final old = store.primary;
    if (old?.id == id) return null;
    if (old != null && hasTokenFor(old.id)) {
      client.resetBackoff(); // محاولة فعلية للقديم الآن، مو جواب المهلة السابقة
      try {
        final oc = client;
        final st = await oc.status();
        if (!st.supports('pause')) {
          if (!oldIsOff) return 'old_unreachable';
        } else {
          await oc.pause('switch_primary');
        }
      } on GatewayError {
        if (!oldIsOff) return 'old_unreachable';
      }
    }
    store.servers = [
      for (final s in store.servers)
        s.id == id
            ? s.copyWith(role: 'primary')
            : (s.id == old?.id ? s.copyWith(role: 'backup') : s)
    ];
    store.lastConfirmedSyncAt = null;
      store.lastFullSyncAt = null; // الجديد يحتاج كل المشتركين
    status = null;
    unsupported = null;
    serverMessages = const [];
    client.resetBackoff();
    store.save();
    notifyListeners();
    await refresh();
    return null;
  }

  // ───────── المشترك: الموافقة والإيقاف والسجل ─────────
  Consent consentOf(String id) => store.consentOf(id);
  bool isStopped(String id) => store.stopped.contains(id);
  List<CommEntry> commOf(String id) => store.commOf(id);
  List<Map<String, dynamic>> consentHistoryOf(String id) => store.consentHistory[id] ?? const [];

  /// كل سجل التواصل (الأحدث أولاً) — لصفحة السجل العامة.
  List<(String, CommEntry)> allComm({int limit = 400}) {
    final out = <(String, CommEntry)>[
      for (final e in store.comm.entries)
        for (final c in e.value) (e.key, c)
    ]..sort((a, b) => b.$2.at.compareTo(a.$2.at));
    return out.length > limit ? out.sublist(0, limit) : out;
  }

  Consent _consent(String status, Set<String> types, String source) => Consent(
      status: status,
      types: status == 'granted' ? types : const {},
      at: now(),
      source: source.trim());

  /// تسجيل الموافقة بتاريخها ومصدرها. الرفض/الإلغاء يرسل إلغاء فوري للرسائل المعلّقة.
  Future<void> setConsent(String id, String status, Set<String> types, String source) async {
    store.setConsent(id, _consent(status, types, source));
    if (status != 'granted') {
      _queueCancel(CancelRequest('consent:$id:${now().millisecondsSinceEpoch}', id,
          consentableEventTypes.toList(), 'consent_$status', ''));
    }
    await refresh(fetch: false);
  }

  /// موافقة جماعية (لمن سبق ووافق على إشعارات الخدمة) — تقييم ومزامنة مرة وحدة.
  Future<int> bulkConsent(Iterable<String> ids, String status, Set<String> types, String source) async {
    var n = 0;
    final t = now().millisecondsSinceEpoch;
    for (final id in ids) {
      store.setConsent(id, _consent(status, types, source));
      if (status != 'granted') {
        _queueCancel(CancelRequest('consent:$id:$t', id,
            consentableEventTypes.toList(), 'consent_$status', ''));
      }
      n++;
    }
    await refresh(fetch: false);
    return n;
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
    if (!canUseServer) return const [];
    try {
      return (await client.messages(subscriberId: id, limit: 50)).items;
    } on GatewayError {
      return const [];
    }
  }

  /// آخر قيد بالسجل لنوع/أنواع معيّنة.
  CommEntry? lastComm(String id, {Set<String>? types}) {
    for (final e in store.commOf(id)) {
      if (types == null || types.contains(e.eventType)) return e;
    }
    return null;
  }

  /// موعد التذكير القادم: أقرب رسالة قادمة له (مراجعة/سيرفر)، أو محسوب من قواعد الانتهاء المفعّلة.
  ({DateTime at, String type})? nextReminder(String id) {
    final t = now();
    ({DateTime at, String type})? best;
    void take(DateTime at, String type) {
      if (at.isBefore(t)) return;
      if (best == null || at.isBefore(best!.at)) best = (at: at, type: type);
    }

    for (final c in review) {
      if (c.message.subscriberId == id) take(c.message.scheduledAt, c.message.eventType);
    }
    for (final m in serverMessages) {
      if (m.subscriberId == id &&
          (m.status == MessageStatus.scheduled || m.status == MessageStatus.queued) &&
          m.scheduledAt != null) {
        take(m.scheduledAt!, m.eventType);
      }
    }
    final f = _facts[id];
    final exp = f?.expiresAt;
    if (best == null && exp != null && exp.isAfter(now()) && store.sendMode != SendMode.off) {
      for (final (type, off) in const [
        ('expiry3d', -3), ('expiry1d', -1), ('expiryDay', 0)
      ]) {
        final r = store.rules[type];
        if (r == null || !r.enabled || r.mode == RuleMode.off) continue;
        final day = Baghdad.dayStartUtc(exp).add(Duration(days: off));
        take(quietAdjust(day.add(Duration(minutes: r.sendAtMinutes))), type);
      }
    }
    return best;
  }

  /// هل نفس الحدث راح يتولاه MILANO تلقائياً (حتى ما تنفتح نافذة واتساب يدوية مكررة)؟
  bool handlesAutomatically(String subscriberId, String eventType) {
    final r = store.rules[eventType];
    return configured &&
        unsupported == null &&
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
      ..._forecast,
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
/// كل المشتركين الحاليين والجدد يدخلون تلقائياً؛ الموافقة والإيقاف من مخزن المركز.
List<SubscriberFacts> appFacts([AppState? state]) {
  final a = state ?? AppState.i;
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
    final rawExpiry = row['expires'];
    final expiry = rawExpiry is String ? BaghdadTime.parse(rawExpiry) : null;
    final start = expiry == null ? null : Subscriber.periodStart(expiry);
    out.add(SubscriberFacts(
      id: s.id,
      revision: 1,
      sourceUpdatedAt: asOf ?? t,
      name: s.name,
      phone: ReminderFlow.normalizePhone(s.phone) ?? '',
      portalDataAsOf: asOf,
      expiresAt: expiry?.subtract(Baghdad.offset),
      startAt: start == null
          ? null
          : DateTime.utc(start.year, start.month, start.day, start.hour, start.minute)
              .subtract(Baghdad.offset),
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
