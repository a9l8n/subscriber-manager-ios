import 'package:shared_preferences/shared_preferences.dart';
import 'central/central_app_ops.dart';
import 'finance/finance_values.dart';
import 'finance/smart_workflow.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'debt_intents.dart';
import 'debt_ledger.dart';
import 'notification_plan.dart';
import 'reconciliation.dart';
import 'refresh_gate.dart';
import 'debt_ops.dart';
import 'finance/audit_corrections.dart';
import 'finance/closed_period_compat.dart';
import 'finance/finance_backup.dart';
import 'finance/owner_ledger.dart';
import 'finance/owner_reconciliation.dart';
import 'finance/finance_engine.dart';
import 'finance/cycle_debt.dart';
import 'finance/finance_ids.dart';
import 'finance/finance_merge.dart';
import 'finance/finance_time.dart';
import '../models/subscriber.dart';
import 'notif_detector.dart';
import 'notification_center.dart';
import 'smart/signal_cache.dart';
import 'smart/rx_sync.dart';
import 'device_info.dart';
import 'smart/smart_index.dart';
import 'sync_coordinator.dart';
import '../core/optical_signal.dart';
import 'notification_service.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import '../core/notif_time.dart';
import '../core/trusted_clock.dart';
import 'package:sqflite/sqflite.dart';

import 'cloud_backup_service.dart';
import 'ftth_api.dart';

/// يقرأ نفس قاعدة بيانات البرنامج السابق ويدعم ملف النسخة JSON v1.
String _encodeJson(Object? v) => jsonEncode(v);

bool _differsJson(List<Object?> pair) =>
    jsonEncode(pair[0]) != jsonEncode(pair[1]);

typedef _CashReceipt = ({
  String opId,
  String id,
  double amount,
  String? username,
  String note,
  Map<String, dynamic> extra,
  double? expectedDebt,
});

class AppState extends ChangeNotifier {
  static final AppState i = AppState._();
  AppState._()
      : api = FtthApi(),
        _dbName = 'agent_portal_manager.db' {
    _bindPortalSession();
  }

  /// للاختبارات فقط: نسخة معزولة بواجهة وهمية وملف قاعدة بيانات خاص.
  @visibleForTesting
  AppState.forTest({required this.api, required String dbName})
      : _dbName = dbName,
        deferredChecksEnabled = false {
    _bindPortalSession();
  }

  /// جلسة البوابة الموحّدة: الوضع المركزي = يملكها السيرفر ولا يدخل الجهاز بنفسه.
  void _bindPortalSession() {
    api.isServerManaged = () => centralMode;
    api.sessionState.addListener(notifyListeners);
  }

  /// حالة جلسة البوابة الواحدة التي تقرؤها كل الواجهات.
  PortalSessionState get portalSession =>
      centralMode ? PortalSessionState.serverManaged : api.sessionState.value;

  final String _dbName;
  final FtthApi api;

  int _revision = 0;

  /// يزداد مع كل إشعار تغيير؛ تستعمله الشاشات الثقيلة لتخزين نتائجها المحسوبة
  /// وعدم إعادة حساب الديون والفرز إلا عند تغيّر البيانات فعلاً.
  int get revision => _revision;

  @override
  void notifyListeners() {
    _revision++;
    super.notifyListeners();
  }

  /// فحوصات ثانوية مؤجّلة (إشعارات الانتهاء/الفات/التذاكر). تُعطَّل بالاختبارات.
  @visibleForTesting
  bool deferredChecksEnabled = true;

  /// إرسال إشعار فوري. قابل للاستبدال بالاختبارات لالتقاط الإشعارات.
  @visibleForTesting
  Future<void> Function(int id, String title, String body, {String payload})
      notifier = (int id, String title, String body,
              {String payload = 'sync:portal'}) =>
          NotificationService.i.showNow(id, title, body, payload: payload);

  /// مركز الإشعارات الداخلي (سجل يبقى حتى لو انحلّ الحدث). يُحمَّل من الإعدادات عند أول استعمال.
  late final NotificationCenter _notif = NotificationCenter(
      persist: (json) => setSetting('notificationLog', json));
  NotificationCenter get notifications => _notif;

  /// يعيد تحميل سجل الإشعارات من الإعدادات (بعد التحميل المحلي أو الاستيراد).
  void _loadNotifications() {
    final persist = _notif.persist;
    _notif.persist = null; // التحميل لا يعيد الحفظ
    _notif.load(settings['notificationLog']);
    _notif.persist = persist;
  }

  /// يسجّل الحدث بمركز الإشعارات ثم يرسل إشعار النظام وحمولته تحمل معرّف السجل
  /// (للفتح المباشر على الحدث). [sync] هو مجال المزامنة القديم كما كان.
  Future<void> _emit(
    int id,
    String title,
    String body, {
    required String sync,
    required NotifLink link,
    required NotifType type,
    String eventKey = '',
    bool dedupe = false,
    DateTime? occurredAt,
  }) {
    // نوع الإشعار مطفّى من الإعدادات: لا سجل ولا إشعار نظام
    if (!NotifType.enabled(settings['notifTypes'], type)) return Future.value();
    if (dedupe && notifications.exists(link, title, eventKey)) {
      return Future.value();
    }
    String? recId;
    try {
      recId = notifications
          .record(
              link: link,
              title: title,
              body: body,
              eventKey: eventKey,
              type: type,
              occurredAt: occurredAt)
          .id;
    } catch (_) {}
    return notifier(id, title, body, payload: NotifPayload.build(sync, recId));
  }

  /// يسجّل حدثاً بمركز الإشعارات فقط (بلا إشعار نظام): لعمليات المستخدم نفسه
  /// وأحداث الحالة، حتى يبقى لها سجل من غير إزعاج.
  void logActivity(
    String title,
    String body, {
    required NotifType type,
    required NotifLink link,
    String eventKey = '',
    DateTime? occurredAt,
  }) {
    if (!NotifType.enabled(settings['notifTypes'], type)) return;
    if (notifications.exists(link, title, eventKey)) return;
    try {
      notifications.record(
          link: link,
          title: title,
          body: body,
          eventKey: eventKey,
          type: type,
          occurredAt: occurredAt);
    } catch (_) {}
  }

  int _syncFailStreak = 0;
  bool _syncFailLogged = false;
  double? _lastBalanceSeen;

  /// فشل مزامنة متكرر (مرتين متتاليتين) ثم عودتها: حدث واحد لكل انتقال.
  void _noteSyncResult(bool ok) {
    const link = NotifLink(NotifKind.issue, 'sync');
    if (ok) {
      if (_syncFailLogged) {
        logActivity('رجعت المزامنة تشتغل', 'انحدّثت بيانات المشروع الوطني.',
            type: NotifType.sync,
            link: link,
            eventKey: 'ok:${DateTime.now().millisecondsSinceEpoch ~/ 60000}');
      }
      _syncFailStreak = 0;
      _syncFailLogged = false;
      return;
    }
    _syncFailStreak++;
    if (_syncFailStreak >= 2 && !_syncFailLogged) {
      _syncFailLogged = true;
      logActivity('فشلت المزامنة', 'ما قدرنا نحدّث البيانات من المشروع الوطني. الأرقام المعروضة آخر نسخة محفوظة.',
          type: NotifType.sync,
          link: link,
          eventKey: 'fail:${DateTime.now().millisecondsSinceEpoch ~/ 60000}');
    }
  }

  /// تغيّر رصيد المحفظة بين مزامنتين (أول قراءة تسجّل الأساس فقط).
  void _noteBalance(double nb) {
    final old = _lastBalanceSeen;
    _lastBalanceSeen = nb;
    if (old == null || (nb - old).abs() < 1) return;
    final up = nb > old;
    String f(double v) => v.toStringAsFixed(0);
    logActivity(up ? 'زاد رصيد المحفظة' : 'نزل رصيد المحفظة',
        'من ${f(old)} إلى ${f(nb)} د.ع',
        type: NotifType.wallet,
        link: const NotifLink(NotifKind.issue, 'wallet'),
        eventKey: f(nb));
  }

  /// يفعّل/يطفّي نوع إشعار من الإعدادات.
  Future<void> setNotifType(NotifType t, bool on) {
    final m = settings['notifTypes'];
    final next = m is Map ? Map<String, dynamic>.from(m) : <String, dynamic>{};
    next[t.name] = on;
    return setSetting('notifTypes', next);
  }

  bool _detectingNotif = false;

  /// محرك اكتشاف التغييرات: يقارن لقطة المزامنة السابقة بالحالية ويولّد إشعارات
  /// حقيقية فقط. أول تحميل (بلا لقطة سابقة) يسجّل الأساس بلا أي إشعار.
  Future<void> _detectNotifChanges() async {
    if (!deferredChecksEnabled || _detectingNotif || subs.isEmpty) return;
    _detectingNotif = true;
    try {
      final now = DateTime.now();
      final saved = _map(settings['notifSnapshot']);
      // حدود الإشارة الضعيفة + هامش رجوع (Hysteresis) حتى ما تتذبذب الحالة حول الحد
      const weakLimit = OpticalSignal.sensitivityDbm + OpticalSignal.weakMargin;
      final cur = <SubSnap>[];
      for (final row in subs) {
        final id = '${_map(row['self'])['id'] ?? ''}';
        if (id.isEmpty) continue;
        final name =
            '${_map(row['customer'])['displayValue'] ?? row['username'] ?? ''}';
        final exp = DateTime.tryParse('${row['expires'] ?? ''}')?.toLocal();
        final expired = exp != null && !exp.isAfter(now);
        final nearEnd =
            exp != null && !expired && exp.difference(now).inHours <= 72;
        final susp = subscriptionSuspended(id);
        final rx = SignalCache.of('${row['username'] ?? ''}')?.rxDbm;
        final lvl = OpticalSignal.classify(rx);
        final prevW = _map(saved[id])['w'] == true;
        final isWeak = lvl == OpticalLevel.weak || lvl == OpticalLevel.bad;
        // بلا قراءة: تبقى الحالة السابقة (القراءة المفقودة مو «رجعت طبيعية» ولا «ضعيفة»).
        // كانت ضعيفة: ما ترجع طبيعية إلا بتحسن واضح (+1 dB فوق الحد).
        final weak = rx == null
            ? prevW
            : prevW
                ? (isWeak || rx < weakLimit + 1.0)
                : isWeak;
        cur.add(SubSnap(
          id: id,
          name: name,
          active: row['status'] == 'Active',
          expired: expired,
          nearEnd: nearEnd,
          suspended: susp,
          online: row['hasActiveSession'] == true && !susp,
          weak: weak,
          expiresIso: '${row['expires'] ?? ''}',
        ));
      }
      final prev = saved.isEmpty
          ? null
          : {
              for (final e in saved.entries)
                if (SubSnap.fromJson(e.key, e.value) != null)
                  e.key: SubSnap.fromJson(e.key, e.value)!
            };
      final promisesDue = <String, String>{};
      debtPromises.forEach((k, v) {
        if (v is! Map) return;
        final d = DateTime.tryParse('${v['d']}');
        if (d != null && !DateTime(d.year, d.month, d.day).isAfter(DateTime(now.year, now.month, now.day))) {
          promisesDue[k] = '${v['n'] ?? ''}';
        }
      });
      final overdue = NotificationPlan.overdueDueNow(
        customers: customers,
        transactions: transactions,
        debtOf: debtForCustomer,
        days: NotificationPlan.overdueDays(settings['debtOverdueDays']),
        now: now,
      );
      // مرة لكل مشترك بنفس النوع باليوم: لا تكرار للديون/قرب الانتهاء/الإشارة عند كل مزامنة
      final seen = SeenToday.load(settings['notifSeenToday'], ChangeDetector.dayKey(now));
      final events = seen.filter(ChangeDetector.diff(
          prev: prev,
          cur: cur,
          now: now,
          promisesDue: promisesDue,
          overdue: overdue));
      if (events.isNotEmpty) await setSetting('notifSeenToday', seen.toJson());
      for (final e in events) {
        await _emit(
          ('chg:${e.key}').hashCode & 0x7fffffff,
          e.title,
          e.body,
          sync: 'sync:portal',
          link: e.link,
          type: e.type,
          eventKey: e.key,
          dedupe: true,
        );
      }
      final snap = {for (final c in cur) c.id: c.toJson()};
      // نحفظ فقط عند تغيّر اللقطة فعلاً (لا كتابة لقاعدة البيانات بكل مزامنة)
      if (jsonEncode(snap) != jsonEncode(saved)) {
        await setSetting('notifSnapshot', snap);
      }
    } catch (_) {
    } finally {
      _detectingNotif = false;
    }
  }

  bool hasIntent(String id) => _intents.containsKey(id);

  /// الحقيقة الحالية لأهداف الإشعارات (للتحقق عند الفتح).
  NotifLookup get notifLookup => _AppNotifLookup(this);

  /// مصدر دليل رسمي لنجاح عملية تفعيل (معرّف عملية/سجل تفعيل). null = غير متوفر،
  /// فتذهب العمليات المعلّقة للمراجعة اليدوية ولا تُسجَّل تلقائياً.
  Future<Proof> Function(Map<String, dynamic> intent)? activationProof;
  Database? _db;
  bool _ready = false;
  Map<String, dynamic> localState = _emptyState();
  List<Map<String, dynamic>> subs = [];
  double? balance;
  String? partnerId;
  bool loading = false;
  DateTime? lastRefreshAt;
  /// يزيد كلما تغيّرت بيانات البوابة فعلاً (للتحديث الصامت والمزامنة التكيفية)
  int portalVersion = 0;
  // طلب واحد جارٍ + جيل يُبطل الردود القديمة عند تسجيل الخروج (انظر refresh_gate.dart)
  final RefreshGate _gate = RefreshGate();
  bool lastSyncFailed = false;
  String _portalSig = '';
  String? error;
  Map<String, String> _snapshot = {};
  Map<String, double> debts = {};
  final List<Map<String, dynamic>> _pending = [];
  final Set<String> _pendingIds = {};

  static Map<String, dynamic> _emptyState() => {
        'version': 1,
        'customers': <Map<String, dynamic>>[],
        'transactions': <Map<String, dynamic>>[],
        'closedPeriods': <Map<String, dynamic>>[],
        'settings': <String, dynamic>{},
      };

  List<Map<String, dynamic>> get customers => _list(localState['customers']);
  List<Map<String, dynamic>> get transactions =>
      _list(localState['transactions']);
  Map<String, dynamic> get settings => _map(localState['settings']);

  int get total => subs.length + unmatchedCustomers.length;
  int get debtorsCount =>
      subs.where((item) {
        final id = '${_map(item['self'])['id'] ?? ''}';
        return debtFor(id, username: '${item['username'] ?? ''}') > 0;
      }).length +
      unmatchedCustomers
          .where((customer) => debtForCustomer(customer) > 0)
          .length;

  /// الدافعون: سجّلت منهم تسديد/تفعيل مدفوع فعلاً وما عليهم دين.
  /// المدينون: عليهم دين مسجل عندي. المفعّلون عن طريق الشركة بلا حركات لا يدخلون.
  ({int debtors, int paid}) get recordedCounts {
    bool received(Map t) =>
        t['type'] == 'income' || t['type'] == 'activation_paid';
    final paidTx = <String>{
      for (final t in transactions)
        if (received(t)) '${t['customerId'] ?? ''}'
    };
    final paidHist = <String>{
      for (final h in _list(settings['ftthHistory']))
        if (received(h)) '${h['subId']}'
    };
    var debtors = 0, paid = 0;
    for (final item in subs) {
      final id = '${_map(item['self'])['id'] ?? ''}';
      final debt = debtFor(id, username: '${item['username'] ?? ''}');
      if (debt > 0) {
        debtors++;
        continue;
      }
      final local = _match(item);
      if (paidHist.contains(id) ||
          paidTx.contains(id) ||
          (local != null && paidTx.contains('${local['id'] ?? ''}'))) {
        paid++;
      }
    }
    for (final c in unmatchedCustomers) {
      if (debtForCustomer(c) > 0) {
        debtors++;
      } else if (paidTx.contains('${c['id'] ?? ''}')) {
        paid++;
      }
    }
    return (debtors: debtors, paid: paid);
  }

  int get expiredDebtorsCount => subs.where((item) {
        if (item['status'] != 'Expired') return false;
        final id = '${_map(item['self'])['id'] ?? ''}';
        return debtFor(id, username: '${item['username'] ?? ''}') > 0;
      }).length;

  double get totalDebt =>
      subs.fold<double>(0, (sum, item) {
        final id = '${_map(item['self'])['id'] ?? ''}';
        return sum + debtFor(id, username: '${item['username'] ?? ''}');
      }) +
      unmatchedCustomers.fold<double>(
          0, (sum, customer) => sum + debtForCustomer(customer));

  int get expired =>
      subs.where((s) => s['status'] == 'Expired').length +
      unmatchedCustomers.where(_isExpired).length;
  int get connected => subs.where((s) {
        final id = '${_map(s['self'])['id'] ?? ''}';
        return s['status'] == 'Active' &&
            s['hasActiveSession'] == true &&
            !subscriptionSuspended(id);
      }).length;
  int get disconnected => subs.where((s) {
        final id = '${_map(s['self'])['id'] ?? ''}';
        return s['status'] == 'Active' &&
            (s['hasActiveSession'] != true || subscriptionSuspended(id));
      }).length;
  int get nearEnd => subs.where((s) {
        if (s['status'] != 'Active') return false;
        final end = DateTime.tryParse('${s['expires'] ?? ''}');
        if (end == null) return false;
        final days = DateTime(
          end.year,
          end.month,
          end.day,
        )
            .difference(DateTime(
                DateTime.now().year, DateTime.now().month, DateTime.now().day))
            .inDays;
        return days >= 0 && days <= 3;
      }).length;

  List<Map<String, dynamic>> get unmatchedCustomers {
    final matched = <String>{};
    for (final portal in subs) {
      final local = _match(portal);
      final id = '${local?['id'] ?? ''}';
      if (id.isNotEmpty) matched.add(id);
    }
    return customers
        .where((c) => !matched.contains('${c['id'] ?? ''}'))
        .toList();
  }

  /// استرجاع من الصف 'app_prev' ثم من آخر نسخة بسجل النسخ؛ وإلا حالة فارغة (آخر حل).
  Future<Map<String, dynamic>> _recoverFromPrev() async {
    recoveredFromPrev = false;
    try {
      final prev = await _db!.query('app_state',
          where: 'id = ?', whereArgs: ['app_prev'], limit: 1);
      final candidates = <String>[
        if (prev.isNotEmpty) '${prev.first['json']}',
        ...(await _db!.query('app_backup_history',
                orderBy: 'id DESC', limit: 5))
            .map((r) => '${r['json']}'),
      ];
      for (final raw in candidates) {
        try {
          final d = jsonDecode(raw);
          if (d is Map) {
            final m = _normalize(Map<String, dynamic>.from(d));
            recoveredFromPrev = true;
            return m;
          }
        } catch (_) {}
      }
    } catch (_) {}
    return _emptyState();
  }

  bool recoveredFromPrev = false;

  Future<void> loadLocal() async {
    if (_ready) return;
    if (centralAdopted) {
      // قاعدة الجهاز القديمة لا تُفتح ولا تُعدَّل ولا تُحذف: تبقى كما هي.
      _devicePrefs = await loadDevicePrefs();
      localState =
          _normalize({..._emptyState(), 'settings': {..._devicePrefs}});
      centralStale = true;
      _ready = true;
      notifyListeners();
      return;
    }
    final directory = await getDatabasesPath();
    _db = await openDatabase(
      '$directory${Platform.pathSeparator}$_dbName',
      version: 1,
      onCreate: (db, version) async => db.execute(
        'CREATE TABLE app_state (id TEXT PRIMARY KEY, json TEXT NOT NULL, updated_at TEXT NOT NULL)',
      ),
      onOpen: (db) async {
        await db.execute(
          'CREATE TABLE IF NOT EXISTS app_state (id TEXT PRIMARY KEY, json TEXT NOT NULL, updated_at TEXT NOT NULL)',
        );
        await db.execute(
          'CREATE TABLE IF NOT EXISTS app_backup_history (id INTEGER PRIMARY KEY AUTOINCREMENT, json TEXT NOT NULL, created_at TEXT NOT NULL)',
        );
      },
    );
    final rows = await _db!.query(
      'app_state',
      where: 'id = ?',
      whereArgs: ['app'],
      limit: 1,
    );
    var transactionMigrationApplied = false;
    if (rows.isNotEmpty) {
      try {
        final decoded = jsonDecode('${rows.first['json']}');
        if (decoded is Map) {
          final original = Map<String, dynamic>.from(decoded);
          localState = _normalize(original);
          transactionMigrationApplied =
              await compute(_differsJson, <Object?>[original, localState]);
        }
      } catch (_) {
        // سجل 'app' تالف: نسترجع آخر نسخة سليمة بدل التصفير.
        localState = await _recoverFromPrev();
      }
    }
    _snapshot = _stringMap(settings['ftthExpiresSnapshot']);
    _mergeRenewalMarkers();
    debts = _numberMap(settings['ftthDebts']);
    _loadDebtOps();
    _loadPortalBase();
    _loadMergePolicy();
    await _backupBeforeMigration();
    await _autoFinanceBackup();
    final ledgerMigrated = _migrateLedger(record: true);
    _loadIntents();
    _loadNotifications();
    fatCache = _stringMap(settings['ftthFatCache']);
    zoneCache = _stringMap(settings['ftthZoneCache']);
    deviceKeyCache = _stringMap(settings['ftthDeviceKeys']);
    SignalCache.load(settings['signalCache']);
    SignalCache.onTrend = _onRxTrend;
    _loadRxTried();
    await _loadRxRow();
    if (settings['zoneScanV'] != 2) {
      zoneCache.clear();
      final sv = settings;
      sv['zoneScanV'] = 2;
      localState['settings'] = sv;
    }
    _pending
      ..clear()
      ..addAll(_list(settings['ftthPendingExternal']));
    _pendingIds
      ..clear()
      ..addAll(_pending.map((e) => '${_map(e['self'])['id'] ?? ''}'));
    partnerId = settings['ftthPartnerId']?.toString();
    final applyLightThemeMigration =
        settings['appearanceLightDefaultV335'] != true;
    if (applyLightThemeMigration) {
      if (settings['themeMode'] == 'dark') settings['themeMode'] = 'light';
      settings['appearanceLightDefaultV335'] = true;
    }
    final rebateMigrated = _migrateRebates();
    await _loadPortalCache();
    _ready = true;
    if (applyLightThemeMigration ||
        transactionMigrationApplied ||
        rebateMigrated ||
        ledgerMigrated) {
      await _persist();
    }
    notifyListeners();
  }

  /// آخر بيانات بوابة محفوظة محلياً: تظهر فور فتح التطبيق قبل اكتمال الشبكة.
  Future<void> _loadPortalCache() async {
    if (centralMode) return;
    try {
      final r = await _db!.query('app_state',
          where: 'id = ?', whereArgs: ['portal'], limit: 1);
      if (r.isEmpty) return;
      final d = jsonDecode('${r.first['json']}');
      if (d is! Map) return;
      final rows = _list(d['rows']);
      if (rows.isEmpty) return;
      _portalSig = '${d['sig'] ?? ''}';
      balance = (d['balance'] as num?)?.toDouble();
      lastRefreshAt = DateTime.tryParse('${d['at'] ?? ''}');
      subs = _mergePortal(rows);
    } catch (_) {}
  }

  Future<void> _savePortalCache(
      List<Map<String, dynamic>> rows, String sig) async {
    try {
      final encoded = await compute(_encodeJson, <String, dynamic>{
        'rows': rows,
        'sig': sig,
        'balance': balance,
        'at': DateTime.now().toIso8601String(),
      });
      await _db!.insert(
          'app_state',
          {
            'id': 'portal',
            'json': encoded,
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace);
    } catch (_) {}
  }


  // ───────── الوضع المركزي ─────────
  // السيرفر هو الكاتب الوحيد: الحالة هنا نسخة قراءة تُجلب منه، وكل عملية مالية
  // طلب واحد بمعرّفها مفتاح تكرار. لا قاعدة تشغيل ولا حفظ مالي على الجهاز.
  CentralAppOps? _central;
  String? _centralRevision;
  Map<String, dynamic> _devicePrefs = {};

  /// الوضع المركزي مفعّل: مرتبط الآن، أو معتمد سابقاً (مختوم) فلا عودة للمحلي.
  bool get centralMode => _central != null || centralAdopted;

  /// اعتُمد الوضع المركزي على هذا الجهاز: القاعدة المحلية القديمة تبقى للقراءة
  /// الأرشيفية ولا يُكتب عليها، وفصل الاقتران أو انقطاع السيرفر لا يعيد العمل
  /// المحلي المستقل. القرار يُحفظ ولا يُلغى من الواجهة.
  static bool centralAdopted = false;

  static const String adoptedKey = 'milanoCentralAdoptedV1';

  static Future<void> loadAdoption() async {
    final prefs = await SharedPreferences.getInstance();
    centralAdopted = prefs.getBool(adoptedKey) ?? false;
  }

  static Future<void> markAdopted() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(adoptedKey, true);
    centralAdopted = true;
  }

  /// البيانات المعروضة قديمة (السيرفر غير متاح): للعرض فقط ولا كتابة.
  bool centralStale = false;

  /// وقت آخر جلب ناجح من السيرفر لما يُعرض الآن.
  DateTime? centralFetchedAt;

  /// مفاتيح تخص هذا الجهاز وحده (مظهر وتنقل وسجل إشعارات…)، وأي مفتاح غير معروف
  /// للسيرفر. ما عداها إعدادات مشتركة أو بيانات يملكها السيرفر.
  static bool isDeviceKey(String key) {
    if (const {
      'themeMode', 'themeAccent', 'themeName', 'bottomNavOrder', 'homeLayout',
      'homeActions', 'subscribersUi', 'showDateTime', 'faceIdLock',
      'faceIdLockMinutes', 'notificationLog', 'notifSeenToday', 'notifSnapshot',
      'notifTypes', 'appBadge', 'appearanceLightDefaultV335', 'language',
    }.contains(key)) {
      return true;
    }
    return !_serverSettingKeys.contains(key);
  }

  static const Set<String> _serverSettingKeys = {
    'agentDisplayName', 'customPlans', 'debtOverdueDays', 'defaultPlanPrice',
    'fatAlertEnabled', 'fatAlertThreshold', 'favoriteSubscribers', 'hiddenPlans',
    'hideHoursInWhatsApp', 'hideTimeInWhatsApp', 'localNotes', 'messageTemplates',
    'mobileManualMessaging', 'notifyDailyDebt', 'notifyExpiringSoon',
    'notifyExpiry', 'notifyOnDebt', 'notifyOnPayment', 'notifyOnRenewal',
    'officeAddress', 'officeClose', 'officeDays', 'officeHolidays', 'officeLogo',
    'officeName', 'officeOpen', 'officePhone', 'officeWhatsapp', 'receiptFooter',
    'receiptOptions',
    'onuClass', 'paymentSendWhatsApp', 'prices', 'rebatePerActivation',
    'rebatePerActivationIqd', 'showDebtOnCards', 'showDebtReminderBadge',
    'showNanoSignal', 'smartGroups', 'smartRules', 'smartSearchRoutes',
    'subscriptionPeriod', 'whatsappAutomaticRemindersEnabled',
    'whatsappComputerEventsEnabled', 'whatsappMode',
  };

  /// يربط التطبيق بالسيرفر ويجلب أول لقطة. [devicePrefs] تفضيلات الجهاز المحفوظة.
  Future<void> attachCentral(CentralAppOps ops,
      {Map<String, dynamic> devicePrefs = const {},
      bool tolerateOffline = false}) async {
    _central = ops;
    _devicePrefs = Map<String, dynamic>.from(devicePrefs);
    try {
      await refreshCentral(force: true);
      // أول قراءة ناجحة من السيرفر: اعتماد الوضع المركزي نهائياً على الجهاز.
      if (!centralStale) await markAdopted();
    } catch (e) {
      if (!tolerateOffline) rethrow;
      // يبدأ فارغاً بحالة خطأ ظاهرة؛ لا رجوع لقاعدة محلية.
      localState = _normalize({..._emptyState(), 'settings': {..._devicePrefs}});
      _ready = true;
      error = '$e';
      notifyListeners();
    }
    _centralTimer?.cancel();
    if (deferredChecksEnabled) {
      _centralTimer = Timer.periodic(const Duration(seconds: 20), (_) async {
        try {
          if (await refreshCentral()) error = null;
        } catch (_) {}
      });
    }
  }

  Timer? _centralTimer;

  /// فك الارتباط (خروج): يوقف التحديث ويصفّر العرض، ولا يعيد العمل المحلي.
  void detachCentral() {
    _centralTimer?.cancel();
    _central = null;
    _centralRevision = null;
    // فصل الاقتران لا يعيد العمل المحلي: يبقى الجهاز مختوماً بلا بيانات ولا كتابة.
    localState = _normalize({..._emptyState(), 'settings': {..._devicePrefs}});
    subs = [];
    centralStale = centralAdopted;
    notifyListeners();
  }

  /// يجلب لقطة جديدة إن تغيّرت حالة السيرفر. يرجع true إن تغيّر العرض.
  Future<bool> refreshCentral({bool force = false}) async {
    final ops = _central;
    if (ops == null) {
      if (centralAdopted && !centralStale) {
        centralStale = true;
        notifyListeners();
      }
      return false;
    }
    final CentralSnapshot? snapshot;
    try {
      snapshot = await ops.snapshot(known: force ? null : _centralRevision);
    } on CentralOfflineRead {
      if (!centralStale) {
        centralStale = true;
        notifyListeners();
      }
      return false;
    }
    if (snapshot == null) {
      if (centralStale) {
        centralStale = false;
        centralFetchedAt = DateTime.now().toUtc();
        notifyListeners();
        return true;
      }
      return false;
    }
    centralStale = snapshot.fromCache;
    centralFetchedAt = snapshot.fetchedAt;
    final state = Map<String, dynamic>.from(snapshot.state);
    final merged = Map<String, dynamic>.from(_map(state['settings']))
      ..addAll(_devicePrefs);
    state['settings'] = merged;
    localState = _normalize(state);
    _snapshot = _stringMap(settings['ftthExpiresSnapshot']);
    _mergeRenewalMarkers();
    debts = _numberMap(settings['ftthDebts']);
    _loadDebtOps();
    _loadPortalBase();
    _loadMergePolicy();
    _loadIntents();
    _loadNotifications();
    fatCache = _stringMap(settings['ftthFatCache']);
    zoneCache = _stringMap(settings['ftthZoneCache']);
    deviceKeyCache = _stringMap(settings['ftthDeviceKeys']);
    partnerId = settings['ftthPartnerId']?.toString();
    _ready = true;
    _dataVersion++;
    lastRefreshAt = snapshot.syncedAt;
    subs = _mergePortal(snapshot.subscriptions);
    // لقطة المخبأ لا تُعدّ مرجع مراجعة: أول اتصال ناجح يجلب كاملاً.
    _centralRevision = snapshot.fromCache ? null : snapshot.revision;
    notifyListeners();
    return true;
  }

  /// يشغّل عملية على السيرفر ثم يحدّث العرض. فشل التحديث بعد نجاح الكتابة لا
  /// يُظهَر كفشل للعملية؛ العرض يلحق بالدورة التالية.
  CentralAppOps _centralOps() {
    final ops = _central;
    if (ops == null) {
      throw StateError(
          'الجهاز غير مقترن بالسيرفر المركزي. أعد الاقتران لتنفيذ العمليات؛ لا عمل محلي مستقل بعد اعتماد الوضع المركزي.');
    }
    return ops;
  }

  Future<T> _viaCentral<T>(Future<T> Function(CentralAppOps ops) run) async {
    final ops = _central;
    if (ops == null) {
      throw StateError(
          'الجهاز غير مقترن بالسيرفر المركزي. أعد الاقتران لتنفيذ العمليات؛ لا عمل محلي مستقل بعد اعتماد الوضع المركزي.');
    }
    if (centralStale) {
      // قد يكون السيرفر عاد: حدّث أولاً، وإلا فالبيانات غير محدثة ولا كتابة.
      try {
        await refreshCentral(force: true);
      } catch (_) {}
      if (centralStale) {
        throw StateError(
            'البيانات المعروضة غير محدّثة (السيرفر المركزي غير متاح). لا تُنفَّذ العمليات المالية حتى عودته.');
      }
    }
    final result = await run(ops);
    try {
      await refreshCentral(force: true);
    } catch (_) {}
    return result;
  }

  /// قرار معتمد: دفتر السيرفر إضافي فقط (append-only) فلا حذف للحركات ولا
  /// لبيانات المشترك منه؛ الإلغاء يتم بعكس/إلغاء موثّق في السيرفر.
  Never _notYetCentral(String what) => throw StateError(
      '«$what» غير متاح في الوضع المركزي: دفتر السيرفر لا تُحذف منه الحركات، والتصحيح يتم بإلغاء أو عكس موثّق.');

  Future<void> _saveDevicePrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final mine = {
      for (final e in settings.entries)
        if (isDeviceKey(e.key)) e.key: e.value
    };
    _devicePrefs = mine;
    await prefs.setString('milanoDevicePrefsV1', jsonEncode(mine));
  }

  static Future<Map<String, dynamic>> loadDevicePrefs() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final raw = prefs.getString('milanoDevicePrefsV1');
      final value = raw == null ? null : jsonDecode(raw);
      return value is Map ? Map<String, dynamic>.from(value) : {};
    } catch (_) {
      return {};
    }
  }

  Future<void> _persistTail = Future.value();

  /// الحفظ متسلسل حتى لا يكتب حفظ أقدم فوق أحدث، والترميز يجري خارج خيط الواجهة.
  Future<void> _persist() {
    _dataVersion++;
    final next = _persistTail.then((_) => _persistNow());
    _persistTail = next.catchError((_) {});
    return next;
  }

  Future<void> _persistNow() async {
    if (centralMode) return _saveDevicePrefs();
    if (!_ready) await loadLocal();
    _migrateLedger();
    final savedSettings = settings;
    savedSettings['ftthDebtBase'] = _portalBase;
    savedSettings['debtIntents'] = _intents;
    savedSettings['debtMergePolicy'] = _mergePolicy;
    savedSettings['ftthExpiresSnapshot'] = _snapshot;
    savedSettings['ftthInAppRenewals'] = {
      for (final e in _inAppIds.entries) e.key: e.value.toIso8601String()
    };
    savedSettings['ftthDebts'] = debts;
    savedSettings['debtOps'] = _debtOps;
    savedSettings['ftthPendingExternal'] = _pending;
    if (partnerId != null) savedSettings['ftthPartnerId'] = partnerId;
    localState['settings'] = savedSettings;
    localState = _normalize(localState);
    final encoded = await compute(_encodeJson, localState);
    await _writeState(encoded);
    _scheduleCloudBackup();
  }

  Future<void> _writeState(String encoded, {String? backup}) async {
    final stamp = DateTime.now().toUtc().toIso8601String();
    // ذرّية: النسخة السابقة السليمة تُحفظ بنفس المعاملة قبل الكتابة، فانقطاع التطبيق لا يترك حالة تالفة بلا بديل.
    await _db!.transaction((txn) async {
      if (backup != null) {
        await txn.insert('app_backup_history', {
          'json': backup,
          'created_at': stamp,
        });
      }
      final old = await txn.query('app_state',
          where: 'id = ?', whereArgs: ['app'], limit: 1);
      if (old.isNotEmpty) {
        await txn.insert(
            'app_state',
            {
              'id': 'app_prev',
              'json': '${old.first['json']}',
              'updated_at': '${old.first['updated_at']}',
            },
            conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await txn.insert(
          'app_state',
          {'id': 'app', 'json': encoded, 'updated_at': stamp},
          conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  void _scheduleCloudBackup() {
    final cloudSettings = settings;
    CloudBackupService.instance.scheduleAutoBackup(
      buildJson: () => compute(_encodeJson, exportBackup()),
      googleDriveEnabled:
          cloudSettings['cloudBackupGoogleDriveEnabled'] == true,
      iCloudEnabled:
          Platform.isIOS && cloudSettings['cloudBackupICloudEnabled'] != false,
    );
  }

  // ───────── السجل المالي: مصدر الدين الوحيد ─────────
  // الدين لا يُقرأ من debts[id] ولا من حقل debt القديم، بل يُحسب دائماً من الحركات
  // (انظر debt_ledger.dart). debts[id] يبقى نسخة مرآة للتوافق مع النسخ الاحتياطية فقط.
  Map<String, Map<String, dynamic>> _portalBase = {}; // id ← {b: رصيد الترحيل, c: آخر معرّف حركة وقتها}
  Object? _idxTx;
  Object? _idxHist;
  int _idxTxLen = -1;
  int _idxHistLen = -1;
  Map<String, List<LedgerEntry>> _txByCustomer = {};
  Map<String, List<LedgerEntry>> _histBySub = {};

  /// فهرس مشتق من الحركات يُعاد بناؤه تلقائياً عند أي تغيير بقوائم الحركات (ليس مخزناً مستقلاً).
  void _ensureIndex() {
    final tx = localState['transactions'];
    final st = localState['settings'];
    final hist = st is Map ? st['ftthHistory'] : null;
    final txLen = tx is List ? tx.length : 0;
    final hLen = hist is List ? hist.length : 0;
    if (identical(tx, _idxTx) &&
        identical(hist, _idxHist) &&
        txLen == _idxTxLen &&
        hLen == _idxHistLen) {
      return;
    }
    final byC = <String, List<LedgerEntry>>{};
    if (tx is List) {
      for (final t in tx) {
        if (t is! Map) continue;
        final type = '${t['type'] ?? ''}';
        if (type != 'charge' && type != 'income' && type != 'waiver') continue;
        byC
            .putIfAbsent('${t['customerId'] ?? ''}', () => [])
            .add(LedgerEntry('${t['id'] ?? ''}', type, _num(t['amount'])));
      }
    }
    final byS = <String, List<LedgerEntry>>{};
    if (hist is List) {
      for (final t in hist) {
        if (t is! Map) continue;
        final type = '${t['type'] ?? ''}';
        if (type != 'charge' && type != 'income' && type != 'waiver') continue;
        byS
            .putIfAbsent('${t['subId'] ?? ''}', () => [])
            .add(LedgerEntry('${t['id'] ?? ''}', type, _num(t['amount'])));
      }
    }
    _txByCustomer = byC;
    _histBySub = byS;
    _idxTx = tx;
    _idxHist = hist;
    _idxTxLen = txLen;
    _idxHistLen = hLen;
  }

  List<LedgerEntry> _entriesOf(Map<String, dynamic> customer) {
    _ensureIndex();
    return _txByCustomer['${customer['id'] ?? ''}'] ?? const [];
  }

  /// تسوية الترحيل: المحفوظة للعميل المرحَّل، أو (قبل أول حفظ) المحسوبة من القاعدة القديمة.
  double _adjustOf(Map<String, dynamic> customer) {
    if (customer['ledgerV'] == 1) return _num(customer['ledgerAdjust']);
    return DebtLedger.migrationAdjust(
      opening: _num(customer['openingDebt']),
      legacyDebt: _num(customer['debt']),
      entries: _entriesOf(customer),
    );
  }

  /// رصيد العميل الخام (قد يكون سالباً = دائن)
  double _customerRaw(Map<String, dynamic> customer) =>
      DebtLedger.customerBalance(
        opening: _num(customer['openingDebt']),
        adjust: _adjustOf(customer),
        entries: _entriesOf(customer),
      );

  /// رصيد مخزن البوابة (اشتراك بلا عميل محلي وقت التسجيل)
  double _portalDebt(String id) {
    _ensureIndex();
    final base = _portalBase[id];
    return DebtLedger.portalBalance(
      base: base == null ? 0 : _num(base['b']),
      cutoff: base == null ? 0 : (base['c'] as num?)?.toInt() ?? 0,
      entries: _histBySub[id] ?? const [],
    );
  }

  /// مجموع المخزنين بلا قصّ عند الصفر (للحسابات التي تحتاج الفرق الحقيقي)
  double _rawDebt(String id, {String? username}) {
    final local = _matchConfirmed({'self': {'id': id}, 'username': username ?? ''});
    return _portalDebt(id) + (local == null ? 0 : _customerRaw(local));
  }

  /// الدين الحالي لاشتراك بوابة — من السجل المالي فقط.
  double debtFor(String id, {String? username}) {
    final local = _matchConfirmed({'self': {'id': id}, 'username': username ?? ''});
    return DebtLedger.totalWithPolicy(
      portal: _portalDebt(id),
      customer: local == null ? 0 : _customerRaw(local),
      policy: _mergePolicy[id],
    );
  }

  // ───────── منع الاحتساب المزدوج عند دمج رصيد البوابة مع العميل المحلي ─────────
  // الأصل: كل عملية تُكتب بمخزن واحد فقط فالمجموع صحيح. لكن إن وُجد رصيد موجب بالمخزنين معاً
  // لنفس الاشتراك يُعلَّم «تداخلاً محتملاً» ليراجعه المستخدم، وله أن يعتمد رصيد العميل وحده.
  Map<String, String> _mergePolicy = {}; // id ← 'sum' | 'customer'

  void _loadMergePolicy() {
    final raw = settings['debtMergePolicy'];
    _mergePolicy = raw is Map
        ? {
            for (final e in raw.entries)
              if ('${e.value}' == 'customer') '${e.key}': 'customer'
          }
        : {};
  }

  /// اشتراكات رصيدها موجب بمخزن البوابة وبالعميل معاً ولم يُحسم أمرها.
  List<({String id, String name, double portal, double customer})>
      get debtOverlaps {
    final out = <({String id, String name, double portal, double customer})>[];
    final ids = <String>{...debts.keys, ..._histBySubKeys()};
    for (final id in ids) {
      final local = _match({'self': {'id': id}, 'username': ''});
      if (local == null) continue;
      final p = _portalDebt(id);
      final c = _customerRaw(local);
      if (DebtLedger.overlaps(
          portal: p, customer: c, policy: _mergePolicy[id])) {
        out.add((
          id: id,
          name: '${local['name'] ?? local['username'] ?? id}',
          portal: p,
          customer: c
        ));
      }
    }
    return out;
  }

  Iterable<String> _histBySubKeys() {
    _ensureIndex();
    return _histBySub.keys;
  }

  /// 'customer' = اعتمد رصيد العميل وتجاهل رصيد البوابة (مكرر). null/'sum' = اجمع (الافتراضي).
  Future<void> setMergePolicy(String id, String? policy) async {
    if (centralMode) {
      return _viaCentral((o) => o.setMergePolicy(id,
          policy == 'customer' ? 'customer' : null,
          opId: 'merge-$id-${DateTime.now().millisecondsSinceEpoch}'));
    }
    if (policy == 'customer') {
      _mergePolicy[id] = 'customer';
    } else {
      _mergePolicy.remove(id);
    }
    await _persist();
    notifyListeners();
  }

  double debtForCustomer(Map<String, dynamic> customer) =>
      DebtLedger.total(portal: 0, customer: _customerRaw(customer));

  void _loadPortalBase() {
    _portalBase = {};
    final raw = settings['ftthDebtBase'];
    if (raw is Map) {
      raw.forEach((k, v) {
        if (v is Map) _portalBase['$k'] = Map<String, dynamic>.from(v);
      });
    }
  }

  /// ترحيل غير مدمّر: يثبّت الرصيد الظاهر قبل التوحيد (بلا تعديل أي حركة أو openingDebt أو debt أصلي)
  /// عبر حقلين مضافين فقط (ledgerAdjust/ledgerV) وقاعدة بوابة (ftthDebtBase).
  /// آمن للتكرار: لا يلمس إلا ما لم يُرحَّل بعد، فتكراره لا يغيّر أي رصيد ولا يضيف صفوفاً.
  /// يسجّل في settings['debtMigrationReport'] صفوف «قبل/بعد/السبب» لكل ما تأثّر.
  /// [record]: عند الإقلاع يكتب ملخص التشغيل أيضاً. يرجع true إذا تغيّر شيء.
  bool _migrateLedger({bool record = false}) {
    var changed = false;
    final rows = <Map<String, dynamic>>[];
    final now = DateTime.now().toUtc().toIso8601String();
    var customersMigrated = 0;
    var portalMigrated = 0;

    // 1) عملاء محليون غير مرحَّلين
    final custs = customers;
    var custTouched = false;
    for (final c in custs) {
      if (c['ledgerV'] == 1) continue;
      final entries = _entriesOf(c);
      final opening = _num(c['openingDebt']);
      final legacy = _num(c['debt']);
      final adj = DebtLedger.migrationAdjust(
          opening: opening, legacyDebt: legacy, entries: entries);
      final before = DebtLedger.legacyDisplayed(
          opening: opening, legacyDebt: legacy, entries: entries);
      c['ledgerAdjust'] = adj;
      c['ledgerV'] = 1;
      custTouched = true;
      customersMigrated++;
      if (adj != 0) {
        rows.add({
          'kind': 'customer',
          'id': '${c['id'] ?? ''}',
          'name': '${c['name'] ?? c['username'] ?? ''}',
          'before': before,
          'after': DebtLedger.total(
              portal: 0,
              customer: DebtLedger.customerBalance(
                  opening: opening, adjust: adj, entries: entries)),
          'reason': reasonFrozenLegacy,
          'at': now,
        });
      }
    }
    if (custTouched) {
      localState['customers'] = custs;
      changed = true;
    }

    // 2) قواعد مخزن البوابة (من debts القديم) — مرة لكل id
    _ensureIndex();
    final ids = <String>{...debts.keys, ..._histBySub.keys};
    for (final id in ids) {
      if (_portalBase.containsKey(id)) continue;
      final hist = _histBySub[id] ?? const [];
      final base = debts.containsKey(id) ? debts[id]! : 0.0;
      _portalBase[id] = {'b': base, 'c': DebtLedger.maxId(hist)};
      portalMigrated++;
      changed = true;
      // اشتراك صار مطابقاً لعميل محلي بعد أن كان له رصيد بوابة: القاعدة القديمة كانت تعرض debts[id] وحده
      // وتتجاهل حركات العميل اللاحقة. الآن يُجمع المخزنان. لا يُعدَّل شيء مخزّن؛ يُسجَّل الفرق.
      if (debts.containsKey(id)) {
        final local = _match({'self': {'id': id}, 'username': ''});
        if (local != null && _customerRaw(local).abs() > 0.0001) {
          rows.add({
            'kind': 'matched-merge',
            'id': id,
            'name': '${local['name'] ?? local['username'] ?? ''}',
            'before': base,
            'after': debtFor(id),
            'reason': reasonMatchedMerge,
            'at': now,
          });
        }
      }
    }

    if (rows.isNotEmpty || (record && (customersMigrated + portalMigrated) > 0)) {
      final st = settings;
      if (rows.isNotEmpty) {
        final old = _list(st['debtMigrationReport']);
        old.addAll(rows);
        while (old.length > 500) {
          old.removeAt(0);
        }
        st['debtMigrationReport'] = old;
      }
      if (record && (customersMigrated + portalMigrated) > 0) {
        final runs = _list(st['debtMigrationRuns'])
          ..add({
            'at': now,
            'customers': customersMigrated,
            'portalIds': portalMigrated,
            'listed': rows.length,
            'changed': rows.where((r) => (_num(r['before']) - _num(r['after'])).abs() > 0.0001).length,
          });
        while (runs.length > 10) {
          runs.removeAt(0);
        }
        st['debtMigrationRuns'] = runs;
      }
      localState['settings'] = st;
      changed = true;
    }
    return changed;
  }

  /// هل بقي شيء لم يُرحَّل؟ (يُستعمل لأخذ النسخة الاحتياطية قبل أول ترحيل)
  bool _ledgerMigrationPending() {
    for (final c in customers) {
      if (c['ledgerV'] != 1) return true;
    }
    _ensureIndex();
    for (final id in {...debts.keys, ..._histBySub.keys}) {
      if (!_portalBase.containsKey(id)) return true;
    }
    return false;
  }

  /// لقطة مالية فقط (بلا أي بيانات بطاقات: البطاقات في Keychain ولا تدخل حالة التطبيق).
  Map<String, dynamic> _financialSnapshot(String label) => {
        'format': 1,
        'label': label,
        'createdAt': DateTime.now().toUtc().toIso8601String(),
        'customers': [
          for (final c in customers)
            {
              for (final k in const [
                'id',
                'name',
                'username',
                'portalSubscriptionId',
                'openingDebt',
                'debt',
                'ledgerAdjust',
                'ledgerV'
              ])
                if (c.containsKey(k)) k: c[k]
            }
        ],
        'transactions': transactions,
        'ftthHistory': _list(settings['ftthHistory']),
        'ftthDebts': Map<String, double>.from(debts),
        'debtOps': Map<String, Map<String, dynamic>>.from(_debtOps),
        'debtIntents': Map<String, Map<String, dynamic>>.from(_intents),
        'ftthDebtBase': Map<String, Map<String, dynamic>>.from(_portalBase),
        'debtMergePolicy': Map<String, String>.from(_mergePolicy),
      };

  static const _preMigrationRow = 'pre_ledger_migration';

  /// نسخة مالية احتياطية تُؤخذ مرة واحدة قبل أول ترحيل (لا تُستبدل لاحقاً).
  Future<void> _backupBeforeMigration() async {
    try {
      final db = _db;
      if (db == null || !_ledgerMigrationPending()) return;
      final existing = await db.query('app_state',
          where: 'id = ?', whereArgs: [_preMigrationRow], limit: 1);
      if (existing.isNotEmpty) return;
      await db.insert(
        'app_state',
        {
          'id': _preMigrationRow,
          'json': jsonEncode(_financialSnapshot('pre_ledger_migration')),
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    } catch (_) {}
  }

  /// نص النسخة المالية المأخوذة قبل الترحيل (null إن لم تُؤخذ).
  Future<String?> preMigrationBackupJson() async {
    if (centralMode) return null;
    try {
      await loadLocal();
      final r = await _db!.query('app_state',
          where: 'id = ?', whereArgs: [_preMigrationRow], limit: 1);
      return r.isEmpty ? null : '${r.first['json']}';
    } catch (_) {
      return null;
    }
  }

  /// تصدير لقطة مالية حالية (بلا بيانات بطاقات).
  Map<String, dynamic> exportFinancialBackup() =>
      _financialSnapshot('manual_export');

  /// صفوف تقرير المطابقة: المسجّلة عند الترحيل + التداخلات الحالية.
  List<ReconRow> get reconciliationRows {
    final out = <ReconRow>[
      for (final r in _list(settings['debtMigrationReport'])) ReconRow.fromJson(r)
    ];
    final now = DateTime.now().toUtc().toIso8601String();
    for (final o in debtOverlaps) {
      out.add(ReconRow(
        kind: 'overlap',
        id: o.id,
        name: o.name,
        before: null,
        after: o.portal + o.customer,
        reason: reasonOverlap,
        at: now,
      ));
    }
    return out;
  }

  List<Map<String, dynamic>> get migrationRuns =>
      _list(settings['debtMigrationRuns']);

  // ───────── ربط مشترك البوابة بالعميل المحلي ─────────
  // الترتيب: local:<id> ← معرّف البوابة ← اسم المستخدم ← الاسم. تطابق واحد = عميل، أكثر = غامض = لا ربط.
  // القيم الفارغة وnull والنص 'null' ليست مفاتيح (كان '${null}' يصير 'null' فيطابق عميلاً بلا اسم).
  // الربط بالاسم وحده «غير مؤكد»: يُستعمل للعرض فقط، ولا تُسنَد إليه عملية مالية جديدة (_matchConfirmed).
  // الفهرس يُبنى عند تغيّر القائمة الخام (كل الكتابات تستبدل القائمة كلها)؛ وكل تطابق يُعاد التحقق من
  // مفتاحه قبل إرجاعه، فإن عدّل كود ما عنصراً في مكانه يُعاد البناء بدل إرجاع عميل خاطئ.
  static String _key(Object? v) {
    if (v == null) return '';
    final k = '$v'.trim().toLowerCase();
    return k == 'null' ? '' : k;
  }

  /// للمعرّفات: قص المسافات فقط مع الحفاظ على حالة الأحرف (كما كان).
  static String _idKey(Object? v) {
    if (v == null) return '';
    final k = '$v'.trim();
    return k == 'null' ? '' : k;
  }

  static String _custUserKey(Map c) => _key(c['username'] ?? c['user'] ?? c['profile']);
  static String _custNameKey(Map c) => _key(c['name'] ?? c['firstname']);
  static String _custPortalKey(Map c) => _idKey(c['portalSubscriptionId']);

  Object? _custIdxSrc;
  int _custIdxLen = -1;
  int _custIdxVer = -1;
  final Map<String, List<Map>> _custById = {};
  final Map<String, List<Map>> _custByPortal = {};
  final Map<String, List<Map>> _custByUser = {};
  final Map<String, List<Map>> _custByName = {};

  void _ensureCustIndex({bool force = false}) {
    final raw = localState['customers'];
    final len = raw is List ? raw.length : 0;
    if (!force &&
        identical(raw, _custIdxSrc) &&
        len == _custIdxLen &&
        _custIdxVer == _dataVersion) {
      return;
    }
    _custById.clear();
    _custByPortal.clear();
    _custByUser.clear();
    _custByName.clear();
    void put(Map<String, List<Map>> m, String k, Map c) {
      if (k.isNotEmpty) (m[k] ??= []).add(c);
    }

    if (raw is List) {
      for (final c in raw) {
        if (c is! Map) continue;
        put(_custById, _idKey(c['id']), c);
        put(_custByPortal, _custPortalKey(c), c);
        put(_custByUser, _custUserKey(c), c);
        put(_custByName, _custNameKey(c), c);
      }
    }
    _custIdxSrc = raw;
    _custIdxLen = len;
    _custIdxVer = _dataVersion;
  }

  /// يتحقق أن العميل ما زال يحمل المفتاح الذي فُهرس به (حماية من التقادم).
  static bool _stillKeyed(Map c, String via, String key) => switch (via) {
        'local' => _idKey(c['id']) == key,
        'id' => _custPortalKey(c) == key,
        'user' => _custUserKey(c) == key,
        _ => _custNameKey(c) == key,
      };

  /// للاختبار فقط: دمج نسختين كما يجري عند المزامنة السحابية/الاستعادة.
  @visibleForTesting
  static Map<String, dynamic> debugMergeState(
          Map<String, dynamic> local, Map<String, dynamic> remote) =>
      _mergeState(_normalize(local), _normalize(remote));

  /// للاختبار فقط: نتيجة الربط للعرض (قد تكون بالاسم).
  @visibleForTesting
  Map<String, dynamic>? debugMatch(Map<String, dynamic> portal) => _match(portal);

  /// للاختبار فقط: الربط المؤكد المسموح للعمليات المالية.
  @visibleForTesting
  Map<String, dynamic>? debugMatchConfirmed(Map<String, dynamic> portal) =>
      _matchConfirmed(portal);

  /// للمراسلات (قراءة فقط): الربط مؤكد بمعرّف أو اسم مستخدم أو عميل محلي، أو اشتراك بوابة
  /// بلا عميل محلي (الدين مسجّل على معرّفه نفسه). الربط بالاسم أو المتعدد غير مؤكد.
  bool identityConfirmedFor(Map<String, dynamic> portal) {
    final via = _matchKind(portal).via;
    return via != 'name' && via != 'ambiguous';
  }

  /// طريقة الربط: local | id | user | name | ambiguous | none.
  ({Map<String, dynamic>? c, String via}) _matchKind(Map<String, dynamic> portal,
      [bool retried = false]) {
    _ensureCustIndex();
    ({Map<String, dynamic>? c, String via})? res;
    String? keyUsed;
    String? viaUsed;
    ({Map<String, dynamic>? c, String via}) hit(Map c, String via, String key) {
      keyUsed = key;
      viaUsed = via;
      return (c: Map<String, dynamic>.from(c), via: via);
    }

    final id =
        _idKey(_map(portal['self'])['id'] ?? portal['portalSubscriptionId']);
    // عميل محلي بلا اشتراك بوابة: معرّفه 'local:<id>' (من قائمة المدينين). نصل إليه مباشرة،
    // وإلا سُجّل الواصل بمخزن البوابة تحت معرّف وهمي ولا ينقص دين العميل.
    if (id.startsWith('local:')) {
      final cid = _idKey(id.substring(6));
      final h = cid.isEmpty ? const <Map>[] : (_custById[cid] ?? const <Map>[]);
      if (h.length == 1) res = hit(h.first, 'local', cid);
    }
    if (res == null && id.isNotEmpty) {
      final sameId = _custByPortal[id] ?? const <Map>[];
      if (sameId.length == 1) res = hit(sameId.first, 'id', id);
      if (sameId.length > 1) return (c: null, via: 'ambiguous');
    }
    if (res == null) {
      final user = _key(portal['username']);
      if (user.isNotEmpty) {
        final sameUser = _custByUser[user] ?? const <Map>[];
        if (sameUser.length == 1) res = hit(sameUser.first, 'user', user);
        if (sameUser.length > 1) return (c: null, via: 'ambiguous');
      }
    }
    if (res == null) {
      final name = _key(
          _map(portal['customer'])['displayValue'] ?? portal['customerName']);
      if (name.isEmpty) return (c: null, via: 'none');
      final sameName = _custByName[name] ?? const <Map>[];
      if (sameName.length == 1) res = hit(sameName.first, 'name', name);
      if (sameName.length > 1) return (c: null, via: 'ambiguous');
    }
    if (res == null) return (c: null, via: 'none');
    // حماية التقادم: لو تغيّر مفتاح العنصر في مكانه نعيد البناء ونعيد البحث مرة واحدة.
    if (!_stillKeyed(res.c!, viaUsed!, keyUsed!)) {
      if (retried) return (c: null, via: 'none');
      _ensureCustIndex(force: true);
      return _matchKind(portal, true);
    }
    // فحص كامل كل 256 استعلاماً في وضع التطوير/الاختبار فقط (لا كلفة بالإصدار النهائي).
    assert(++_custFreshTick % 256 != 1 || _custIndexFresh(),
        'فهرس العملاء متقادم: عُدّل عنصر في مكانه بلا استبدال القائمة');
    return res;
  }

  int _custFreshTick = 0;

  /// فحص كامل (وضع التطوير والاختبارات فقط عبر assert): الفهرس يطابق القائمة الحالية.
  bool _custIndexFresh() {
    final raw = localState['customers'];
    if (raw is! List) return _custByPortal.isEmpty;
    var n = 0;
    for (final c in raw) {
      if (c is! Map) continue;
      final k = _custPortalKey(c);
      if (k.isNotEmpty && !(_custByPortal[k]?.any((x) => identical(x, c)) ?? false)) {
        return false;
      }
      final u = _custUserKey(c);
      if (u.isNotEmpty && !(_custByUser[u]?.any((x) => identical(x, c)) ?? false)) {
        return false;
      }
      final nm = _custNameKey(c);
      if (nm.isNotEmpty && !(_custByName[nm]?.any((x) => identical(x, c)) ?? false)) {
        return false;
      }
      n++;
    }
    var indexed = 0;
    for (final l in _custByName.values) {
      indexed += l.length;
    }
    // كل عنصر مفهرس بالاسم يجب أن يكون موجوداً بالقائمة
    return indexed <= n;
  }

  /// ربط للعرض والقراءة (يشمل الاسم وحده).
  Map<String, dynamic>? _match(Map<String, dynamic> portal) => _matchKind(portal).c;

  /// ربط مؤكد للعمليات المالية: معرّف أو اسم مستخدم أو local:. الاسم وحده لا يكفي.
  Map<String, dynamic>? _matchConfirmed(Map<String, dynamic> portal) {
    final m = _matchKind(portal);
    return m.via == 'name' ? null : m.c;
  }

  /// حالات ربط تحتاج مراجعة يدوية — للعرض فقط، لا تعدّل أي رصيد ولا تعيد الربط.
  List<({String id, String name, String reason})> get identityReview {
    final out = <({String id, String name, String reason})>[];
    for (final row in subs) {
      final id = '${_map(row['self'])['id'] ?? ''}';
      final name = '${_map(row['customer'])['displayValue'] ?? ''}';
      final m = _matchKind(row);
      if (m.via == 'name') {
        out.add((
          id: id,
          name: name,
          reason: 'مربوط بالاسم فقط: يظهر مع العميل المحلي، والعمليات المالية الجديدة تُسجَّل على الاشتراك نفسه.'
        ));
      } else if (m.via == 'ambiguous') {
        out.add((
          id: id,
          name: name,
          reason: 'أكثر من عميل محلي بنفس المعرّف أو المستخدم أو الاسم: ماكو ربط تلقائي.'
        ));
      }
    }
    // عملاء بلا أي مفتاح هوية ولهم حركات: كان خلل null القديم قد يربطهم بمشترك بلا اسم
    final tx = transactions;
    for (final c in customers) {
      if (_custPortalKey(c).isNotEmpty ||
          _custUserKey(c).isNotEmpty ||
          _custNameKey(c).isNotEmpty) {
        continue;
      }
      final cid = '${c['id'] ?? ''}';
      if (cid.isEmpty || !tx.any((t) => '${t['customerId'] ?? ''}' == cid)) continue;
      out.add((
        id: 'local:$cid',
        name: '',
        reason: 'عميل محلي بلا اسم ولا مستخدم ولا معرّف بوابة وله حركات: راجع لمن يعود.'
      ));
    }
    return out;
  }

  void _sync(Map<String, dynamic> portal, Map<String, dynamic> local) {
    final customer = _map(portal['customer']);
    final bundle = portal['bundle'];
    final plan = bundle is Map
        ? '${bundle['displayValue'] ?? bundle['name'] ?? ''}'
        : '${bundle ?? ''}';
    final start = DateTime.tryParse('${portal['startedAt'] ?? ''}');
    final end = DateTime.tryParse('${portal['expires'] ?? ''}');
    local['portalSubscriptionId'] = '${_map(portal['self'])['id'] ?? ''}';
    local['username'] = '${portal['username'] ?? local['username'] ?? ''}';
    final name = '${customer['displayValue'] ?? ''}'.trim();
    if (name.isNotEmpty) local['name'] = name;
    if (plan.trim().isNotEmpty) {
      local['subscriptionName'] = plan;
      local['package'] = plan;
    }
    if (start != null) local['activationDate'] = _date(start);
    if (end != null) local['renewalDate'] = _date(end);
    local['status'] = portal['status'] == 'Expired' ? 'expired' : 'active';
  }

  Future<void> savePortalCustomerPhone({
    required String portalSubscriptionId,
    required String username,
    required String name,
    required String phone,
  }) async {
    if (!_storePhone(portalSubscriptionId, username, name, phone)) return;
    await _persist();
    notifyListeners();
  }

  bool _storePhone(
    String portalSubscriptionId,
    String username,
    String name,
    String phone,
  ) {
    final normalizedPhone = phone.trim();
    if (normalizedPhone.isEmpty) return false;
    final local = _match({
      'self': {'id': portalSubscriptionId},
      'username': username,
      'customer': {'displayValue': name},
    });
    late Map<String, dynamic> savedCustomer;
    if (local != null) {
      local['phone'] = normalizedPhone;
      local['portalSubscriptionId'] = portalSubscriptionId;
      savedCustomer = local;
    } else {
      final list = customers;
      savedCustomer = {
        'id': 'portal:$portalSubscriptionId',
        'portalSubscriptionId': portalSubscriptionId,
        'username': username,
        'name': name,
        'phone': normalizedPhone,
        'source': 'portal_customer_details',
      };
      list.add(savedCustomer);
      localState['customers'] = list;
    }
    for (final subscription in subs) {
      final currentId = '${_map(subscription['self'])['id'] ?? ''}';
      final currentUser = _norm(subscription['username']);
      if (currentId == portalSubscriptionId ||
          (username.isNotEmpty && currentUser == _norm(username))) {
        subscription['_legacy'] = Map<String, dynamic>.from(savedCustomer);
        subscription['localPhone'] = normalizedPhone;
      }
    }
    return true;
  }

  static String _digitsPhone(Object? value) {
    final text = '${value ?? ''}'.trim();
    return RegExp(r'\d{7,}').hasMatch(text) ? text : '';
  }

  static String findPhoneIn(Object? value) {
    if (value is Map) {
      for (final entry in value.entries) {
        final key = '${entry.key}'.toLowerCase();
        if (const {
          'phone',
          'phonenumber',
          'mobile',
          'mobilenumber',
          'telephone',
          'telephonenumber',
          'primaryphone',
          'contactnumber',
        }.contains(key)) {
          final direct = _digitsPhone(entry.value);
          if (direct.isNotEmpty) return direct;
          final nested = findPhoneIn(entry.value);
          if (nested.isNotEmpty) return nested;
        }
      }
      for (final entry in value.entries) {
        final nested = findPhoneIn(entry.value);
        if (nested.isNotEmpty) return nested;
      }
      return '';
    }
    if (value is List) {
      for (final item in value) {
        final nested = findPhoneIn(item);
        if (nested.isNotEmpty) return nested;
        final direct = _digitsPhone(item);
        if (direct.isNotEmpty) return direct;
      }
    }
    return '';
  }

  /// يجلب رقم مشترك واحد من البوابة ويحفظه. يرجع '' إذا ما وُجد.
  Future<String> fetchPhoneFor({
    required String customerId,
    required String portalSubscriptionId,
    required String username,
    required String name,
  }) async {
    if (customerId.isEmpty) return '';
    try {
      final customer = await api.customerDetails(customerId);
      final phone = findPhoneIn(customer);
      if (phone.isEmpty) return '';
      _storePhone(portalSubscriptionId, username, name, phone);
      await _persist();
      notifyListeners();
      return phone;
    } catch (_) {
      return '';
    }
  }

  /// يجلب أرقام الهواتف الناقصة من بوابة FTTH (تفاصيل الزبون) بدفعات متوازية.
  /// يرجع عدد الأرقام التي وُجدت. لا يكتب فوق رقم محفوظ.
  Future<int> fetchMissingPhones({
    void Function(int done, int total)? onProgress,
  }) async {
    final todo = <Map<String, dynamic>>[];
    for (final row in subs) {
      final phone = '${row['localPhone'] ?? ''}'.trim();
      final customerId = '${_map(row['customer'])['id'] ?? ''}';
      if (phone.isEmpty && customerId.isNotEmpty) todo.add(row);
    }
    if (todo.isEmpty) return 0;
    var done = 0;
    var found = 0;
    final cache = <String, String>{};
    Future<void> worker(List<Map<String, dynamic>> part) async {
      for (final row in part) {
        final customerId = '${_map(row['customer'])['id'] ?? ''}';
        try {
          var phone = cache[customerId];
          if (phone == null) {
            final customer = await api.customerDetails(customerId);
            phone = findPhoneIn(customer);
            cache[customerId] = phone;
          }
          if (phone.isNotEmpty &&
              _storePhone(
                '${_map(row['self'])['id'] ?? ''}',
                '${row['username'] ?? ''}',
                '${_map(row['customer'])['displayValue'] ?? ''}',
                phone,
              )) {
            found++;
          }
        } catch (_) {}
        done++;
        onProgress?.call(done, todo.length);
      }
    }

    const lanes = 4;
    await Future.wait([
      for (var i = 0; i < lanes; i++)
        worker([
          for (var j = i; j < todo.length; j += lanes) todo[j],
        ]),
    ]);
    if (found > 0) {
      await _persist();
      notifyListeners();
    }
    return found;
  }

  String _portalPlanName(Map<String, dynamic> portal) {
    final bundle = portal['bundle'];
    if (bundle is Map) {
      return '${bundle['displayValue'] ?? bundle['name'] ?? ''}'.trim();
    }
    return '${bundle ?? ''}'.trim();
  }

  /// سعر الباقة: سعر خاص محفوظ، وإلا السعر الافتراضي من الإعدادات (35,000 د.ع).
  double planPrice(String plan) {
    double? read(Object? v) {
      final n = v is num ? v.toDouble() : double.tryParse('${v ?? ''}');
      return n != null && n > 0 ? n : null;
    }

    final saved = settings['prices'];
    if (saved is Map) {
      final own = read(saved[plan]);
      if (own != null) return own;
    }
    // أسعار الوكيل الحالية على لوحة المشروع الوطني (تُستخدم إذا ما حُفظ سعر خاص).
    final name = plan.toLowerCase();
    for (final entry in const {
      'pro max': 100000.0,
      'promax': 100000.0,
      'turbo': 65000.0,
      'plus': 45000.0,
      'basic': 35000.0,
    }.entries) {
      if (name.contains(entry.key)) return entry.value;
    }
    return read(settings['defaultPlanPrice']) ?? 35000;
  }

  List<Map<String, dynamic>> _mergePortal(List<Map<String, dynamic>> rows) {
    return rows.map((source) {
      final portal = Map<String, dynamic>.from(source);
      final local = _match(portal);
      if (local != null) {
        _sync(portal, local);
        portal['_legacy'] = Map<String, dynamic>.from(local);
        portal['localPhone'] = _firstText([
          local['phone'],
          local['line'],
          _map(portal['customer'])['phone'],
          _map(portal['customer'])['phoneNumber'],
          _map(portal['customer'])['mobile'],
          portal['phone'],
        ]);
        final savedPrice = local['price'];
        final n = savedPrice is num
            ? savedPrice.toDouble()
            : double.tryParse('${savedPrice ?? ''}') ?? 0;
        portal['localPrice'] = n > 0 ? n : planPrice(_portalPlanName(portal));
      } else {
        portal['localPrice'] = planPrice(_portalPlanName(portal));
        final customer = _map(portal['customer']);
        portal['localPhone'] = _firstText([
          customer['phone'],
          customer['phoneNumber'],
          customer['mobile'],
          customer['mobileNumber'],
          portal['phone'],
          portal['phoneNumber'],
        ]);
      }
      final id = '${_map(portal['self'])['id'] ?? ''}';
      portal['_localDebt'] = debtFor(
        id,
        username: '${portal['username'] ?? ''}',
      );
      return portal;
    }).toList();
  }

  Future<void> addDebt(
    String id,
    double amount, {
    String? username,
    String note = '',
    String? opId,
  }) async {
    if (!amount.isFinite) throw ArgumentError.value(amount, 'amount');
    if (amount <= 0) return;
    await addDebtOp(id, amount,
        username: username, note: note, opId: opId ?? FinanceIds.next());
  }

  // ───────── عمليات الدين المضمونة (لا تتكرر، والمجموع بعد الحفظ الفعلي) ─────────
  final Map<String, Map<String, dynamic>> _debtOps = {};
  late final DebtOpRunner _debtRunner = DebtOpRunner(_debtOps);
  final _debtChargesAwaitingSave = <String>{};

  void _loadDebtOps() {
    _debtOps.clear();
    final raw = settings['debtOps'];
    if (raw is Map) {
      raw.forEach((k, v) {
        if (v is Map) _debtOps['$k'] = Map<String, dynamic>.from(v);
      });
    }
  }

  void _chargeNow(String id, String? username, double amount, String note,
      [Map<String, dynamic> extra = const {}]) {
    final local = _matchConfirmed({'self': {'id': id}, 'username': username ?? ''});
    if (local == null) {
      _logPortal(id, 'charge', amount, note, extra);
    } else {
      _addTransaction(local, 'charge', amount, note, extra);
    }
  }

  void _payNow(String id, String? username, double amount, String note,
      [Map<String, dynamic> extra = const {}]) {
    final local = _matchConfirmed({'self': {'id': id}, 'username': username ?? ''});
    if (local == null) {
      _logPortal(id, 'income', amount, note, extra);
    } else {
      _addTransaction(local, 'income', amount, note, extra);
    }
  }

  /// تسجيل دين مرة واحدة لكل [opId] (إعادة المحاولة بنفس المعرف لا تضيف شيئاً).
  /// تُعيد: الدين السابق، المضاف، والإجمالي بعد الحفظ محسوباً من البيانات المحلية الآن.
  /// ترمي [DebtSaveException] إذا فشل الحفظ (التسجيل في الذاكرة يبقى ولا يتكرر عند الإعادة).
  Future<DebtOpResult> addDebtOp(
    String id,
    double amount, {
    String? username,
    String note = '',
    required String opId,
  }) async {
    if (centralMode) {
      if (!amount.isFinite || amount < 0) {
        throw ArgumentError.value(amount, 'amount');
      }
      final before = debtFor(id, username: username);
      await _viaCentral(
          (o) => o.charge(id, amount, opId: opId, note: note));
      return DebtOpResult(before, amount, debtFor(id, username: username), true);
    }
    if (!amount.isFinite || amount < 0) {
      throw ArgumentError.value(amount, 'amount');
    }
    final old = _financialOperation(opId);
    final current = debtFor(id, username: username);
    if (old != null && old['removed'] == true) {
      return DebtOpResult(current, amount, current, false);
    }
    if (old != null &&
        (old['type'] != 'charge' ||
            old['debtSubject'] != id || _num(old['amount']) != amount)) {
      throw StateError('معرّف الدين مسجّل ببيانات مختلفة');
    }
    if (old != null && !_debtChargesAwaitingSave.contains(opId)) {
      return DebtOpResult(_num(old['previousDebt']), amount, current, false);
    }
    final r = await _debtRunner.run(
      opId: opId,
      amount: amount,
      currentDebt: () => debtFor(id, username: username),
      apply: () {
        // قد يكون سجل العملية المختصر حُذف بعد 300 عملية، بينما القيد نفسه باق.
        if (old != null) return;
        _chargeNow(id, username, amount, note, {
          'opId': opId,
          'debtSubject': id,
          'previousDebt': current,
        });
        _debtChargesAwaitingSave.add(opId);
      },
      persist: _persist,
    );
    notifyListeners();
    if (amount > 0 && _debtChargesAwaitingSave.remove(opId)) {
      onDebtCharge?.call(id, opId, amount);
      logActivity('تسجيل دين',
          '${(username ?? id)} — ${amount.toStringAsFixed(0)} د.ع',
          type: NotifType.finance,
          link: NotifLink(NotifKind.subscriber, id),
          eventKey: 'debt:$opId');
    }
    return r;
  }

  /// استحقاق تفعيل + قبض (اختياري) كعملية واحدة قابلة لإعادة المحاولة بأمان.
  /// [paid] = true: يُسجَّل الاستحقاق ثم القبض، فيبقى دين المشترك كما كان.
  Future<DebtOpResult> recordActivationCharge(
    String id,
    double amount, {
    String? username,
    required String chargeNote,
    String? payNote,
    double? portalCost,
    required bool paid,
    required String opId,
  }) async {
    if (centralMode) {
      final before = debtFor(id, username: username);
      await _viaCentral((o) => o.activation(id, amount,
          opId: opId,
          paid: paid,
          chargeNote: chargeNote,
          payNote: payNote,
          portalCost: portalCost,
          username: username));
      return DebtOpResult(before, paid ? 0 : amount,
          debtFor(id, username: username), true);
    }
    if (!amount.isFinite || amount < 0) {
      throw ArgumentError.value(amount, 'amount');
    }
    if (portalCost != null && (!portalCost.isFinite || portalCost < 0)) {
      throw ArgumentError.value(portalCost, 'portalCost');
    }
    final costId = '$opId|portal-cost';
    final chargeId = '$opId|charge';
    final payId = '$opId|pay';
    if (_statusOf(_intents[opId] ?? const {}) == IntentStatus.dismissed) {
      throw StateError('العملية أُغلقت مسبقاً');
    }
    final recordedRows = _financialOperations({chargeId, payId, costId});
    final chargeEntry = recordedRows[chargeId];
    final previousAmount = chargeEntry?['amount'] ?? _debtOps[chargeId]?['added'];
    if ((previousAmount != null && _num(previousAmount) != amount) ||
        (chargeEntry?['activationSubject'] != null &&
            chargeEntry?['activationSubject'] != id) ||
        (chargeEntry?['activationPaid'] != null &&
            chargeEntry?['activationPaid'] != paid) ||
        (!paid && (recordedRows.containsKey(payId) || _debtRunner.has(payId)))) {
      throw StateError('معرّف التفعيل مسجّل ببيانات مختلفة');
    }
    final previous = (_debtOps[chargeId]?['previous'] as num?)?.toDouble() ??
        (chargeEntry?['activationPreviousDebt'] as num?)?.toDouble() ??
        debtFor(id, username: username);
    bool recorded(String key) =>
        _debtRunner.has(key) ||
        recordedRows.containsKey(key);
    final existingCost = recordedRows[costId];
    if (existingCost != null &&
        existingCost['removed'] != true &&
        portalCost != null &&
        (_num(existingCost['amount']) - portalCost).abs() > 0.000001) {
      throw StateError('تكلفة البوابة المحفوظة تختلف عن العملية');
    }
    final addCost = portalCost != null && portalCost > 0 && !recorded(costId);
    final addCharge = !recorded(chargeId);
    final addPayment = paid && !recorded(payId);
    // تجهّز حركات العملية قبل أي انتظار وتُحفظان مع معرّفاتهما في كتابة واحدة.
    if (addCharge) {
      _chargeNow(id, username, amount, chargeNote, {
        'opId': chargeId,
        'activationSubject': id,
        'activationPaid': paid,
        'activationPreviousDebt': previous,
      });
      _debtOps[chargeId] = {'previous': previous, 'added': amount};
    }
    if (addPayment) {
      _payNow(id, username, amount, payNote ?? chargeNote, {'opId': payId});
      _debtOps[payId] = {'previous': previous + amount, 'added': -amount};
    }
    if (addCost) {
      final subscriber = _matchConfirmed({
        'self': {'id': id},
        'username': username ?? '',
      });
      final confirmedAt = _intents[opId]?['confirmedAt'];
      _addTransaction(subscriber ?? {'id': id, 'username': username},
          'activation_cost', portalCost, chargeNote, {
        'opId': costId,
        'activationOpId': opId,
        'costSource': 'portalQuote',
        if (confirmedAt is String) 'createdAt': confirmedAt,
      });
    }
    try {
      await _persist();
    } catch (e) {
      throw DebtSaveException(opId, e);
    }
    notifyListeners();
    _debtAlertsSoon();
    return DebtOpResult(
        previous, amount, debtFor(id, username: username), addCharge || addPayment || addCost);
  }



  // ───────── نوايا التفعيل المالية (تنجو من إغلاق التطبيق وانقطاع الاتصال) ─────────
  // قبل أي تفعيل مدفوع من المحفظة تُحفظ «نية» بمعرّف العملية. إن نجح التفعيل ثم انقطع الاتصال أو أُغلق
  // التطبيق قبل حفظ الدين، تبقى النية. تقدّم تاريخ الانتهاء وحده ليس دليلاً كافياً (قد يكون تفعيلاً آخر)،
  // لذلك: بدون دليل رسمي (activationProof) تتحول إلى «تحتاج مراجعة» ولا تُسجَّل ولا تُحذف تلقائياً.
  // بدليل مؤكد يُسترجع الدين تلقائياً مرة واحدة (معرّف العملية ثابت) مع إشعار.
  final Map<String, Map<String, dynamic>> _intents = {};
  bool _resolvingIntents = false;

  void _loadIntents() {
    _intents.clear();
    final raw = settings['debtIntents'];
    if (raw is Map) {
      raw.forEach((k, v) {
        if (v is Map) _intents['$k'] = Map<String, dynamic>.from(v);
      });
    }
  }

  String? _statusOf(Map<String, dynamic> it) => it['status'] as String?;

  /// كل النوايا (الأحدث أولاً) مع opId داخل كل عنصر
  List<Map<String, dynamic>> get financialIntents {
    final out = [
      for (final e in _intents.entries) {...e.value, 'opId': e.key}
    ]..sort((a, b) => '${b['at']}'.compareTo('${a['at']}'));
    return out;
  }

  int get pendingDebtIntentCount =>
      _intents.values.where((v) => IntentStatus.isActive(_statusOf(v))).length;
  int get reviewIntentCount =>
      _intents.values.where((v) => _statusOf(v) == IntentStatus.review).length;

  Future<void> beginDebtIntent({
    required String opId,
    required String id,
    required double amount,
    required String chargeNote,
    required bool paid,
    String? payNote,
    double? portalCost,
    String? username,
    String? name,
    DateTime? endBefore,
  }) async {
    if (portalCost != null && (!portalCost.isFinite || portalCost < 0)) {
      throw ArgumentError.value(portalCost, 'portalCost');
    }
    if (id.trim().isEmpty || !amount.isFinite || amount < 0) {
      throw StateError('بيانات التفعيل غير صالحة');
    }
    if (_intents.values.any((intent) =>
        '${intent['id']}' == id && IntentStatus.isActive(_statusOf(intent)))) {
      throw StateError('لهذا الاشتراك عملية معلّقة. راجع مركز العمليات المالية');
    }
    _intents[opId] = {
      'id': id,
      'amount': amount,
      'chargeNote': chargeNote,
      'payNote': payNote,
      if (portalCost != null) 'portalCost': portalCost,
      'paid': paid,
      'username': username ?? '',
      'name': name ?? '',
      'endBefore': endBefore?.toUtc().toIso8601String(),
      'at': DateTime.now().toUtc().toIso8601String(),
      'status': IntentStatus.pending,
    };
    try {
      await _persist();
    } catch (_) {
      _intents.remove(opId);
      rethrow;
    }
  }

  Future<void> confirmDebtIntent(String opId) async {
    final intent = _intents[opId];
    if (intent == null) throw StateError('لا توجد نية تفعيل محفوظة');
    if (_statusOf(intent) == IntentStatus.dismissed) {
      throw StateError('العملية أُغلقت مسبقاً');
    }
    intent['confirmedAt'] = DateTime.now().toUtc().toIso8601String();
    await _persist();
  }

  /// نجح تسجيل الدين من مسار التفعيل نفسه، أو رُفض التفعيل صراحةً: لا حاجة للنية.
  Future<void> finishDebtIntent(String opId) async {
    if (_intents.remove(opId) != null) await _persist();
  }

  void _pruneIntents() {
    final done = _intents.entries
        .where((e) => !IntentStatus.isActive(_statusOf(e.value)))
        .toList()
      ..sort((a, b) => '${a.value['updatedAt'] ?? a.value['at']}'
          .compareTo('${b.value['updatedAt'] ?? b.value['at']}'));
    while (done.length > 100) {
      _intents.remove(done.removeAt(0).key);
    }
  }

  /// يسجّل دين النية (مرة واحدة بمعرّفها) ويعلّمها «مُسترجَعة».
  Future<DebtOpResult> _applyIntent(String opId, String source) async {
    final it = _intents[opId];
    if (it == null) throw StateError('intent not found');
    if (_statusOf(it) == IntentStatus.dismissed) {
      throw StateError('العملية أُغلقت مسبقاً');
    }
    final r = await recordActivationCharge(
      '${it['id']}',
      _num(it['amount']),
      username: '${it['username'] ?? ''}',
      chargeNote: '${it['chargeNote'] ?? 'استحقاق تفعيل'}',
      payNote: it['payNote'] == null ? null : '${it['payNote']}',
      portalCost: it['portalCost'] is num
          ? (it['portalCost'] as num).toDouble()
          : null,
      paid: it['paid'] == true,
      opId: opId,
    );
    it['status'] = IntentStatus.recovered;
    it['source'] = source; // auto | manual
    it['updatedAt'] = DateTime.now().toUtc().toIso8601String();
    it['previous'] = r.previous;
    it['total'] = r.total;
    _pruneIntents();
    await _persist();
    notifyListeners();
    return r;
  }

  /// تأكيد يدوي من المستخدم أن العملية نُفّذت: يسجّل الدين مرة واحدة.
  Future<DebtOpResult> confirmIntentRecord(String opId) =>
      _applyIntent(opId, 'manual');

  /// المستخدم يؤكد أن العملية لم تُنفَّذ، أو سُجّلت بمسار آخر: تُغلق بلا دين.
  Future<void> dismissIntent(String opId, {String reason = 'أُغلقت يدوياً'}) async {
    final it = _intents[opId];
    if (it == null) return;
    it['status'] = IntentStatus.dismissed;
    it['reason'] = reason;
    it['updatedAt'] = DateTime.now().toUtc().toIso8601String();
    _pruneIntents();
    await _persist();
    notifyListeners();
  }

  /// تفعيل خارجي سُجّل لهذا الاشتراك: أي نية نشطة له تُغلق حتى لا يُحتسب الدين مرتين.
  void _dismissIntentsFor(String subId, String reason) {
    var any = false;
    for (final it in _intents.values) {
      if ('${it['id']}' == subId && IntentStatus.isActive(_statusOf(it))) {
        it['status'] = IntentStatus.dismissed;
        it['reason'] = reason;
        it['updatedAt'] = DateTime.now().toUtc().toIso8601String();
        any = true;
      }
    }
    if (any) _pruneIntents();
  }

  /// يفحص النوايا المعلّقة بعد كل مزامنة. يرجع عدد ما استُرجع تلقائياً.
  Future<int> resolveDebtIntents() async {
    if (_resolvingIntents) return 0;
    final active = _intents.entries
        .where((e) => _statusOf(e.value) == null || _statusOf(e.value) == IntentStatus.pending)
        .toList();
    if (active.isEmpty) return 0;
    _resolvingIntents = true;
    var recovered = 0;
    var toReview = 0;
    try {
      active.sort((a, b) => '${a.value['at']}'.compareTo('${b.value['at']}'));
      final autoUsed = <String>{}; // اشتراك واحد: استرجاع تلقائي واحد لكل مزامنة
      for (final e in active) {
        final opId = e.key;
        final it = e.value;
        final id = '${it['id']}';
        final row = subs.where((r) => '${_map(r['self'])['id']}' == id).toList();
        var proof = it['confirmedAt'] != null ? Proof.confirmed : Proof.unknown;
        final prover = activationProof;
        if (proof == Proof.unknown && prover != null) {
          try {
            proof = await prover({...it, 'opId': opId});
          } catch (_) {}
        }
        if (!identical(_intents[opId], it) ||
            !IntentStatus.isActive(_statusOf(it))) {
          continue;
        }
        final d = decideIntent(
          now: DateTime.now(),
          createdAt: DateTime.tryParse('${it['at'] ?? ''}'),
          endBefore: DateTime.tryParse('${it['endBefore'] ?? ''}'),
          portalExpires: row.isEmpty
              ? null
              : DateTime.tryParse('${row.first['expires'] ?? ''}'),
          proof: proof,
        );
        if (d.action == IntentAction.keep) continue;
        final who = '${it['name'] ?? ''}'.trim();
        if (d.action == IntentAction.autoRecover) {
          if (!autoUsed.add(id)) continue;
          try {
            await _applyIntent(opId, 'auto');
            recovered++;
            unawaited(_emit(
              ('fin:$opId').hashCode & 0x7fffffff,
              'استُرجع دين تفعيل تلقائياً',
              '${who.isEmpty ? id : who} — ${_num(it['amount']).toStringAsFixed(0)} د.ع (مؤكَّد برقم العملية)',
              sync: 'sync:portal',
              link: NotifLink(NotifKind.operation, opId),
              type: NotifType.finance,
eventKey: 'auto',
            ));
          } catch (_) {
            // يبقى للمحاولة القادمة (المعرّف ثابت فلا تكرار)
          }
        } else {
          it['status'] = IntentStatus.review;
          it['reason'] = d.reason;
          it['updatedAt'] = DateTime.now().toUtc().toIso8601String();
          toReview++;
          unawaited(_emit(
            ('fin-review:$opId').hashCode & 0x7fffffff,
            'عملية مالية تحتاج مراجعة',
            '${who.isEmpty ? id : who} — افتح «مركز العمليات المالية» لتأكيد تسجيل الدين',
            sync: 'sync:portal',
            link: NotifLink(NotifKind.operation, opId),
            type: NotifType.finance,
eventKey: 'review',
          ));
        }
      }
      if (toReview > 0) {
        await _persist();
        notifyListeners();
      }
    } finally {
      _resolvingIntents = false;
    }
    return recovered;
  }

  /// يحذف بيانات المشترك المحلية وسجل معاملاته (لا يمس اشتراك البوابة).
  Future<void> deleteSubscriberData(String id, {String? username}) async {
    if (centralMode) _notYetCentral('حذف بيانات مشترك');
    final local = _matchConfirmed({
      'self': {'id': id},
      'username': username ?? '',
    });
    if (local != null) {
      final cid = '${local['id'] ?? ''}';
      // لا حذف صامت: تُؤرشف حركات الزبون وسجله بـ deletedOps قبل إزالتها.
      for (final t in transactions.where((t) => '${t['customerId'] ?? ''}' == cid)) {
        _archiveDeleted(Map<String, dynamic>.from(t), 'subscriber_delete');
      }
      _archiveDeleted({
        'id': 'customer:$cid',
        'type': 'customer_record',
        'customerId': cid,
        'customerName': '${local['name'] ?? ''}',
        'portalSubscriptionId': '${local['portalSubscriptionId'] ?? ''}',
        'amount': 0,
      }, 'subscriber_delete');
      localState['customers'] =
          customers.where((c) => '${c['id'] ?? ''}' != cid).toList();
      localState['transactions'] = transactions
          .where((t) => '${t['customerId'] ?? ''}' != cid)
          .toList();
    }
    debts.remove(id);
    _portalBase.remove(id);
    final saved = settings;
    saved['ftthHistory'] = _list(settings['ftthHistory'])
        .where((h) => '${h['subId'] ?? ''}' != id)
        .toList();
    localState['settings'] = saved;
    subs = subs
        .where((x) => '${(x['self'] is Map ? x['self']['id'] : x['id']) ?? ''}' != id)
        .toList();
    await _persist();
    notifyListeners();
  }

  /// يضبط الدين على قيمة محددة ويسجّل الفرق (استحقاق أو إسقاط دين).
  Future<double> setDebt(
    String id,
    double target, {
    String? username,
    String note = '',
    String? opId,
    double? expectedDebt,
  }) async {
    if (centralMode) {
      if (!target.isFinite) throw ArgumentError.value(target, 'target');
      final wanted = target < 0 ? 0.0 : target;
      await _viaCentral((o) => o.adjustDebt(id, wanted,
          opId: opId ?? FinanceIds.next(),
          note: note.trim(),
          expectedDebt: expectedDebt));
      return wanted;
    }
    if (!target.isFinite) throw ArgumentError.value(target, 'target');
    final t = target < 0 ? 0.0 : target;
    final operation = opId ?? FinanceIds.next();
    final old = _financialOperation(operation);
    if (old != null) {
      if (old['removed'] == true) return debtFor(id, username: username);
      if (old['adjustmentSubject'] != id || _num(old['targetDebt']) != t) {
        throw StateError('معرّف التعديل مسجّل ببيانات مختلفة');
      }
      await _persistFinancialOperation(operation);
      notifyListeners();
      return debtFor(id, username: username);
    }
    if (expectedDebt != null &&
        (debtFor(id, username: username) - expectedDebt).abs() > 0.0001) {
      throw StateError('تغيّر الدين بعد عرض المبلغ. افتح التعديل مجدداً');
    }
    final current = _rawDebt(id, username: username);
    final diff = t - current;
    final local = _matchConfirmed({
      'self': {'id': id},
      'username': username ?? '',
    });
    if (diff.abs() > 0.0001) {
      final type = diff > 0 ? 'charge' : 'waiver';
      final n = note.trim().isEmpty ? 'تعديل الدين' : note.trim();
      final fields = {
        'opId': operation,
        'adjustmentSubject': id,
        'targetDebt': t,
      };
      if (local == null) {
        _logPortal(id, type, diff.abs(), n, fields);
      } else {
        _addTransaction(local, type, diff.abs(), n, fields);
      }
    }
    if (local != null) local['debt'] = t;
    await _persistFinancialOperation(operation);
    notifyListeners();
    if (t <= 0.0001) await _clearPromiseIfPaid(id, username);
    return t;
  }

  final Map<String, DateTime> _recentOps = {};
  final _cashReceiptsAwaitingSave = <String>{};

  Map<String, Map<String, dynamic>> _financialOperations(Set<String> ids) {
    final found = <String, Map<String, dynamic>>{};
    final saved = settings;
    // السجل الملغى يبقى دليلاً دائماً على تنفيذ العملية حتى بعد الاسترجاع.
    final deleted = saved['deletedOpIds'];
    if (deleted is List) {
      for (final id in deleted.whereType<String>()) {
        if (ids.contains(id)) found[id] = {'opId': id, 'removed': true};
      }
    }
    for (final source in [
      localState['transactions'],
      saved['ftthHistory'],
      saved['deletedOps'],
    ]) {
      if (source is! List) continue;
      for (final row in source.whereType<Map>()) {
        final id = row['opId'];
        if (id is String && ids.contains(id)) {
          if (source == saved['deletedOps']) {
            found[id] = {...Map<String, dynamic>.from(row), 'removed': true};
          } else {
            found.putIfAbsent(id, () => Map<String, dynamic>.from(row));
          }
        }
      }
    }
    return found;
  }

  Map<String, dynamic>? _financialOperation(String opId) =>
      _financialOperations({opId})[opId];

  Future<void> _persistFinancialOperation(String opId) async {
    try {
      await _persist();
    } catch (e) {
      throw DebtSaveException(opId, e);
    }
  }

  void Function(String subscriberId, String opId, double amount,
      {bool archived})? onCashReceipt;
  void Function(String subscriberId, String opId, double amount)? onDebtCharge;
  void Function(String subscriberId, String opId, bool suspended)? onConfirmedServiceChange;

  Future<void> addPayment(
    String id,
    double amount, {
    String? username,
    String note = '',
    Map<String, dynamic> extra = const {},
    String? opId,
    double? expectedDebt,
  }) async {
    if (centralMode) {
      if (!amount.isFinite) throw ArgumentError.value(amount, 'amount');
      if (amount <= 0) return;
      final archive = extra['archiveCycleId'];
      if (archive != null) {
        return _viaCentral((o) => o.archivedCollection(id, amount,
            opId: opId ?? FinanceIds.next(),
            archiveCycleId: '$archive',
            fundingAccount: extra['fundingAccount'] as String?));
      }
      return _viaCentral((o) => o.payment(id, amount,
          opId: opId ?? FinanceIds.next(),
          note: note,
          expectedDebt: expectedDebt,
          fundingAccount: extra['fundingAccount'] as String?,
          priorDebt: extra['priorDebtPayment'] == true));
    }
    if (!amount.isFinite) throw ArgumentError.value(amount, 'amount');
    if (amount <= 0) return;
    await _recordCashReceipts([(
      opId: opId ?? FinanceIds.next(),
      id: id,
      amount: amount,
      username: username,
      note: note,
      extra: extra,
      expectedDebt: expectedDebt,
    )]);
  }

  /// كل دفعات الاختيار الجماعي تُراجع قبل التسجيل وتُحفظ في كتابة واحدة.
  Future<void> addFullPayments(
    String batchId,
    List<({String id, double amount, String? username})> payments,
  ) async {
    if (centralMode) {
      for (final p in payments) {
        await _centralOps().payment(p.id, p.amount,
            opId: '$batchId|${p.id}',
            note: payments.length == 1 ? 'تسديد' : 'تسديد جماعي',
            expectedDebt: p.amount);
      }
      try {
        await refreshCentral(force: true);
      } catch (_) {}
      return;
    }
    await _recordCashReceipts([
      for (final p in payments)
        (
          opId: '$batchId|${p.id}',
          id: p.id,
          amount: p.amount,
          username: p.username,
          note: payments.length == 1 ? 'تسديد' : 'تسديد جماعي',
          extra: const <String, dynamic>{},
          expectedDebt: p.amount,
        ),
    ]);
  }

  Future<Set<String>> _recordCashReceipts(List<_CashReceipt> receipts) async {
    if (receipts.isEmpty) return {};
    final ids = {for (final p in receipts) p.opId};
    final subjects = {for (final p in receipts) p.id};
    if (ids.contains('') || subjects.contains('') ||
        ids.length != receipts.length || subjects.length != receipts.length) {
      throw StateError('توجد بيانات دفعات ناقصة أو مكررة');
    }
    final existing = _financialOperations(ids);
    final additions = <_CashReceipt>[];
    for (final p in receipts) {
      if (!p.amount.isFinite || p.amount <= 0) {
        throw StateError('المبلغ يجب أن يكون أكبر من صفر');
      }
      final old = existing[p.opId];
      if (old != null) {
        if (old['removed'] == true) continue;
        if (old['type'] != 'income' ||
            old['paymentSubject'] != p.id ||
            old['archiveCycleId'] != p.extra['archiveCycleId'] ||
            old['fundingAccount'] != p.extra['fundingAccount'] ||
            _num(old['amount']) != p.amount) {
          throw StateError('معرّف الدفعة مسجّل ببيانات مختلفة');
        }
        continue;
      }
      final expected = p.expectedDebt;
      if (expected != null &&
          (!expected.isFinite ||
              (debtFor(p.id, username: p.username) - expected).abs() > 0.0001)) {
        throw StateError('تغيّر الدين بعد عرض المبلغ. افتح التسديد مجدداً');
      }
      additions.add(p);
    }
    for (final p in additions) {
      _payNow(p.id, p.username, p.amount, p.note,
          {...p.extra, 'opId': p.opId, 'paymentSubject': p.id});
      _cashReceiptsAwaitingSave.add(p.opId);
    }
    if (!ids.any(_cashReceiptsAwaitingSave.contains)) return {};
    await _persistFinancialOperation(receipts.first.opId);
    final saved = <String>{};
    for (final p in receipts) {
      if (!_cashReceiptsAwaitingSave.remove(p.opId)) continue;
      if (existing[p.opId]?['removed'] == true) continue;
      saved.add(p.opId);
      onCashReceipt?.call(p.id, p.opId, p.amount,
          archived: p.extra['archiveCycleId'] != null);
    }
    notifyListeners();
    _debtAlertsSoon();
    for (final p in receipts) {
      if (saved.contains(p.opId)) await _clearPromiseIfPaid(p.id, p.username);
    }
    return saved;
  }

  /// يلغي وعد التسديد تلقائياً إذا صار الدين صفر.
  Future<void> _clearPromiseIfPaid(String id, String? username) async {
    try {
      if (!debtPromises.containsKey(id)) return;
      if (debtFor(id, username: username) <= 0.0001) {
        await setPromise(id, '', null);
      }
    } catch (_) {}
  }

  Future<void> recordActivation({
    required Map<String, dynamic> subscription,
    required bool onDebt,
    double amount = 0,
    String? receivedFrom,
    String? collectedBy,
  }) async {
    if (!amount.isFinite || amount < 0) {
      throw ArgumentError.value(amount, 'amount');
    }
    final now = DateTime.now();
    final id = '${_map(subscription['self'])['id'] ?? ''}';
    final opKey = 'act|$id|$onDebt|$amount';
    final lastOp = _recentOps[opKey];
    if (lastOp != null && now.difference(lastOp) < const Duration(seconds: 10)) {
      return;
    }
    _recentOps[opKey] = now;
    _recordActivationNow(subscription, onDebt, amount, FinanceIds.next(now),
        receivedFrom: receivedFrom, collectedBy: collectedBy);
    await _persist();
    notifyListeners();
  }

  void _recordActivationNow(
    Map<String, dynamic> subscription,
    bool onDebt,
    double amount,
    String opId, {
    String? receivedFrom,
    String? collectedBy,
  }) {
    final local = _matchConfirmed(subscription);
    final customer = _map(subscription['customer']);
    final now = DateTime.now();
    final id = '${_map(subscription['self'])['id'] ?? ''}';
    final username = '${subscription['username'] ?? ''}';
    final records = _list(localState['transactions']);
    records.add({
      'id': now.microsecondsSinceEpoch.toString(),
      'opId': opId,
      'customerId': '${local?['id'] ?? id}',
      'customerName':
          '${customer['displayValue'] ?? local?['name'] ?? username}',
      'username': username,
      'type': onDebt ? 'activation_debt' : 'activation_paid',
      'amount': amount,
      'date': _date(now),
      'createdAt': now.toUtc().toIso8601String(),
      'description': onDebt ? 'تفعيل بدين' : 'تفعيل واصل',
      'receivedFrom': receivedFrom?.trim().isNotEmpty == true
          ? receivedFrom!.trim()
          : '${customer['displayValue'] ?? local?['name'] ?? username}',
      if (collectedBy?.trim().isNotEmpty == true)
        'collectedBy': collectedBy!.trim(),
    });
    localState['transactions'] = records;
  }

  /// FAT لكل اشتراك (من تفاصيل الجهاز) — يُجلب عند البحث ويُحفظ محلياً.
  Map<String, String> fatCache = {};
  bool fatLoading = false;
  int fatDone = 0;
  int fatTotal = 0;

  String fatFor(String id) {
    final v = fatCache[id] ?? '';
    if (v == '-') return '';
    // قد تكون القيمة المحفوظة نصاً لخريطة: {id: ..., displayValue: FAT1}
    final m = _fatDisplayRe.firstMatch(v);
    return (m != null ? m.group(1)! : v).trim();
  }

  static final RegExp _fatDisplayRe = RegExp(r'displayValue:\s*([^,}]+)');

  Map<String, String> zoneCache = {};

  static String _dv(dynamic raw) => (raw is Map
          ? '${raw['displayValue'] ?? raw['name'] ?? raw['id'] ?? ''}'
          : '${raw ?? ''}')
      .trim();

  /// يبحث بأي مفتاح اسمه فيه zone داخل الخريطة (حتى المتداخلة)
  static String _findZone(dynamic m, [int depth = 0]) {
    if (m is! Map || depth > 3) return '';
    for (final e in m.entries) {
      if ('${e.key}'.toLowerCase().contains('zone')) {
        final v = _dv(e.value);
        if (v.isNotEmpty) return v;
      }
    }
    for (final e in m.entries) {
      if (e.value is Map) {
        final v = _findZone(e.value, depth + 1);
        if (v.isNotEmpty) return v;
      }
    }
    return '';
  }

  String zoneFor(String id) {
    final v = zoneCache[id] ?? '';
    if (v.isNotEmpty && v != '-') return v;
    for (final row in _subRowsOf(id)) {
      final z = _findZone(row);
      if (z.isNotEmpty) return z;
      // رقم الزون ضمن اسم المستخدم: FBG1959F9P4Q ← 1959
      final m = _zoneFromUserRe.firstMatch('${row['username'] ?? ''}');
      if (m != null) return m.group(1)!;
    }
    return '';
  }

  static final RegExp _zoneFromUserRe =
      RegExp(r'(\d{4})(?=F\d)', caseSensitive: false);

  // فهرس صفوف البوابة بالمعرّف (يُعاد عند استبدال قائمة subs): يمنع مسح كل المشتركين لكل صف.
  Object? _subsIdxSrc;
  int _subsIdxLen = -1;
  final Map<String, List<Map<String, dynamic>>> _subsById = {};

  List<Map<String, dynamic>> _subRowsOf(String id) {
    if (!identical(_subsIdxSrc, subs) || _subsIdxLen != subs.length) {
      _subsById.clear();
      for (final row in subs) {
        (_subsById['${_map(row['self'])['id'] ?? ''}'] ??= []).add(row);
      }
      _subsIdxSrc = subs;
      _subsIdxLen = subs.length;
    }
    return _subsById[id] ?? const [];
  }

  /// اسم الفات مع رقم الزون: «1958 FAT1»
  String fatLabel(String id) {
    final f = fatFor(id);
    if (f.isEmpty) return '';
    final z = zoneFor(id);
    return z.isEmpty ? f : '$z $f';
  }

  String _normFat(String v) =>
      v.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

  bool fatMatches(String id, String number) =>
      _normFat(fatFor(id)) == 'fat${int.tryParse(number) ?? number}';

  Future<void> loadFats({bool quiet = false}) async {
    if (fatLoading) return;
    final ids = <String>[
      for (final row in subs)
        if ('${_map(row['self'])['id'] ?? ''}'.isNotEmpty &&
            (!fatCache.containsKey('${_map(row['self'])['id']}') ||
                !zoneCache.containsKey('${_map(row['self'])['id']}')))
          '${_map(row['self'])['id']}'
    ];
    if (ids.isEmpty) return;
    fatLoading = true;
    fatDone = 0;
    fatTotal = ids.length;
    if (!quiet) notifyListeners();
    for (var i = 0; i < ids.length; i += 6) {
      final chunk = ids.sublist(i, i + 6 > ids.length ? ids.length : i + 6);
      await Future.wait(chunk.map((id) async {
        try {
          final d = await api.deviceDetails(id);
          final raw = d['fat'];
          final fat = (raw is Map
                  ? '${raw['displayValue'] ?? ''}'
                  : '${raw ?? ''}')
              .trim();
          fatCache[id] = fat.isEmpty ? '-' : fat;
          rememberDeviceInfoQuiet(id, d);
          final dk = rxDeviceKey(d);
          if (dk.isNotEmpty) deviceKeyCache[id] = dk;
          var z = _findZone(d);
          if (settings['ftthDeviceSample'] == null) {
            final sv = settings;
            sv['ftthDeviceSample'] = jsonEncode(d);
            localState['settings'] = sv;
          }
          zoneCache[id] = z.isEmpty ? '-' : z;
        } catch (_) {}
        fatDone++;
      }));
      if (!quiet) notifyListeners();
    }
    fatLoading = false;
    final saved = settings;
    saved['ftthFatCache'] = fatCache;
    saved['ftthZoneCache'] = zoneCache;
    saved['ftthDeviceKeys'] = deviceKeyCache;
    saved['ftthDeviceInfo'] = {
      for (final e in _deviceInfo.entries) e.key: e.value.toJson()
    };
    localState['settings'] = saved;
    await _persist();
    notifyListeners();
  }

  // ───────── Smart RX Sync: مزامنة الباور لكل المشتركين ─────────

  /// هوية جهاز كل اشتراك (من تفاصيل الجهاز) لربط القراءة بالجهاز الحالي.
  Map<String, String> deviceKeyCache = {};

  /// آخر FAT/FDT/Vendor/Serial معروفة لكل اشتراك (تبقى عند فشل الجلب).
  final Map<String, DeviceInfo> _deviceInfo = {};

  DeviceInfo deviceInfoFor(String id) {
    if (id.isEmpty) return DeviceInfo.empty;
    if (_deviceInfo.isEmpty && settings['ftthDeviceInfo'] is Map) {
      (settings['ftthDeviceInfo'] as Map).forEach((k, v) {
        _deviceInfo['$k'] = DeviceInfo.fromStored(v);
      });
    }
    return _deviceInfo[id] ?? DeviceInfo.empty;
  }

  /// أثناء الحلقة الجماعية: يحدّث الذاكرة فقط (الحفظ يتم مرة واحدة بنهاية loadFats).
  void rememberDeviceInfoQuiet(String id, Map<String, dynamic> device) {
    final fresh = DeviceInfo.fromJson(device);
    if (id.isEmpty || fresh.isEmpty) return;
    _deviceInfo[id] = fresh.mergedOver(deviceInfoFor(id));
  }

  void rememberDeviceInfo(String id, Map<String, dynamic> device) {
    if (id.isEmpty) return;
    final fresh = DeviceInfo.fromJson(device);
    if (fresh.isEmpty) return;
    final merged = fresh.mergedOver(deviceInfoFor(id));
    _deviceInfo[id] = merged;
    final saved = settings;
    saved['ftthDeviceInfo'] = {
      for (final e in _deviceInfo.entries) e.key: e.value.toJson()
    };
    localState['settings'] = saved;
    unawaited(_persist());
  }
  RxSyncQueue? _rxQueue;

  /// أسماء مستخدمي المشتركين الظاهرين الآن (تضبطها شاشة القائمة) لتُجلب قراءاتهم أولاً.
  Set<String> rxVisible = {};
  final Set<String> _rxDirty = {};
  final Map<String, DateTime> _rxTried = {};
  Timer? _rxFlush;

  /// لا نعيد محاولة نفس المشترك (نجحت أو فشلت) قبل هذه المدة: يمنع الطرق المتكرر.
  static const Duration rxRetryCooldown = Duration(minutes: 30);

  RxSyncQueue get rxSync => _rxQueue ??= RxSyncQueue(
        fetch: _rxFetch,
        // لا مزامنة أثناء فحص السرعة (تؤثر على دقته) ولا أثناء عمليات التجديد
        // وللمزامنة الرئيسية/المالية أولوية: RX يتوقف طوال التحديث الأساسي أيضاً
        shouldPause: () =>
            SyncCoordinator.i.diagHeld ||
            FtthApi.changesActive > 0 ||
            loading,
      );

  Timer? _rxResume;

  int _rxSinceSave = 0;

  void _loadRxTried() {
    _rxTried.clear();
    final m = settings['rxTried'];
    if (m is! Map) return;
    final cut = DateTime.now().subtract(const Duration(hours: 48));
    m.forEach((k, v) {
      final t = v is num ? DateTime.fromMillisecondsSinceEpoch(v.toInt()) : null;
      if (t != null && t.isAfter(cut)) _rxTried['$k'] = t;
    });
  }

  /// يحفظ تقدم الطابور (من حُوولوا ومتى) والقراءات ليستأنف من مكان التوقف بعد أي انقطاع/إعادة تشغيل.
  ///
  /// سبب اللاگ سابقاً: كان كل حفظ هنا (كل 25 قراءة) يعيد ترميز وكتابة حالة التطبيق كاملة
  /// (المشتركين والحركات والإعدادات) مع نسخة احتياطية سحابية. هسه القراءات بصف مستقل صغير
  /// بقاعدة البيانات، فالحفظ ما يلمس البيانات المالية ولا يطلق نسخة احتياطية.
  Future<void> _saveRxProgress() async {
    final db = _db;
    if (db == null) return;
    final data = {
      'rxTried': {
        for (final e in _rxTried.entries) e.key: e.value.millisecondsSinceEpoch
      },
      'signalCache': SignalCache.export(),
    };
    try {
      final encoded = jsonEncode(data);
      await db.insert(
          'app_state',
          {
            'id': 'rx',
            'json': encoded,
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace);
    } catch (_) {}
  }

  Timer? _rxSaveSoon;

  /// حفظ مؤجَّل للقراءات (قراءة من صفحة مشترك مثلاً) بلا إعادة كتابة حالة التطبيق.
  void persistRxSoon() {
    _rxSaveSoon?.cancel();
    _rxSaveSoon = Timer(const Duration(seconds: 2), () => unawaited(_saveRxProgress()));
  }

  /// يقرأ صف القراءات المستقل (إن وُجد) فوق النسخة القديمة المحفوظة بالإعدادات.
  Future<void> _loadRxRow() async {
    final db = _db;
    if (db == null) return;
    try {
      final rows =
          await db.query('app_state', where: 'id = ?', whereArgs: ['rx'], limit: 1);
      if (rows.isEmpty) return;
      final d = jsonDecode('${rows.first['json']}');
      if (d is! Map) return;
      if (d['signalCache'] != null) SignalCache.load(d['signalCache']);
      final m = d['rxTried'];
      if (m is Map) {
        final cut = DateTime.now().subtract(const Duration(hours: 48));
        m.forEach((k, v) {
          final t = v is num ? DateTime.fromMillisecondsSinceEpoch(v.toInt()) : null;
          if (t != null && t.isAfter(cut)) _rxTried['$k'] = t;
        });
      }
    } catch (_) {}
  }

  Future<RxFetchOutcome> _rxFetch(RxTarget t) async {
    _rxTried[t.username.trim().toLowerCase()] = DateTime.now();
    if (++_rxSinceSave >= 25) {
      _rxSinceSave = 0;
      unawaited(_saveRxProgress());
    }
    try {
      await api.ontStatus(t.username,
          readAt: DateTime.now(),
          source: 'sync',
          subId: t.subId,
          deviceKey: t.deviceKey,
          persistNow: false);
      _rxDirty.add(t.username);
      _rxFlush ??= Timer(const Duration(milliseconds: 800), () {
        _rxFlush = null;
        _rxFlushNow();
      });
      return RxFetchOutcome.success;
    } on FtthApiException catch (e) {
      // 429/503 = تقييد معدل: نحترم Retry-After إن وُجد
      if (e.status == 429 || e.status == 503) {
        return RxFetchOutcome.rateLimited(e.retryAfter);
      }
      // انتهاء الجلسة/رفض المصادقة: لا فائدة من متابعة الطلبات
      if (e.status == 401 || e.status == 403) return RxFetchOutcome.authFailed;
      return RxFetchOutcome.failed;
    } catch (_) {
      return RxFetchOutcome.failed;
    }
  }

  void _rxFlushNow() {
    if (_rxDirty.isEmpty) return;
    final users = {..._rxDirty};
    _rxDirty.clear();
    rxApplied(users);
  }

  /// وصلت قراءة جديدة: نحدّث الصفوف المتأثرة فقط ثم نُعلم واجهات الإشارة فقط.
  ///
  /// لا نستدعي notifyListeners هنا: ذاك يزيد revision فيعيد بناء الفهرس الذكي لكل المشتركين
  /// ويعيد حساب الديون والإحصائيات ويطلق مزامنة MILANO وكل تبويبات الواجهة — مع كل دفعة قراءات
  /// (كل ~0.8 ثانية أثناء المزامنة). هذا كان السبب الرئيسي للتقطيع.
  int rxRevision = 0;

  /// نبضة خاصة بقراءات الإشارة (قائمة المشتركين تسمعها لتحديث المؤشرات والفلاتر المعتمدة عليها).
  final ValueNotifier<int> rxTick = ValueNotifier<int>(0);
  Set<String> rxChangedUsers = const {};

  void rxApplied(Set<String> users) {
    if (users.isEmpty) return;
    final n = SmartIndex.applySignals(this, users);
    if (n == 0) return;
    rxChangedUsers = {for (final user in users) user.trim().toLowerCase()};
    rxRevision++;
    rxTick.value = rxRevision;
  }

  /// تغيّرت بيانات التطبيق فعلاً (للاختبارات وللاستدعاءات الخارجية الصريحة).
  void markDataChanged() => notifyListeners();

  /// يشغّل جولة مزامنة (آمن لاستدعائه مراراً: جولة واحدة فقط بنفس الوقت).
  Future<RxSyncProgress> syncRx({Set<String>? visible}) async {
    if (visible != null) rxVisible = visible;
    final q = rxSync;
    if (q.running || subs.isEmpty) return q.progress.value;
    SignalCache.prune({for (final r in subs) '${r['username'] ?? ''}'.trim()});
    final now = DateTime.now();
    final cands = <RxCandidate>[];
    for (final row in subs) {
      final u = '${row['username'] ?? ''}'.trim();
      if (u.isEmpty) continue;
      final tried = _rxTried[u.toLowerCase()];
      if (tried != null && now.difference(tried) < rxRetryCooldown) continue;
      final id = '${_map(row['self'])['id'] ?? ''}';
      cands.add(RxCandidate(u, subId: id, deviceKey: deviceKeyCache[id] ?? ''));
    }
    final targets = RxSyncPlanner.plan(cands,
        visible: rxVisible,
        now: now,
        lastTried: (u) => _rxTried[u.trim().toLowerCase()]);
    if (targets.isEmpty) return q.progress.value;
    // ميزانية زمنية متكيفة: أقصر لما الخادم يضغط (penalty عالي) وأقصر لعدد مشتركين قليل
    final base = subs.length > 400 ? 90 : 60;
    final budget = Duration(seconds: q.penalty >= 4 ? base ~/ 2 : base);
    final res = await q.run(targets, budget: budget);
    _rxFlushNow();
    _rxResume?.cancel();
    if (res.budgetStopped) {
      // نكمل لاحقاً من نفس المكان (المُحاوَلون محفوظون بـ _rxTried فلا يتكرر أحد ولا يُجوَّع أحد)
      _rxResume = Timer(const Duration(seconds: 20), () => unawaited(syncRx()));
    }
    await _saveRxProgress();
    notifyListeners();
    return res;
  }

  void cancelRxSync() => _rxQueue?.cancel();

  /// تدهور/تحسن مؤكد بالإشارة: إشعار واحد لكل حلقة، والرابط يفتح المشترك المعني.
  /// فترة تهدئة لتنبيهات اتجاه الإشارة لكل مشترك (تمنع سيل الإشعارات عند التذبذب).
  final Map<String, DateTime> _rxTrendLast = {};
  static const Duration rxTrendCooldown = Duration(hours: 6);

  void _onRxTrend(TrendEvent e) {
    if (!deferredChecksEnabled) return;
    final cdKey = '${e.username}|${e.kind.name}';
    final last = _rxTrendLast[cdKey];
    final nowT = DateTime.now();
    if (last != null && nowT.difference(last) < rxTrendCooldown) return;
    _rxTrendLast[cdKey] = nowT;
    for (final row in subs) {
      if ('${row['username'] ?? ''}'.trim().toLowerCase() != e.username) {
        continue;
      }
      final id = '${_map(row['self'])['id'] ?? ''}';
      if (id.isEmpty) return;
      final name =
          '${_map(row['customer'])['displayValue'] ?? row['username'] ?? ''}';
      String f(double v) => v.toStringAsFixed(1);
      final bad = e.kind == TrendEventKind.degraded;
      final title = bad ? 'تدهور بإشارة $name' : 'تحسّنت إشارة $name';
      final body = bad
          ? 'الباور نزل من ${f(e.baseline)} إلى ${f(e.current)} dBm '
              '(${f(e.deltaDb.abs())} dB). سبب النزول غير معروف من البيانات الحالية.'
          : 'رجع الباور قريب من وضعه السابق (${f(e.current)} dBm).';
      final key = 'rx:${e.kind.name}:${e.since.millisecondsSinceEpoch}';
      // حالة الاتجاه تُحفظ فوراً مع الإشعار: لا تكرار بعد إعادة التشغيل لو انقتل التطبيق
      unawaited(_saveRxProgress());
      unawaited(_emit(
        key.hashCode & 0x7fffffff,
        title,
        body,
        sync: 'sync:portal',
        link: NotifLink(NotifKind.subscriber, id),
        type: NotifType.weakSignal,
        eventKey: key,
        dedupe: true,
      ));
      return;
    }
  }


  Future<void> setSetting(String key, Object? value) async {
    if (centralMode && !isDeviceKey(key)) {
      return _viaCentral((o) => o.setSharedSetting(key, value,
          opId: 'set-$key-${DateTime.now().millisecondsSinceEpoch}'));
    }
    final savedSettings = settings;
    savedSettings[key] = value;
    localState['settings'] = savedSettings;
    await _persist();
    notifyListeners();
  }

  /// عداد تسديد الديون: يبدأ من 0 ويمشي كلما سُدّد دين حتى يصفّر الدين كله.
  /// الأساس = أعلى مجموع دين بالدورة الحالية (يرتفع إذا انضاف دين جديد)،
  /// وبعد التصفير الكامل تبدأ دورة جديدة عند أول دين جديد.
  /// يرجع (الأساس، المسدَّد، النسبة 0..1).
  ({double base, double paid, double frac}) debtRing(double cur) {
    final st = settings;
    var base = st['debtRingBase'] is num ? (st['debtRingBase'] as num).toDouble() : 0.0;
    var done = st['debtRingDone'] == true;
    var changed = false;
    if (cur <= 0.5) {
      if (!done && base > 0) {
        done = true;
        changed = true;
      }
      if (changed) _saveRingQuiet(base, done);
      return (base: base, paid: base, frac: base > 0 ? 1.0 : 0.0);
    }
    if (done || base <= 0 || cur > base) {
      base = cur;
      done = false;
      changed = true;
    }
    if (changed) _saveRingQuiet(base, done);
    final paid = (base - cur).clamp(0.0, base);
    return (base: base, paid: paid, frac: (paid / base).clamp(0.0, 1.0));
  }

  void _saveRingQuiet(double base, bool done) {
    final st = settings;
    st['debtRingBase'] = base;
    st['debtRingDone'] = done;
    localState['settings'] = st;
    unawaited(_persist());
  }

  /// وعود التسديد: id → {d: yyyy-MM-dd, n: الاسم}
  Map<String, dynamic> get debtPromises {
    final v = settings['debtPromises'];
    return v is Map ? Map<String, dynamic>.from(v) : {};
  }

  DateTime? promiseFor(String id) => promiseIn(debtPromises, id);

  /// نفس promiseFor على خريطة جاهزة (تُقرأ مرة واحدة بالحلقات الكبيرة).
  static DateTime? promiseIn(Map<String, dynamic> promises, String id) {
    final v = promises[id];
    if (v is Map) return DateTime.tryParse('${v['d']}');
    return null;
  }

  Future<void> setPromise(String id, String name, DateTime? day) async {
    if (centralMode) {
      final text = day == null
          ? null
          : '${day.year}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';
      return _viaCentral((o) => o.setPromise(id, text, name,
          opId: 'promise-$id-${text ?? 'none'}-${DateTime.now().millisecondsSinceEpoch}'));
    }
    final m = debtPromises;
    if (day == null) {
      m.remove(id);
    } else {
      m[id] = {
        'd':
            '${day.year}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}',
        'n': name
      };
    }
    await setSetting('debtPromises', m);
    unawaited(_scheduleDebtPromises());
  }

  final Debouncer _debtAlerts = Debouncer(const Duration(seconds: 3));

  /// أي تغيير بالديون (دين جديد أو تسديد) يعيد جدولة تنبيهات الديون بعد لحظة.
  void _debtAlertsSoon() {
    _debtAlerts.run(() {
      if (!deferredChecksEnabled || settings['notifyExpiry'] == false) return;
      unawaited(_scheduleDebtOverdue());
      unawaited(_scheduleDebtPromises());
    });
  }

  Future<void> _scheduleDebtOverdue() async {
    try {
      final n = NotificationPlan.overdueDays(settings['debtOverdueDays']);
      final list = NotificationPlan.debtOverdue(
        customers: customers,
        transactions: transactions,
        debtOf: debtForCustomer,
        days: n,
      );
      await NotificationService.i.scheduleDebtOverdue(list, n);
    } catch (_) {}
  }

  Future<void> _scheduleDebtPromises() async {
    try {
      await NotificationService.i
          .scheduleDebtPromises(NotificationPlan.promises(debtPromises));
    } catch (_) {}
  }

  bool subscriptionSuspended(String subscriptionId) =>
      suspendedIdSet().contains(subscriptionId);

  /// كل المعلّقين مرة واحدة (للحلقات الكبيرة: بدل نسخ الإعدادات كاملةً لكل مشترك).
  Set<String> suspendedIdSet() {
    final stored = localState['settings'] is Map
        ? (localState['settings'] as Map)['suspendedSubscriptionIds']
        : null;
    if (stored is List) return {for (final v in stored) '$v'};
    if (stored is Map) {
      return {
        for (final e in stored.entries)
          if (e.value == true) '${e.key}'
      };
    }
    return const <String>{};
  }

  /// [logName] يُمرَّر فقط عند إجراء المستخدم نفسه (تعليق/استئناف يدوي مؤكَّد من البوابة):
  /// يسجَّل حدث صامت بمركز الإشعارات إذا تغيّرت الحالة فعلاً. المزامنة العادية لا تمرّره.
  Future<void> setSubscriptionSuspended(
    String subscriptionId,
    bool suspended, {
    String? logName,
    String? confirmedOperationId,
  }) async {
    final was = subscriptionSuspended(subscriptionId);
    final stored = settings['suspendedSubscriptionIds'];
    final ids = stored is List
        ? stored.map((value) => '$value').toSet()
        : stored is Map
            ? stored.entries
                .where((entry) => entry.value == true)
                .map((entry) => '${entry.key}')
                .toSet()
            : <String>{};
    if (suspended) {
      ids.add(subscriptionId);
    } else {
      ids.remove(subscriptionId);
    }
    await setSetting('suspendedSubscriptionIds', ids.toList()..sort());
    final given = logName;
    if (given != null && was != suspended) {
      if (confirmedOperationId != null) {
        onConfirmedServiceChange?.call(subscriptionId, confirmedOperationId, suspended);
      }
      var who = given;
      if (who.isEmpty) {
        for (final row in subs) {
          if ('${_map(row['self'])['id'] ?? ''}' == subscriptionId) {
            who = '${_map(row['customer'])['displayValue'] ?? ''}';
            break;
          }
        }
      }
      logActivity(
          suspended ? 'تم تعليق اشتراك' : 'تم استئناف اشتراك',
          who.isEmpty
              ? 'تأكدنا من الحالة من البوابة.'
              : '$who — تأكدنا من الحالة من البوابة.',
          type: NotifType.suspended,
          link: NotifLink(NotifKind.subscriber, subscriptionId),
          eventKey:
              'susp:$subscriptionId:${suspended ? 1 : 0}:${DateTime.now().millisecondsSinceEpoch ~/ 60000}');
      // نفس العملية مؤكدة من البوابة: نحدّث لقطة الأساس حتى ما يطلع إشعار ثاني «رجعوا شغّالين»
      // لنفس الاستئناف عند المزامنة التالية (العمليات المستقلة تبقى تُكتشف عادي).
      final snap = settings['notifSnapshot'];
      if (snap is Map && snap[subscriptionId] is Map) {
        final next = Map<String, dynamic>.from(snap);
        next[subscriptionId] = {
          ...Map<String, dynamic>.from(snap[subscriptionId] as Map),
          's': suspended,
        };
        await setSetting('notifSnapshot', next);
      }
    }
  }

  /// معرّفات المحذوف المعتمد تُحفظ دائماً
  /// حتى لا تعود الحركة المحذوفة من نسخة قديمة عند المزامنة/الاستيراد.
  static void _addDeletedIds(
      Map<String, dynamic> saved, Iterable<Map<String, dynamic>> removed) {
    final ids = <String>{
      for (final x in (saved['deletedOpIds'] is List ? saved['deletedOpIds'] as List : const []))
        '$x'
    };
    for (final r in removed) {
      final id = '${r['id'] ?? ''}'.trim();
      final op = '${r['opId'] ?? ''}'.trim();
      if (id.isNotEmpty) ids.add(id);
      if (op.isNotEmpty) ids.add(op);
    }
    saved['deletedOpIds'] = ids.toList();
  }

  /// يؤرشف سجلاً محذوفاً (مصروف/راجع) بنفس آلية deletedOps ويثبّت معرّفه.
  void _archiveDeleted(Map<String, dynamic> record, String source) {
    final saved = settings;
    final log = _list(saved['deletedOps'])
      ..add({
        ...record,
        'source': source,
        'deletedAt': DateTime.now().toUtc().toIso8601String()
      });
    saved['deletedOps'] = log;
    _addDeletedIds(saved, [record]);
    localState['settings'] = saved;
  }

  /// سجل حركات المشتركين المرتبطين بالبوابة فقط (لا يوجد لهم عميل محلي).
  List<Map<String, dynamic>> portalHistory(String id) => _list(
          settings['ftthHistory'])
      .where((e) => '${e['subId']}' == id)
      .toList();

  /// يحذف حركة مالية من السجل (من حركات العميل المحلي أو من سجل البوابة) والأرصدة تُحسب من السجل،
  /// فيتحدّث الدين والدخل والقوائم تلقائياً. تفعيل بدين مع إضافة الدين المقترنة به (نفس العميل والمبلغ
  /// وبفارق دقيقتين) يُحذفان معاً. المحذوف يُحفظ بأرشيف داخلي (deletedOps) ولا يضيع.
  /// يُعيد عدد السجلات المحذوفة (0 = لم تُوجد).
  Future<int> deleteOperation({required bool portal, required String id}) async {
    if (centralMode) {
      if (id.trim().isEmpty) return 0;
      final source = portal ? 'portal' : 'local';
      final tx = portal
          ? _list(settings['ftthHistory'])
          : _list(localState['transactions']);
      final row = tx.where((e) => '${e['id']}' == id).firstOrNull;
      if (row == null) return 0;
      final type = '${row['type']}';
      final target = 'id:$source:$id';
      await _viaCentral((o) => type == 'expense' ||
              type == 'portal_funding' ||
              type == 'rebate'
          ? o.removeEntry(target, 'حذف من التطبيق', opId: 'del-$source-$id')
          : o.reverse(target, 'حذف من التطبيق', opId: 'del-$source-$id'));
      return 1;
    }
    if (id.trim().isEmpty) return 0;
    final removed = <Map<String, dynamic>>[];
    DateTime? at(Map e) =>
        DateTime.tryParse('${e['createdAt'] ?? e['date'] ?? ''}');
    if (portal) {
      final hist = _list(settings['ftthHistory']);
      final i = hist.indexWhere((e) => '${e['id']}' == id);
      if (i < 0) return 0;
      removed.add({...hist.removeAt(i), 'source': 'portal'});
      final saved = settings;
      saved['ftthHistory'] = hist;
      localState['settings'] = saved;
      final sub = '${removed.first['subId'] ?? ''}';
      if (sub.isNotEmpty && !sub.startsWith('local:')) {
        _ensureIndex();
        debts[sub] = _portalDebt(sub);
      }
    } else {
      final tx = _list(localState['transactions']);
      final i = tx.indexWhere((e) => '${e['id']}' == id);
      if (i < 0) return 0;
      final first = tx[i];
      final type = '${first['type']}';
      if (type == 'expense' || type == 'portal_funding') {
        return await deleteExpense(first) ? 1 : 0;
      }
      tx.removeAt(i);
      removed.add({...first, 'source': 'local'});
      final partnerType = type == 'activation_debt'
          ? 'charge'
          : type == 'charge'
              ? 'activation_debt'
              : null;
      if (partnerType != null) {
        final t0 = at(first);
        var best = -1;
        Duration? bestGap;
        for (var k = 0; k < tx.length; k++) {
          final e = tx[k];
          if ('${e['type']}' != partnerType ||
              '${e['customerId']}' != '${first['customerId']}' ||
              _num(e['amount']) != _num(first['amount'])) {
            continue;
          }
          final t1 = at(e);
          if (t0 == null || t1 == null) continue;
          final gap = t0.difference(t1).abs();
          if (gap <= const Duration(minutes: 2) &&
              (bestGap == null || gap < bestGap)) {
            best = k;
            bestGap = gap;
          }
        }
        if (best >= 0) removed.add({...tx.removeAt(best), 'source': 'local'});
      }
      localState['transactions'] = tx;
    }
    final saved = settings;
    final log = _list(saved['deletedOps'])
      ..addAll([
        for (final e in removed)
          {...e, 'deletedAt': DateTime.now().toUtc().toIso8601String()}
      ]);
    saved['deletedOps'] = log;
    _addDeletedIds(saved, removed);
    localState['settings'] = saved;
    await _persist();
    notifyListeners();
    _debtAlertsSoon();
    return removed.length;
  }

  /// حركات كُتبت بالخطأ بمخزن البوابة تحت معرّف عميل محلي 'local:<id>' (خلل قديم) ولا تخص أي اشتراك بوابة.
  /// لا تؤثر على ديون المشتركين المعروضة. تُعرض بمركز العمليات المالية ويمكن نقلها للأرشيف.
  List<Map<String, dynamic>> get orphanPortalEntries => _list(
          settings['ftthHistory'])
      .where((e) => '${e['subId'] ?? ''}'.startsWith('local:'))
      .toList();

  /// ينقل الحركات اليتيمة إلى أرشيف داخل الإعدادات (لا حذف نهائي: تبقى قابلة للمراجعة).
  Future<int> archiveOrphanPortalEntries() async {
    if (centralMode) _notYetCentral('أرشفة الحركات اليتيمة');
    final hist = _list(settings['ftthHistory']);
    final orphan = hist
        .where((e) => '${e['subId'] ?? ''}'.startsWith('local:'))
        .toList();
    if (orphan.isEmpty) return 0;
    final stamp = DateTime.now().toUtc().toIso8601String();
    final saved = settings;
    final arch = _list(saved['archivedOrphanHistory'])
      ..addAll([for (final e in orphan) {...e, 'archivedAt': stamp}]);
    saved['archivedOrphanHistory'] = arch;
    saved['ftthHistory'] = [
      for (final e in hist)
        if (!'${e['subId'] ?? ''}'.startsWith('local:')) e
    ];
    localState['settings'] = saved;
    await _persist();
    notifyListeners();
    return orphan.length;
  }

  void _logPortal(String id, String type, double amount, String note,
      [Map<String, dynamic> extra = const {}]) {
    final now = DateTime.now();
    _migrateLedger(); // يثبّت قاعدة الرصيد القديم قبل أول حركة جديدة
    final list = _list(settings['ftthHistory']);
    final entry = <String, dynamic>{
      'id': now.microsecondsSinceEpoch.toString(),
      'opId': FinanceIds.next(now),
      'subId': id,
      'type': type,
      'amount': amount,
      'remaining': 0.0,
      'date': _date(now),
      'createdAt': now.toUtc().toIso8601String(),
      'description': note,
      ...extra,
    };
    list.add(entry);
    final saved = settings;
    saved['ftthHistory'] = list;
    localState['settings'] = saved;
    // الرصيد المتبقي بعد الحركة من السجل نفسه، وdebts[id] مرآة فقط
    final bal = _portalDebt(id);
    entry['remaining'] = bal;
    debts[id] = bal;
  }

  void _addTransaction(
    Map<String, dynamic> customer,
    String type,
    double amount,
    String note, [
    Map<String, dynamic> extra = const {},
  ]) {
    _debtAlertsSoon();
    _migrateLedger(); // يثبّت تسوية العميل القديمة قبل أول حركة جديدة
    final now = DateTime.now();
    final records = _list(localState['transactions']);
    records.add({
      'id': now.microsecondsSinceEpoch.toString(),
      'opId': FinanceIds.next(now),
      'customerId': '${customer['id'] ?? ''}',
      'username': '${customer['username'] ?? ''}',
      'type': type,
      'amount': amount,
      'date': _date(now),
      'createdAt': now.toUtc().toIso8601String(),
      'description': note,
      ...extra,
    });
    localState['transactions'] = records;
  }

  /// يوزر الحركة: المحفوظ فيها، وإلا من العميل المحلي أو اشتراك البوابة (بالرقم ثم الاسم)
  String usernameForTx(Map<String, dynamic> t) {
    final own = '${t['username'] ?? ''}'.trim();
    if (own.isNotEmpty && own != 'null') return own;
    final cid = '${t['customerId'] ?? ''}';
    Map<String, dynamic>? local;
    for (final c in customers) {
      if ('${c['id']}' == cid) local = c;
    }
    final lu = '${local?['username'] ?? ''}'.trim();
    if (lu.isNotEmpty) return lu;
    final pid = '${local?['portalSubscriptionId'] ?? cid}';
    for (final row in subs) {
      if ('${_map(row['self'])['id'] ?? ''}' == pid) {
        return '${row['username'] ?? ''}'.trim();
      }
    }
    final name = _key(local?['name'] ?? t['customerName']);
    if (name.isNotEmpty) {
      final hit = subs
          .where((r) => _key(_map(r['customer'])['displayValue']) == name)
          .toList();
      if (hit.length == 1) return '${hit.first['username'] ?? ''}'.trim();
    }
    return '';
  }

  String _financeWallStamp(DateTime wall) => DateTime.utc(
      wall.year, wall.month, wall.day, wall.hour, wall.minute, wall.second,
    ).toIso8601String().replaceFirst('Z', '');

  Future<void> addExpense({
    required String category,
    required double amount,
    String note = '',
    FinanceAccount fundingAccount = FinanceAccount.cash,
    String? opId,
    DateTime? recordedDay,
    DateTime? recordedWall,
  }) async {
    if (centralMode) {
      if (!amount.isFinite) throw ArgumentError.value(amount, 'amount');
      if (amount <= 0) return;
      return _viaCentral((o) => o.expense(category, amount,
          opId: opId ?? FinanceIds.next(),
          note: note.trim(),
          fundingAccount: fundingAccount.name,
          recordedWall: recordedWall ??
              (recordedDay == null ? null : BaghdadTime.startOfDay(recordedDay))));
    }
    if (!amount.isFinite) throw ArgumentError.value(amount, 'amount');
    if (amount <= 0) return;
    final now = DateTime.now();
    final key = opId ?? FinanceIds.next(now);
    assert(recordedDay == null || recordedWall == null);
    final record = _normalizeTransaction({
      'id': now.microsecondsSinceEpoch.toString(),
      'opId': key,
      'customerId': '',
      'type': 'expense',
      'category': category,
      'amount': amount,
      'date': recordedWall != null ? BaghdadTime.dayKey(recordedWall) : recordedDay == null ? _date(now) : BaghdadTime.dayKey(recordedDay),
      'createdAt': recordedWall != null ? _financeWallStamp(recordedWall) : recordedDay == null ? now.toUtc().toIso8601String() : '${BaghdadTime.dayKey(recordedDay)}T00:00:00',
      'description': note.trim(),
      if (category == portalFundingCategory) 'fundingAccount': fundingAccount.name,
    });
    final previous = _financialOperation(key);
    if (previous == null) {
      localState['transactions'] = [...transactions, record];
    } else if (previous['type'] != record['type'] ||
        previous['category'] != record['category'] ||
        previous['amount'] != record['amount'] ||
        previous['description'] != record['description'] ||
        previous['fundingAccount'] != record['fundingAccount'] ||
        (recordedWall != null && previous['createdAt'] != record['createdAt'])) {
      throw StateError('تختلف هذه الحركة عن الحركة المحفوظة بالمعرّف نفسه');
    }
    await _persistFinancialOperation(key);
    notifyListeners();
  }

  Future<bool> deleteExpense(Map<String, dynamic> expense) async {
    if (centralMode) {
      final id = '${expense['id'] ?? ''}'.trim();
      if (id.isEmpty) _notYetCentral('إلغاء حركة بلا معرّف');
      await _viaCentral((o) => o.removeEntry(
          'id:local:$id', 'إلغاء من التطبيق',
          opId: 'rm-$id'));
      return true;
    }
    final records = _list(localState['transactions']);
    final id = '${expense['id'] ?? ''}'.trim();
    final index = records.indexWhere((record) {
      final kind = finKindForTransaction(_normalizeTransaction(record));
      if (kind != FinKind.expense && kind != FinKind.portalFunding) return false;
      if (id.isNotEmpty) return '${record['id'] ?? ''}' == id;
      return '${record['category'] ?? ''}' == '${expense['category'] ?? ''}' &&
          _txKey(record) == _txKey(expense);
    });
    if (index < 0) return false;

    final removed = records.removeAt(index);
    localState['transactions'] = records;
    final prevOps = List<dynamic>.from(
        settings['deletedOps'] is List ? settings['deletedOps'] as List : const []);
    final prevIds = List<dynamic>.from(
        settings['deletedOpIds'] is List ? settings['deletedOpIds'] as List : const []);
    _archiveDeleted(removed, 'local');
    try {
      await _persist();
    } catch (_) {
      records.insert(index, removed);
      localState['transactions'] = records;
      final back = settings;
      back['deletedOps'] = prevOps;
      back['deletedOpIds'] = prevIds;
      localState['settings'] = back;
      rethrow;
    }
    notifyListeners();
    return true;
  }

  Future<int> importLocalCustomers(
    List<Map<String, dynamic>> imported,
  ) async {
    if (centralMode) {
      throw StateError(
          'غير متاح بعد اعتماد الوضع المركزي: بيانات الجهاز القديمة محفوظة للقراءة فقط، والاستيراد يتم إلى السيرفر.');
    }
    if (imported.isEmpty) return 0;
    final existing = customers;
    final existingKeys = existing.map(_customerKey).toSet();
    var added = 0;
    for (final source in imported) {
      final customer = Map<String, dynamic>.from(source);
      customer.putIfAbsent(
        'id',
        () => DateTime.now().microsecondsSinceEpoch.toString(),
      );
      final key = _customerKey(customer);
      if (existingKeys.add(key)) {
        existing.add(customer);
        added++;
      }
    }
    localState['customers'] = existing;
    await _persist();
    notifyListeners();
    return added;
  }

  Future<bool> restore() => api.restoreSession();

  Future<void> logout() async {
    await api.logout();
    _gate.invalidate();
    _portalSig = '';
    try {
      await _db?.delete('app_state', where: 'id = ?', whereArgs: ['portal']);
    } catch (_) {}
    subs = [];
    balance = null;
    partnerId = null;
    notifyListeners();
  }

  Future<void> refreshBadge() => _updateAppBadge();

  /// عدد من يحتاج انتباهك: منتهٍ أو ينتهي خلال يوم + تفعيلات خارجية بانتظار المراجعة.
  Future<void> _updateAppBadge() async {
    try {
      if (settings['appBadge'] == false) {
        await NotificationService.i.setBadge(0);
        return;
      }
      var n = pendingExternal.length;
      for (final row in subs) {
        final s = Subscriber.fromPortal(row, suspended: false, debt: 0);
        if (s.name.isEmpty) continue;
        if (s.status == SubStatus.expired || s.daysLeft <= 1) n++;
      }
      await NotificationService.i.setBadge(n);
    } catch (_) {}
  }

  Future<void> _scheduleExpiryAlerts() async {
    unawaited(_updateAppBadge());
    try {
      if (settings['notifyExpiry'] == false) {
        await NotificationService.i.cancelAll();
        return;
      }
      final list = <({String name, DateTime end})>[];
      for (final row in subs) {
        final s = Subscriber.fromPortal(row, suspended: false, debt: 0);
        if (s.name.isNotEmpty) list.add((name: s.name, end: s.end));
      }
      await NotificationService.i.scheduleExpiry(list);
      await NotificationService.i
          .scheduleDigest(list.map((e) => e.end).toList());
      await NotificationService.i.scheduleRebateReminder();
      await _scheduleDebtPromises();
      await _scheduleDebtOverdue();
    } catch (_) {}
  }

  final Set<String> _fatAlerted = {};

  /// إذا انقطع عدد من المشتركين (الحد من الإعدادات) على نفس الفات بين تحديثين → إشعار.
  Future<void>? _fatFlight;
  DateTime? _fatAt;
  Future<void> _checkFatOutages({bool force = false}) {
    final f = _fatFlight;
    if (f != null) return f;
    final at = _fatAt;
    if (!force &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 10)) {
      return Future.value();
    }
    _fatFlight = _checkFatOutagesImpl().whenComplete(() {
      _fatAt = DateTime.now();
      _fatFlight = null;
    });
    return _fatFlight!;
  }

  Future<void> syncFats({bool force = false}) => _checkFatOutages(force: force);

  Future<void> _checkFatOutagesImpl() async {
    try {
      if (settings['fatAlertEnabled'] == false) return;
      final t = settings['fatAlertThreshold'];
      final threshold = t is num ? t.toInt().clamp(2, 50) : 3;
      await loadFats(quiet: true);
      final prev = _list(settings['ftthOnlineSnapshot'])
          .map((e) => '${e['id']}')
          .toSet();
      final now = <Map<String, dynamic>>[];
      final offCount = <String, int>{};
      final newlyOff = <String, List<String>>{};
      final newlyOffIds = <String, List<String>>{};
      for (final row in subs) {
        if (row['status'] != 'Active') continue;
        final id = '${_map(row['self'])['id'] ?? ''}';
        if (id.isEmpty) continue;
        final online =
            row['hasActiveSession'] == true && !subscriptionSuspended(id);
        if (online) {
          now.add({'id': id});
          continue;
        }
        final fat = fatLabel(id);
        if (fat.isEmpty) continue;
        offCount[fat] = (offCount[fat] ?? 0) + 1;
        if (prev.contains(id)) {
          final name = '${_map(row['customer'])['displayValue'] ?? row['username'] ?? ''}';
          (newlyOff[fat] ??= []).add(name);
          (newlyOffIds[fat] ??= []).add(id);
        }
      }
      for (final fat in offCount.keys) {
        final fresh = newlyOff[fat] ?? const <String>[];
        if (fresh.length >= threshold && !_fatAlerted.contains(fat)) {
          _fatAlerted.add(fat);
          final names = fresh.take(3).join('، ');
          await _emit(
            fat.hashCode & 0x7fffffff,
            'احتمال عطل بالفات $fat',
            'انقطع ${fresh.length} مشتركين بنفس الوقت: $names'
                '${fresh.length > 3 ? ' …' : ''}',
            sync: 'sync:fats',
            // إشعار مجمّع: يفتح قائمة المشتركين المعنيين فقط
            link: NotifLink(NotifKind.group, 'fat:$fat',
                refs: newlyOffIds[fat] ?? const []),
            type: NotifType.fat,
eventKey: DateTime.now().toIso8601String().substring(0, 13),
          );
        } else if (offCount[fat]! < threshold) {
          _fatAlerted.remove(fat);
        }
      }
      final saved = settings;
      saved['ftthOnlineSnapshot'] = now;
      localState['settings'] = saved;
      await _persist();
    } catch (_) {}
  }

  /// تُستدعى من التحديث الخلفي في iOS: تحدّث البيانات وتفحص عطل الفات.
  /// إشعار عند تحديث تذكرة صيانة (تعليق جديد من الشركة أو تغيّر الحالة)
  Future<void>? _ticketFlight;
  DateTime? _ticketAt;
  Future<void> _checkTickets({bool force = false}) {
    final f = _ticketFlight;
    if (f != null) return f;
    final at = _ticketAt;
    if (!force &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 3)) {
      return Future.value();
    }
    _ticketFlight = _checkTicketsImpl().whenComplete(() {
      _ticketAt = DateTime.now();
      _ticketFlight = null;
    });
    return _ticketFlight!;
  }

  Future<void> syncTickets({bool force = false}) =>
      _checkTickets(force: force);

  Future<void> _checkTicketsImpl() async {
    try {
      final prevRaw = _map(settings['ticketSnapshot']);
      final first = prevRaw.isEmpty;
      final next = <String, dynamic>{};
      for (var tab = 0; tab < 3; tab++) {
        final r = await api.tickets(tab: tab, pageSize: 12);
        for (final raw in r.items) {
          final t = raw['model'] is Map ? _map(raw['model']) : raw;
          final id = '${_map(t['self'])['id'] ?? t['id'] ?? ''}';
          if (id.isEmpty || next.containsKey(id)) continue;
          final status = '${t['status'] ?? ''}';
          final upd = '${t['updatedAt'] ?? ''}';
          next[id] = {'s': status, 'u': upd};
          final old = _map(prevRaw[id]);
          if (first || old.isEmpty && false) continue;
          if (old.isNotEmpty && old['u'] == upd && old['s'] == status) continue;
          final who = '${_map(t['customer'])['displayValue'] ?? ''}';
          final title = '${_map(t['self'])['displayValue'] ?? 'تذكرة صيانة'}';
          final closed = status.toLowerCase() == 'closed';
          if (old.isEmpty) {
            final created = NotifTime.parsePortal(t['createdAt']);
            final fresh = created == null ||
                TrustedClock.now().difference(created).inDays < 2;
            if (!fresh || closed) continue;
            final by = '${_map(t['createdBy'])['displayValue'] ?? ''}';
            await _emit(
              id.hashCode & 0x7fffffff,
              'تذكرة صيانة جديدة',
              '$title${who.isEmpty ? (by.isEmpty ? '' : ' · $by') : ' · $who'}',
              sync: 'sync:tickets',
              link: NotifLink(NotifKind.ticket, id),
              type: NotifType.ticket,
              eventKey: 'new',
              occurredAt: created,
            );
            continue;
          }
          await _emit(
            id.hashCode & 0x7fffffff,
            closed ? 'تم إغلاق تذكرة الصيانة' : 'تحديث جديد على تذكرة الصيانة',
            '$title${who.isEmpty ? '' : ' · $who'}',
            sync: 'sync:tickets',
            link: NotifLink(NotifKind.ticket, id),
            type: NotifType.ticket,
            eventKey: upd,
            occurredAt: NotifTime.parsePortal(t['updatedAt']),
          );
        }
      }
      if (next.isNotEmpty) await setSetting('ticketSnapshot', next);
    } catch (_) {}
  }

  Future<void> backgroundCheck() async {
    try {
      await loadLocal();
      if (!await restore()) return;
      await refresh().timeout(const Duration(seconds: 25));
      await _checkFatOutages().timeout(const Duration(seconds: 3),
          onTimeout: () {});
      await _checkTickets().timeout(const Duration(seconds: 8),
          onTimeout: () {});
    } catch (_) {}
  }

  /// تحديث بيانات البوابة. الطلبات المتزامنة تُدمج في طلب واحد.
  /// [silent]: بدون مؤشر تحميل، والواجهة لا تُعاد رسمها إلا إذا تغيّرت البيانات.
  Future<void> refresh({bool silent = false}) => _gate.run(
        (s) => _refreshImpl(silent: s),
        silent: silent,
      );

  Future<void> _refreshImpl({required bool silent}) async {
    if (centralMode) {
      loading = !silent;
      if (!silent) notifyListeners();
      try {
        error = null;
        await refreshCentral(force: !silent);
      } catch (e) {
        error = '$e';
      } finally {
        loading = false;
        notifyListeners();
      }
      return;
    }
    loading = !silent;
    var changed = false;
    final epoch = _gate.epoch;
    if (!silent) {
      error = null;
      notifyListeners();
    }
    try {
      await loadLocal();
      partnerId ??= '${(await api.currentUser())['self']['id']}';
      final result = await Future.wait([
        api.allSubscriptions(status: 'Active'),
        api.allSubscriptions(status: 'Expired'),
        api.walletBalance(partnerId!),
      ]);
      final rows = [
        ...(result[0] as List<Map<String, dynamic>>),
        ...(result[1] as List<Map<String, dynamic>>),
      ];
      final newBalance = result[2] as double;
      // رد وصل بعد تسجيل خروج/تبديل حساب: لا يُكتب فوق شيء.
      if (_gate.isStale(epoch)) return;
      final sig = jsonEncode([rows, newBalance]);
      changed = sig != _portalSig || subs.isEmpty;
      // الدمج مع البيانات المحلية يُحسب دائماً حتى تبقى الأرقام المالية دقيقة،
      // لكن الحفظ والإشعار بالتغيير لا يجريان إلا عند تغيّر بيانات البوابة.
      subs = _mergePortal(rows);
      balance = newBalance;
      lastRefreshAt = DateTime.now();
      lastSyncFailed = false;
      _noteBalance(newBalance);
      _noteSyncResult(true);
      if (error != null) {
        error = null;
        changed = true;
      }
      if (changed) {
        _portalSig = sig;
        portalVersion++;
        _detectRenewals();
        await _persist();
        unawaited(_savePortalCache(rows, sig));
        unawaited(_deferredChecks());
      }
      unawaited(_detectNotifChanges());
      if (deferredChecksEnabled) unawaited(syncRx());
      if (pendingDebtIntentCount > 0) unawaited(resolveDebtIntents());
    } on FtthApiException catch (e) {
      lastSyncFailed = true;
      _noteSyncResult(false);
      final f = classifyRefreshFailure(
          isApi: true, status: e.status, silent: silent);
      if (f.error != null) {
        error = f.error;
        changed = true;
      }
    } catch (_) {
      lastSyncFailed = true;
      _noteSyncResult(false);
      final f = classifyRefreshFailure(isApi: false, silent: silent);
      if (f.error != null) {
        error = f.error;
        changed = true;
      }
    } finally {
      final wasLoading = loading;
      loading = false;
      if (wasLoading || changed) notifyListeners();
    }
  }

  bool _deferredRunning = false;

  /// فحوصات ثانوية تُؤجَّل ثواني بعد الفتح وتجري تباعاً حتى لا تتزاحم مع رسم الواجهة.
  Future<void> _deferredChecks() async {
    if (!deferredChecksEnabled || _deferredRunning) return;
    _deferredRunning = true;
    try {
      await Future.delayed(const Duration(seconds: 6));
      await _scheduleExpiryAlerts();
      await _checkFatOutages();
      await _checkTickets();
    } catch (_) {
    } finally {
      _deferredRunning = false;
    }
  }

  final Map<String, DateTime> _inAppIds = {};

  void _mergeRenewalMarkers() {
    _stringMap(settings['ftthInAppRenewals']).forEach((id, value) {
      final saved = DateTime.tryParse(value);
      final current = _inAppIds[id];
      if (saved != null && (current == null || saved.isAfter(current))) {
        _inAppIds[id] = saved;
      }
    });
  }


  /// يُستدعى بعد تجديد/تمديد نُفّذ من داخل التطبيق حتى لا يُعدّ «تفعيلاً خارجياً».
  void markInAppRenewal(String subscriptionId) {
    if (subscriptionId.isEmpty) return;
    _inAppIds[subscriptionId] = DateTime.now();
    unawaited(_persist()); // يُحفظ حتى لا يضيع إذا جرى التحديث في عملية الخلفية
  }

  /// يُلغي علامة «تجديد داخلي» (دفع تبادل تم لكن التفعيل متأخر) ليُعدّ التفعيل
  /// القادم من الشركة «تفعيلاً خارجياً» ويصلك عنه إشعار.
  void unmarkInAppRenewal(String subscriptionId) {
    if (_inAppIds.remove(subscriptionId) != null) unawaited(_persist());
  }

  void _detectRenewals() {
    final fresh = <String, String>{};
    for (final item in subs) {
      final id = '${_map(item['self'])['id'] ?? ''}';
      final expires = '${item['expires'] ?? ''}';
      if (id.isEmpty || expires.isEmpty) continue;
      fresh[id] = expires;
      final old = DateTime.tryParse(_snapshot[id] ?? '');
      final current = DateTime.tryParse(expires);
      final mark = _inAppIds[id];
      if (mark != null) {
        // العلامة تبقى 15 دقيقة، وتُستهلك فقط عند ظهور التاريخ الجديد من السيرفر
        final changed = old != null &&
            current != null &&
            current.isAfter(old.add(const Duration(hours: 1)));
        if (changed || DateTime.now().difference(mark).inMinutes > 15) {
          _inAppIds.remove(id);
        }
        if (changed || old == null) continue;
        if (DateTime.now().difference(mark).inMinutes <= 15) continue;
      }
      if (old != null &&
          current != null &&
          current.isAfter(old.add(const Duration(hours: 1))) &&
          _pendingIds.add(id)) {
        _pending.add({...item, '_oldExpires': _snapshot[id]});
        final who = '${_map(item['customer'])['displayValue'] ?? item['username'] ?? ''}';
        unawaited(_emit(
          id.hashCode & 0x7fffffff,
          'تفعيل جديد من الشركة',
          '$who — افتح «تفعيل خارجي» لتسجيله دين أو مقبوض',
          sync: 'sync:portal',
          link: NotifLink(NotifKind.subscriber, id),
          type: NotifType.external,
eventKey: expires,
        ));
      }
    }
    _snapshot = fresh;
  }

  List<Map<String, dynamic>> get pendingExternal =>
      List.unmodifiable(_pending);

  /// يُحفظ التفعيل الخارجي والدين المرتبط به وإغلاق الإشعار معاً.
  Future<void> confirmExternalActivation({
    required Map<String, dynamic> subscription,
    required bool onDebt,
    required double amount,
    String note = '',
    String? receivedFrom,
    String? collectedBy,
  }) async {
    final id = '${_map(subscription['self'])['id'] ?? ''}';
    final expiry = '${subscription['expires'] ?? ''}';
    if (id.isEmpty || DateTime.tryParse(expiry) == null ||
        !amount.isFinite || amount < 0 || (onDebt && amount == 0)) {
      throw StateError('بيانات التفعيل غير صالحة');
    }
    // المفتاح الأول مستعمل منذ الإصدارات التي كانت تحفظ الدين قبل قيد التفعيل.
    final event = 'ext|$id|$expiry';
    final activation = '$event|activation';
    final old = _financialOperation(activation);
    if (old != null) {
      if (old['removed'] != true &&
          (old['type'] != (onDebt ? 'activation_debt' : 'activation_paid') ||
              _num(old['amount']) != amount)) {
        throw StateError('التفعيل مسجّل مسبقاً بمبلغ أو تصنيف آخر');
      }
      await _persistFinancialOperation(activation);
      return;
    }
    if (!_pending.any((row) =>
        '${_map(row['self'])['id'] ?? ''}' == id && row['expires'] == expiry)) {
      throw StateError('تغيّر التفعيل المعروض أو انتهت مراجعته');
    }
    final confirmedDirect = _intents.entries.any((e) =>
        '${e.value['id']}' == id && IntentStatus.isActive(_statusOf(e.value)) &&
        (e.value['confirmedAt'] != null || _debtOps.containsKey('${e.key}|charge')));
    if (confirmedDirect) {
      throw StateError('لهذا الاشتراك تفعيل مؤكّد. راجع مركز العمليات المالية');
    }
    final legacyCharge = _debtOps[event];
    if (legacyCharge != null &&
        (!onDebt || _num(legacyCharge['added']) != amount)) {
      throw StateError('يوجد دين مسجّل لهذا التفعيل بمبلغ مختلف');
    }
    if (onDebt && legacyCharge == null) {
      final username = '${subscription['username'] ?? ''}';
      _chargeNow(id, username, amount, note, {'opId': '$event|charge'});
    }
    _recordActivationNow(subscription, onDebt, amount, activation,
        receivedFrom: receivedFrom, collectedBy: collectedBy);
    _resolveExternalNow(id);
    await _persistFinancialOperation(activation);
    notifyListeners();
  }

  Future<void> resolveExternal(String id) async {
    _resolveExternalNow(id);
    await _persist();
    notifyListeners();
  }

  void _resolveExternalNow(String id) {
    _pending.removeWhere((e) => '${_map(e['self'])['id'] ?? ''}' == id);
    _pendingIds.remove(id);
    _dismissIntentsFor(id, 'سُجّل عبر «تفعيل خارجي» (لا يُحتسب دين ثانٍ)');
  }

  Map<String, dynamic>? takePending() {
    if (_pending.isEmpty) return null;
    final item = _pending.removeAt(0);
    _pendingIds.remove('${_map(item['self'])['id'] ?? ''}');
    return item;
  }

  Future<void> importBackup(
    Map<String, dynamic> backup, {
    required bool merge,
  }) async {
    if (centralMode) {
      throw StateError(
          'غير متاح بعد اعتماد الوضع المركزي: بيانات الجهاز القديمة محفوظة للقراءة فقط، والاستيراد يتم إلى السيرفر.');
    }
    final hasTransactions = [
      'transactions',
      'expenses',
      'expenseRecords',
      'expense_records',
      'salaryDeductions',
      'salary_deductions',
      'balancePurchases',
      'balance_purchases',
      'operations',
    ].any((key) => backup[key] is List);
    final hasCustomers = ['customers', 'subscribers', 'clients']
        .any((key) => backup[key] is List);
    if (!hasTransactions || !hasCustomers) {
      throw const FormatException(
        'ملف النسخة غير مدعوم أو لا يحتوي بيانات المشتركين والحركات',
      );
    }
    await loadLocal();
    final incoming = _normalize(backup);
    if (!merge && (customers.isNotEmpty || transactions.isNotEmpty ||
        closedPeriods.isNotEmpty || _intents.isNotEmpty ||
        const ['ftthHistory', 'deletedOps', 'deletedOpIds', 'ownerLedger']
            .any((key) => settings[key] is List && (settings[key] as List).isNotEmpty) ||
        const ['ftthDebts', 'ftthDebtBase', 'debtOps', 'ftthInAppRenewals']
            .any((key) => _map(settings[key]).isNotEmpty))) {
      throw const FormatException(
          'توجد بيانات حالية. استخدم الدمج للحفاظ على السجلات والأرصدة');
    }
    if (merge) {
      localState = _mergeState(localState, incoming);
    } else {
      await _db!.insert('app_backup_history', {
        'json': jsonEncode(localState),
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });
      final localSettings = settings;
      final incomingSettings = _map(incoming['settings']);
      for (final key in [
        'ftthExpiresSnapshot',
        'ftthDebts',
        'ftthPartnerId',
        'cloudBackupGoogleDriveEnabled',
        'cloudBackupGoogleEmail',
        'cloudBackupICloudEnabled',
      ]) {
        incomingSettings.putIfAbsent(key, () => localSettings[key]);
      }
      incoming['settings'] = incomingSettings;
      localState = incoming;
    }
    _mergeRenewalMarkers();
    _snapshot = _stringMap(settings['ftthExpiresSnapshot']);
    debts = _numberMap(settings['ftthDebts']);
    _loadDebtOps();
    _loadPortalBase();
    _loadMergePolicy();
    _loadIntents();
    _loadNotifications();
    await _persist();
    notifyListeners();
  }

  Map<String, dynamic> exportBackup() {
    final copy = _normalize(localState);
    final exportedSettings = _map(copy['settings']);
    for (final key in [
      'googleRefreshToken',
      'cloudBackupGoogleEmail',
      'cloudBackupGoogleDriveEnabled',
      'cloudBackupICloudEnabled',
      'portalPassword',
      'ftthPassword',
      'accessToken',
      'refreshToken',
      'googleClientId',
    ]) {
      exportedSettings.remove(key);
    }
    copy['settings'] = exportedSettings;
    return copy;
  }

  static Map<String, dynamic> _mergeState(
    Map<String, dynamic> current,
    Map<String, dynamic> incoming,
  ) {
    final customersByKey = <String, Map<String, dynamic>>{};
    final idMap = <String, String>{};
    // حقول الرصيد: رصيد الجهاز الحالي هو المرجع دائماً، ولا يُصفَّر أو يُستبدل بقيم القادم.
    const balanceKeys = ['openingDebt', 'ledgerAdjust', 'ledgerV', 'debt'];
    final divergedBalances = <Map<String, dynamic>>[];
    final incomingList = _list(incoming['customers']);
    final currentList = _list(current['customers']);
    for (final customer in incomingList) {
      final key = _customerKey(customer);
      if (customersByKey.containsKey(key)) {
        throw const FormatException('هوية مشترك مكررة في النسخة');
      }
      customersByKey[key] = customer;
    }
    final currentKeys = <String>{};
    for (final customer in currentList) {
      final key = _customerKey(customer);
      if (!currentKeys.add(key)) {
        throw const FormatException('هوية مشترك محلي مكررة');
      }
      final previous = customersByKey[key];
      final merged = <String, dynamic>{...?previous, ...customer};
      if (previous != null) {
        for (final k in balanceKeys) {
          if (previous.containsKey(k) && '${previous[k]}' != '${customer[k]}') {
            divergedBalances.add({
              'customerId': '${customer['id'] ?? ''}',
              'field': k,
              'kept': customer[k],
              'incoming': previous[k],
            });
          }
          if (!customer.containsKey(k)) merged.remove(k);
        }
      }
      customersByKey[key] = merged;
    }
    final finalIds = <String>{};
    for (final c in customersByKey.values) {
      final id = '${c['id'] ?? ''}'.trim();
      if (id.isNotEmpty && !finalIds.add(id)) {
        throw const FormatException('رقم مشترك واحد يشير إلى هويتين مختلفتين');
      }
    }
    for (final customer in incomingList) {
      final oldId = '${customer['id'] ?? ''}'.trim();
      final newId = '${customersByKey[_customerKey(customer)]?['id'] ?? ''}'.trim();
      if (oldId.isEmpty || newId.isEmpty) continue;
      if (idMap.containsKey(oldId)) {
        throw const FormatException('رقم مشترك مكرر في النسخة');
      }
      idMap[oldId] = newId;
    }
    Map<String, dynamic> remap(Map<String, dynamic> source) {
      final customerId = '${source['customerId'] ?? ''}';
      final mapped = idMap[customerId];
      if (mapped == null && customerId.isNotEmpty && finalIds.contains(customerId)) {
        throw const FormatException('حركة واردة مرتبطة برقم مشترك دون سجل تعريف');
      }
      return mapped == null ? source : {...source, 'customerId': mapped};
    }

    final curS = _map(current['settings']);
    final inS = _map(incoming['settings']);
    List<dynamic> idList(Map<String, dynamic> st) =>
        st['deletedOpIds'] is List ? st['deletedOpIds'] as List : const [];
    // المحذوف المعتمد من الجانبين لا يُحيا ولا يتكرر.
    final tomb = FinanceMerge.tombstones(
        [..._list(curS['deletedOps']), ..._list(inS['deletedOps'])],
        [...idList(curS), ...idList(inS)]);

    final txRes = FinanceMerge.mergeLists(
      _list(current['transactions']),
      [for (final t in _list(incoming['transactions'])) remap(t)],
      tomb,
    );
    // سجل البوابة: كان يُستبدل كاملاً بقائمة الجهاز الحالي فتضيع حركات الجهاز الآخر.
    final histRes = FinanceMerge.mergeLists(
        _list(curS['ftthHistory']), _list(inS['ftthHistory']), tomb);
    final closed = FinanceMerge.mergeClosed(
        _list(current['closedPeriods']), _list(incoming['closedPeriods']));

    final settings = {...inS, ...curS};
    settings['ftthHistory'] = histRes.merged;
    // قواعد الأرصدة: ما انفرد به القادم يُضاف (الحالي يغلب)، حتى لا يفقد اشتراك قاعدته.
    for (final k in const [
      'ftthDebtBase',
      'ftthDebts',
      'debtMergePolicy',
      'debtOps',
      'debtIntents',
      'auditCorrections',
      'ftthInAppRenewals',
    ]) {
      final a = _map(curS[k]);
      final b = _map(inS[k]);
      if (a.isNotEmpty || b.isNotEmpty) settings[k] = {...b, ...a};
    }
    // سجلات المحذوف: اتحاد السجلات والمعرّفات الدائمة.
    settings[ownerMatchesKey] = FinanceBackup.mergeOwnerEntries(
        _list(curS[ownerMatchesKey]), _list(inS[ownerMatchesKey]));
    settings[ownerOpeningHistoryKey] = FinanceBackup.mergeOwnerEntries(
        _list(curS[ownerOpeningHistoryKey]), [
          ..._list(inS[ownerOpeningHistoryKey]),
          if (curS[ownerOpeningKey] != null && inS[ownerOpeningKey] is Map &&
              jsonEncode(curS[ownerOpeningKey]) != jsonEncode(inS[ownerOpeningKey]))
            _map(inS[ownerOpeningKey]),
        ]);
    settings[financeResetHistoryKey] = FinanceBackup.mergeOwnerEntries(
        _list(curS[financeResetHistoryKey]), _list(inS[financeResetHistoryKey]));
    settings['ownerLedger'] = FinanceBackup.mergeOwnerEntries(
        _list(curS['ownerLedger']), _list(inS['ownerLedger']));
    final seenDel = <String>{};
    final deletedOps = <Map<String, dynamic>>[];
    for (final d in [..._list(inS['deletedOps']), ..._list(curS['deletedOps'])]) {
      final k = '${d['opId'] ?? ''}|${d['id'] ?? ''}|${d['source'] ?? ''}';
      if (seenDel.add(k)) deletedOps.add(d);
    }
    settings['deletedOps'] = deletedOps;
    final delIds = <String>{
      for (final x in [...idList(curS), ...idList(inS)]) '$x',
      for (final d in deletedOps) ...[
        if ('${d['id'] ?? ''}'.isNotEmpty) '${d['id']}',
        if ('${d['opId'] ?? ''}'.isNotEmpty) '${d['opId']}',
      ],
    };
    if (delIds.isNotEmpty) settings['deletedOpIds'] = delIds.toList();

    // فحص ما بعد الدمج: أي تغيّر برصيد مشترك موجود قبل الدمج يُسجَّل كتعارض (لا يُتجاهل).
    final balanceChanges = <Map<String, dynamic>>[];
    for (final c in currentList) {
      final m = customersByKey[_customerKey(c)];
      if (m == null) continue;
      for (final k in balanceKeys) {
        if ('${c[k]}' != '${m[k]}') {
          balanceChanges.add({
            'customerId': '${c['id'] ?? ''}',
            'field': k,
            'before': c[k],
            'after': m[k]
          });
        }
      }
    }
    // تعارضات الدمج تُسجَّل للمراجعة (لا تُطبَّق بصمت).
    final newConflicts = <Map<String, dynamic>>[
      for (final c in txRes.conflicts) {'kind': 'transactions', ...c},
      for (final c in histRes.conflicts) {'kind': 'ftthHistory', ...c},
      for (final c in closed.conflicts) {'kind': 'closedPeriod', ...c},
      for (final c in balanceChanges) {'kind': 'balanceChange', ...c},
      for (final c in divergedBalances) {'kind': 'balanceDiverged', ...c},
    ];
    if (newConflicts.isNotEmpty) {
      final at = DateTime.now().toUtc().toIso8601String();
      final all = [
        ..._list(settings['financeMergeConflicts']),
        for (final c in newConflicts) {'at': at, ...c}
      ];
      settings['financeMergeConflicts'] =
          all.length > 200 ? all.sublist(all.length - 200) : all;
    }

    return {
      'version': 1,
      'customers': customersByKey.values.toList(),
      'transactions': txRes.merged,
      'closedPeriods': closed.periods,
      'settings': settings,
    };
  }

  static Map<String, dynamic> _normalize(Map<String, dynamic> data) => {
        'version': 1,
        'customers': _firstList(data, const [
          'customers',
          'subscribers',
          'clients',
        ]),
        'transactions': _normalizeTransactions(data),
        'closedPeriods': _list(data['closedPeriods']),
        'settings': _map(data['settings']),
      };

  static List<Map<String, dynamic>> _normalizeTransactions(
    Map<String, dynamic> data,
  ) {
    final normalized = <String, Map<String, dynamic>>{};
    // حركات بلا معرّف: التشابه (عميل/نوع/مبلغ/يوم/وصف) ليس دليل تكرار، فلا تُدمج؛
    // نأخذ أكبر عدد ظهرت به كل بصمة داخل أي مجموعة (يمنع تضاعف النسخ القديمة بلا فقدان حركة حقيقية).
    final noIdBest = <String, List<Map<String, dynamic>>>{};
    for (final key in [
      'transactions',
      'expenses',
      'expenseRecords',
      'expense_records',
      'salaryDeductions',
      'salary_deductions',
      'balancePurchases',
      'balance_purchases',
      'operations',
    ]) {
      final perCollection = <String, List<Map<String, dynamic>>>{};
      for (final record in _list(data[key])) {
        final item = _normalizeTransaction(
          record,
          expenseCollection: key != 'transactions' && key != 'operations',
        );
        if ('${item['id'] ?? ''}'.trim().isEmpty && '${item['opId'] ?? ''}'.trim().isEmpty) {
          perCollection.putIfAbsent(_txKey(item), () => []).add(item);
        } else {
          normalized[_txKey(item)] = item;
        }
      }
      perCollection.forEach((k, list) {
        final best = noIdBest[k];
        if (best == null || list.length > best.length) noIdBest[k] = list;
      });
    }
    return [
      ...normalized.values,
      for (final list in noIdBest.values) ...list,
    ];
  }

  static Map<String, dynamic> _normalizeTransaction(
    Map<String, dynamic> source, {
    bool expenseCollection = false,
  }) {
    final item = normalizeFinanceFlags(Map<String, dynamic>.from(source),
        const ['priorDebtPayment', 'removed']);
    // Typed workflow rows already declare their account and classification.
    // Legacy free-text heuristics would turn a note about salary into an expense.
    if (workflowKind(item) != null) return item;
    if ('${item['customerId'] ?? ''}'.trim().isEmpty) {
      final legacyCustomerId = _firstText([
        item['clientId'],
        item['subscriberId'],
        item['customer_id'],
        item['subscriber_id'],
        _map(item['customer'])['id'],
        _map(item['subscriber'])['id'],
      ]);
      if (legacyCustomerId.isNotEmpty) item['customerId'] = legacyCustomerId;
    }
    final type = _firstText([
      item['type'],
      item['transactionType'],
      item['operationType'],
      item['kind'],
      item['action'],
    ]).toLowerCase();
    final category = _firstText([
      item['category'],
      item['categoryName'],
      item['expenseCategory'],
      item['expenseType'],
    ]);
    final description = _firstText([
      item['description'],
      item['note'],
      item['details'],
      item['title'],
      item['name'],
      item['operation'],
      item['action'],
    ]);
    final words = '$type $category $description'.toLowerCase();
    final typeKey = type.replaceAll(RegExp(r'[^a-z0-9\u0600-\u06ff]'), '');
    final categoryKey = category.trim().toLowerCase();

    final salaryExpense = _hasAny(words, const [
      'استقطاع',
      'راتب',
      'رواتب',
      'salary',
      'payroll',
      'salarydeduction',
      'salary_deduction',
    ]);
    final balanceExpense = _hasAny(typeKey, const [
          'balancepurchase',
          'walletpurchase',
          'creditpurchase',
          'balancebuy',
        ]) ||
        _hasAny(category.toLowerCase(), const [
          'شراء الرصيد',
          'شراء رصيد',
          'شراءرصيد',
          'شراءالرصيد',
          'رصيد',
          'balance',
          'wallet',
        ]) ||
        _hasAny(description.toLowerCase(), const [
          'شراء الرصيد',
          'شراء رصيد',
          'شراءالرصيد',
          'balance purchase',
          'balancepurchase',
          'balance_purchase',
          'wallet purchase',
          'walletpurchase',
          'credit purchase',
        ]);
    final canonicalCategory = salaryExpense
        ? 'رواتب'
        : balanceExpense
            ? 'شراء الرصيد'
            : _canonicalExpenseCategory(categoryKey, categoryKey);
    final knownCategory = canonicalCategory != null;
    final expenseType = expenseCollection ||
        salaryExpense ||
        balanceExpense ||
        knownCategory ||
        _hasAny(typeKey, const [
          'expense',
          'expenses',
          'expenditure',
          'spending',
          'outgoing',
          'salarydeduction',
          'balancepurchase',
          'walletpurchase',
          'creditpurchase',
          'balance',
        ]);

    if (type == 'activation_cost' || type == 'portal_funding') {
      item['type'] = type;
    } else if (expenseType) {
      if (type.isNotEmpty &&
          !['expense', 'expenses', 'expenditure', 'spending']
              .contains(typeKey)) {
        item.putIfAbsent('legacyType', () => type);
      }
      item['type'] = 'expense';
      item['category'] = canonicalCategory ?? 'أخرى';
      if (description.isNotEmpty &&
          '${item['description'] ?? ''}'.trim().isEmpty) {
        item['description'] = description;
      }
    } else if (type.isNotEmpty) {
      if (const {
        'payment',
        'paid',
        'repayment',
        'settlement',
        'receipt',
        'received',
        'subscriberpayment',
        'paymentreceived',
      }.contains(typeKey)) {
        item['type'] = 'income';
      } else if (const {
        'debt',
        'adddebt',
        'debtadd',
        'debtadded',
        'charge',
        'debit',
        'debtentry',
        'addcharge',
      }.contains(typeKey)) {
        item['type'] = 'charge';
      } else if (const {'waiver', 'debtwaiver', 'debtwaived'}
          .contains(typeKey)) {
        item['type'] = 'waiver';
      } else {
        item['type'] = type;
      }
    }

    final amount = _legacyAmount(
        item['amount'] ?? item['value'] ?? item['total'] ?? item['price']);
    if (item['amount'] == null || item['amount'] is String) {
      item['amount'] = amount;
    }
    if ('${item['description'] ?? ''}'.trim().isEmpty) {
      item['description'] = description;
    }
    if ('${item['date'] ?? ''}'.trim().isEmpty) {
      item['date'] =
          item['createdAt'] ?? item['timestamp'] ?? item['operationDate'] ?? '';
    }
    if ('${item['createdAt'] ?? ''}'.trim().isEmpty) {
      item['createdAt'] =
          item['timestamp'] ?? item['operationDate'] ?? item['date'] ?? '';
    }

    // Old backups used several names for the subscriber and the person who
    // received the payment. Keep original fields, while exposing stable keys.
    if ('${item['customerName'] ?? ''}'.trim().isEmpty) {
      item['customerName'] = _firstText([
        item['subscriberName'],
        item['customerDisplayName'],
        item['clientName'],
        _map(item['customer'])['displayValue'],
        _map(item['customer'])['name'],
        item['customer'],
        item['subscriber'],
        item['name'],
      ]);
    }
    if ('${item['receivedFrom'] ?? ''}'.trim().isEmpty) {
      item['receivedFrom'] = _firstText([
        item['payerName'],
        item['paidBy'],
        item['payer'],
        item['receivedFromName'],
        item['customerName'],
      ]);
    }
    if ('${item['collectedBy'] ?? ''}'.trim().isEmpty) {
      item['collectedBy'] = _firstText([
        item['agentName'],
        item['collectorName'],
        item['receivedBy'],
        item['receivedByName'],
        item['employeeName'],
        item['staffName'],
        item['cashierName'],
        item['createdBy'],
        item['operatorName'],
      ]);
    }
    return item;
  }

  static String? _canonicalExpenseCategory(String category, String words) {
    if (_hasAny('$category $words', const ['نقل', 'مواصلات', 'transport'])) {
      return 'نقل';
    }
    if (_hasAny('$category $words', const ['كهرباء', 'electricity'])) {
      return 'كهرباء';
    }
    if (_hasAny('$category $words', const ['إيجار', 'اجار', 'rent'])) {
      return 'إيجار';
    }
    if (_hasAny('$category $words', const ['صيانة', 'maintenance'])) {
      return 'صيانة';
    }
    if (_hasAny('$category $words', const [
      'شراء مواد',
      'شراءمواد',
      'materials',
      'supplies',
    ])) {
      return 'شراء مواد';
    }
    if (_hasAny('$category $words', const ['أخرى', 'اخرى', 'other'])) {
      return 'أخرى';
    }
    return null;
  }

  static bool _hasAny(String text, List<String> patterns) =>
      patterns.any(text.contains);

  static String _firstText(List<Object?> values) {
    for (final value in values) {
      if (value == null) continue;
      final text = value is Map ? _firstText(value.values.toList()) : '$value';
      if (text.trim().isNotEmpty && text != 'null') return text.trim();
    }
    return '';
  }

  static double _legacyAmount(Object? value) {
    if (value is num) return value.toDouble();
    var text = '$value'.trim().replaceAll(RegExp(r'[^0-9,.-]'), '');
    if (text.isEmpty) return 0;
    final lastComma = text.lastIndexOf(',');
    final lastDot = text.lastIndexOf('.');
    final decimalSeparator = lastComma > lastDot ? ',' : '.';
    final lastSeparator = lastComma > lastDot ? lastComma : lastDot;
    if (lastSeparator >= 0 && text.length - lastSeparator - 1 <= 2) {
      text = text
          .replaceAll(decimalSeparator == ',' ? '.' : ',', '')
          .replaceFirst(decimalSeparator, '.');
    } else {
      text = text.replaceAll(',', '').replaceAll('.', '');
    }
    return double.tryParse(text) ?? 0;
  }

  // مفتاح هوية العميل للاستيراد ودمج النسخ. null/فارغ/'null' ليست مفاتيح: كان عميل بلا مستخدم يأخذ
  // 'user:null' فيندمج كل العملاء بلا مستخدم بعميل واحد وتُحوَّل حركاتهم إليه عند دمج النسخ.
  static String _customerKey(Map<String, dynamic> c) {
    final portalId = _custPortalKey(c);
    if (portalId.isNotEmpty) return 'portal:$portalId';
    final user = _custUserKey(c);
    if (user.isNotEmpty) return 'user:$user';
    final phone = _idKey(c['phone'] ?? c['line']);
    if (phone.isNotEmpty) return 'phone:$phone';
    return 'id:${c['id'] ?? c['name'] ?? jsonEncode(c)}';
  }

  static String _txKey(Map<String, dynamic> t) {
    final op = '${t['opId'] ?? ''}'.trim();
    if (op.isNotEmpty) return op;
    final id = t['id'];
    if (id != null && '$id'.isNotEmpty) return '$id';
    return [
      'customerId',
      'type',
      'amount',
      'date',
      'description',
    ].map((k) => '${t[k] ?? ''}').join('|');
  }

  static List<Map<String, dynamic>> _list(Object? value) => value is List
      ? value
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList()
      : <Map<String, dynamic>>[];
  static List<Map<String, dynamic>> _firstList(
    Map<String, dynamic> data,
    List<String> keys,
  ) {
    for (final key in keys) {
      if (data[key] is List) return _list(data[key]);
    }
    return <Map<String, dynamic>>[];
  }

  static Map<String, dynamic> _map(Object? value) =>
      value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};
  static Map<String, String> _stringMap(Object? value) => value is Map
      ? value.map((key, item) => MapEntry('$key', '$item'))
      : <String, String>{};
  static Map<String, double> _numberMap(Object? value) => value is Map
      ? value.map((key, item) => MapEntry('$key', _num(item)))
      : <String, double>{};
  static double _num(Object? value) {
    final amount = value is num ? value.toDouble() : double.tryParse('$value');
    return amount != null && amount.isFinite ? amount : 0;
  }
  static String _norm(Object? value) => '$value'.trim().toLowerCase();
  // ───────── المحرك المالي الموحّد ─────────
  int _dataVersion = 0;
  FinanceEngine? _finEngine;
  String _finKey = '';

  /// مصدر واحد لكل الإحصائيات المالية. يُعاد بناؤه فقط عند تغيّر بيانات الحركات/العملاء
  /// (نسخة بيانات تزداد عند كل حفظ) وليس عند كل إعادة رسم، والملخصات مخزّنة داخله حسب الفترة.
  FinanceEngine get finance {
    FinRange.closedCycles = [
      for (final p in closedPeriods)
        if (DateTime.tryParse('${p['cycleFrom'] ?? ''}') != null &&
            DateTime.tryParse('${p['cycleTo'] ?? ''}') != null)
          FinRange(DateTime.parse('${p['cycleFrom']}').toUtc(),
              DateTime.parse('${p['cycleTo']}').toUtc())
    ];
    final tx = localState['transactions'];
    final st = localState['settings'];
    final hist = st is Map ? st['ftthHistory'] : null;
    final cust = localState['customers'];
    final key =
        '$_dataVersion|${tx is List ? tx.length : 0}|${hist is List ? hist.length : 0}|${cust is List ? cust.length : 0}|${subs.length}';
    final hit = _finEngine;
    if (hit != null && key == _finKey) return hit;

    final c2s = <String, String>{};
    final names = <String, String>{};
    final opening = <String, FinOpening>{};
    if (cust is List) {
      for (final raw in cust) {
        if (raw is! Map) continue;
        final c = Map<String, dynamic>.from(raw);
        final id = '${c['id'] ?? ''}';
        final pid = '${c['portalSubscriptionId'] ?? ''}'.trim();
        final subject = pid.isNotEmpty ? pid : id;
        c2s[id] = subject;
        final n = '${c['name'] ?? ''}'.trim();
        if (n.isNotEmpty) names[subject] = n;
        final base = _num(c['openingDebt']) + _adjustOf(c);
        final prev = opening[subject];
        opening[subject] = FinOpening((prev?.base ?? 0) + base, prev?.cutoff ?? 0);
      }
    }
    for (final row in subs) {
      final id = '${_map(row['self'])['id'] ?? ''}';
      if (id.isEmpty) continue;
      final n = '${_map(row['customer'])['displayValue'] ?? row['username'] ?? ''}'.trim();
      if (n.isNotEmpty) names.putIfAbsent(id, () => n);
    }
    _portalBase.forEach((id, b) {
      final prev = opening[id];
      opening[id] = FinOpening((prev?.base ?? 0) + _num(b['b']),
          (b['c'] as num?)?.toInt() ?? 0);
    });
    List<dynamic> ids = settings['deletedOpIds'] is List
        ? settings['deletedOpIds'] as List
        : const [];
    final built = FinanceEngine.build(
      transactions: tx is List ? tx.whereType<Map>() : const <Map>[],
      history: hist is List ? hist.whereType<Map>() : const <Map>[],
      customerToSubject: c2s,
      names: names,
      tombstones: FinanceMerge.tombstones(_list(settings['deletedOps']), ids),
      opening: opening,
      ambiguous: {for (final o in debtOverlaps) o.id},
    );
    _finKey = key;
    return _finEngine = built;
  }

  /// ملخص مالي لفترة (بتوقيت بغداد).
  FinSummary financeSummary(FinRange r) => finance.summarize(r);

  /// الراجع المتوقع لشهر = السعر × عدد المفعّلين (لا يدخل أي مقبوض ولا ربح).
  double rebateExpectedFor(String month) =>
      rebatePerActivation * activatedSubscribers(month);

  /// تقرير المطابقة المالي: المخزنان، المجاميع، الديون، الراجع، المكرر/المتعارض/غير المحدَّد،
  /// مع أرقام الصيغة القديمة مقابل الموحّدة، وفروق الأشهر المقفلة (للمراجعة فقط، لا تُعدَّل).
  Map<String, dynamic> financeReport() {
    final e = finance;
    final nowWall = BaghdadTime.nowWall();
    final month = BaghdadTime.monthKey(nowWall);
    final r = FinRange.monthOf(month);
    final m = e.summarize(r);
    final today = e.summarize(FinRange.today());
    // الصيغة القديمة: تسديد (income) فقط من المخزن المحلي فقط.
    var legacyMonth = 0.0, legacyToday = 0.0, legacyExpenses = 0.0;
    for (final t in e.txs) {
      if (t.source != FinSource.local || t.wall == null) continue;
      if (t.kind == FinKind.payment) {
        if (r.contains(t.wall!)) legacyMonth += t.amount;
        if (FinRange.today().contains(t.wall!)) legacyToday += t.amount;
      }
      if ((t.kind == FinKind.expense || t.kind == FinKind.portalFunding) &&
          r.contains(t.wall!)) {
        legacyExpenses += t.amount;
      }
    }
    final debtors = debtorsCount;
    final closedDiffs = <Map<String, dynamic>>[];
    for (final p in closedPeriods) {
      final pm = '${p['month'] ?? ''}';
      final cf = DateTime.tryParse('${p['cycleFrom'] ?? ''}');
      final ct = DateTime.tryParse('${p['cycleTo'] ?? ''}');
      final isCycle = cf != null && ct != null;
      if (!isCycle && !RegExp(r'^\d{4}-\d{2}$').hasMatch(pm)) continue;
      final u = e.summarize(
          isCycle ? FinRange(cf.toUtc(), ct.toUtc()) : FinRange.monthOf(pm));
      final sc = _num(p['collected']), se = _num(p['expenses']);
      if ((sc - u.collected).abs() > 0.5 || (se - u.expenses).abs() > 0.5) {
        closedDiffs.add({
          'month': pm,
          'stored': {'collected': sc, 'expenses': se},
          'unified': {'collected': u.collected, 'expenses': u.expenses},
          'note': 'المخزَّن لا يُعدَّل؛ للمراجعة والتسوية اليدوية فقط',
        });
      }
    }
    return {
      'generatedAt': DateTime.now().toUtc().toIso8601String(),
      'timezone': 'Asia/Baghdad (UTC+3)',
      'month': month,
      'engine': e.reconciliation(extra: {
        'debts': {
          'totalDebt': totalDebt,
          'debtorsCount': debtors,
          'subscribersTotal': total,
          'noDebtCount': total - debtors,
        },
      }),
      'unifiedMonth': {
        'collected': m.collected,
        'payments': m.payments,
        'cashActivations': m.cashActivations,
        'payers': m.payers,
        'expenses': m.expenses,
        'portalFunding': m.portalFunding,
        'activationCosts': m.activationCosts,
        'fundingByAccount': {
          for (final account in FinanceAccount.values)
            account.name: m.fundingFrom(account),
        },
        'rebateReceived': m.rebateReceived,
        'rebateExpected': rebateExpectedFor(month),
        'priorDebtCollected': m.priorDebtCollected,
        'archivedDebtCollected': m.archivedDebtCollected,
        'netCashFlow': m.netCashFlow,
        'netProfitAccrual': m.netProfitAccrual,
        'accrualRevenue': m.accrualRevenue,
        'newCharges': m.newCharges,
        'adjustCharges': m.adjustCharges,
        'waived': m.waived,
        'adjustWaivers': m.adjustWaivers,
        'rebateAccrued': m.rebateAccrued,
        'unpairedDebtActivation': m.unpairedDebtActivation,
        'unpairedDebtActivationCount': m.unpairedCount,
        'unclassifiedPayments': m.unclassifiedPayments,
        'unclassifiedPaymentsCount': m.unclassifiedCount,
        'collectedToday': today.collected,
      },
      'legacyFormulas': {
        'note': 'الصيغة القديمة: تسديد فقط من المخزن المحلي فقط',
        'collectedMonth': legacyMonth,
        'collectedToday': legacyToday,
        'expensesMonth': legacyExpenses,
        'profitMonth': legacyMonth - legacyExpenses, // قديم: تسديد − مصروف (ليس ربحاً محاسبياً)
        'differenceInCollectedMonth': m.collected - legacyMonth,
      },
      'closedPeriodDiffs': closedDiffs,
      'mergeConflicts': _list(settings['financeMergeConflicts']).length,
    };
  }

  // ───────── نسخة مالية آمنة واسترجاع ─────────
  static const String _financeBackupRow = 'finance_backup_v1';

  Map<String, dynamic> buildFinanceBackup() => FinanceBackup.build(localState);

  /// نسخة تلقائية لمرة واحدة قبل أي تعديل بالنظام المالي الموحّد (بلا بطاقات/كلمات مرور).
  Future<void> _autoFinanceBackup() async {
    try {
      final db = _db;
      if (db == null) return;
      final existing = await db.query('app_state',
          where: 'id = ?', whereArgs: [_financeBackupRow], limit: 1);
      if (existing.isNotEmpty) return;
      await db.insert(
        'app_state',
        {
          'id': _financeBackupRow,
          'json': jsonEncode(buildFinanceBackup()),
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    } catch (_) {}
  }

  /// نص النسخة التلقائية الأولى (null إن لم توجد).
  Future<String?> autoFinanceBackupJson() async {
    try {
      final r = await _db?.query('app_state',
          where: 'id = ?', whereArgs: [_financeBackupRow], limit: 1);
      if (r == null || r.isEmpty) return null;
      return '${r.first['json']}';
    } catch (_) {
      return null;
    }
  }

  /// استرجاع الحالة المالية من نسخة. يتحقق من البصمة أولاً، ويحفظ لقطة كاملة قبل التطبيق.
  /// يرجع أرقام العملاء الذين لم يعودوا موجودين (لا يُنشأون).
  Future<List<String>> restoreFinanceBackup(String json) async {
    if (centralMode) {
      throw StateError(
          'غير متاح بعد اعتماد الوضع المركزي: بيانات الجهاز القديمة محفوظة للقراءة فقط، والاستيراد يتم إلى السيرفر.');
    }
    final decoded = jsonDecode(json);
    final err = FinanceBackup.verify(decoded);
    if (err != null) throw FormatException(err);
    if (!_ready) await loadLocal();
    await _db!.insert('app_backup_history', {
      'json': jsonEncode(localState),
      'created_at': DateTime.now().toUtc().toIso8601String(),
    });
    final r = FinanceBackup.apply(localState, Map<String, dynamic>.from(decoded as Map));
    localState = r.state;
    _mergeRenewalMarkers();
    debts = _numberMap(settings['ftthDebts']);
    _loadDebtOps();
    _loadPortalBase();
    _loadMergePolicy();
    _loadIntents();
    await _persist();
    notifyListeners();
    return r.missingCustomers;
  }

  // ───────── إقفال الشهر والأرشيف ─────────
  /// زبائن برصيد دائن (قبض بلا استحقاق مقابل). للمراجعة فقط: لا يُعدَّل شيء تلقائياً.
  List<Map<String, dynamic>> creditCustomers() => [
        for (final c in customers)
          if (_customerRaw(c) < -0.5)
            {'id': '${c['id']}', 'name': '${c['name'] ?? ''}', 'credit': -_customerRaw(c)}
      ];

  /// تسوية رصيد دائن بعد تأكيد صريح من الواجهة: يضيف استحقاقاً مقابلاً للقبض (لا يمسّ القبض).
  Future<void> settleCreditCustomer(String customerId, double amount,
      {String? opId}) async {
    if (centralMode) {
      if (!amount.isFinite || amount <= 0) {
        throw StateError('المبلغ يجب أن يكون أكبر من صفر');
      }
      return _viaCentral((o) => o.settleCredit(customerId, amount,
          opId: opId ?? FinanceIds.next()));
    }
    if (!amount.isFinite || amount <= 0) {
      throw StateError('المبلغ يجب أن يكون أكبر من صفر');
    }
    final operation = opId ?? FinanceIds.next();
    final old = _financialOperation(operation);
    if (old != null) {
      if (old['removed'] == true) return;
      if (old['creditSettlementSubject'] != customerId ||
          _num(old['amount']) != amount) {
        throw StateError('معرّف التسوية مسجّل ببيانات مختلفة');
      }
      await _persistFinancialOperation(operation);
      notifyListeners();
      return;
    }
    final matches = customers.where((c) => '${c['id']}' == customerId).toList();
    if (matches.length != 1) throw StateError('هوية الزبون غير مؤكدة');
    final c = matches.single;
    if (-_customerRaw(c) + 0.5 < amount) {
      throw StateError('لا يوجد رصيد دائن بهذا المبلغ');
    }
    _addTransaction(c, 'charge', amount, 'تسوية رصيد دائن (استحقاق مفقود)', {
      'opId': operation,
      'creditSettlementSubject': customerId,
    });
    await _persistFinancialOperation(operation);
    notifyListeners();
  }

  CorrectionPlan auditCorrectionPlan() => planAuditCorrections(
        customers: customers,
        transactions: transactions,
        applied: {for (final k in _map(settings['auditCorrections']).keys) k},
      );

  /// يطبّق تصحيح التدقيق مرة واحدة بعد نسخة احتياطية كاملة. لا يمسّ البوابة ولا يكتب قبضاً جديداً.
  /// يرجع الخطة المنفَّذة؛ عند أي تعارض لا يُعدَّل شيء ويرمي StateError.
  Future<CorrectionPlan> applyAuditCorrections({
    required CorrectionPlan confirmed,
  }) async {
    if (!_ready) await loadLocal();
    final next = _persistTail.then((_) async {
      final plan = auditCorrectionPlan();
      if (!plan.ok) {
        throw StateError(plan.conflicts.join(' | '));
      }
      Object evidence(CorrectionPlan p) =>
          [p.addCharges, p.reclassify, p.before, p.after];
      if (!confirmed.ok ||
          jsonEncode(evidence(confirmed)) != jsonEncode(evidence(plan))) {
        throw StateError('تغيّرت بيانات التصحيح. راجع المعاينة وأكّدها مجدداً');
      }
      final now = DateTime.now();
      final stamp = now.toUtc().toIso8601String();
      final correction = plan.reclassify.single;
      final additions = [
        for (final (index, charge) in plan.addCharges.indexed)
          {
            'id': '${now.microsecondsSinceEpoch + index}',
            'opId': '$auditCorrectionId:${charge['customerId']}',
            'customerId': charge['customerId'],
            'type': 'charge',
            'amount': charge['amount'],
            'date': _date(now),
            'createdAt': stamp,
            'description': charge['note'],
            'auditCorrection': auditCorrectionId,
            'sourceReceiptId': charge['receiptId'],
          },
      ];
      bool matches(Map<String, dynamic> t) =>
          '${t['id']}' == correction['txId'] &&
          '${t['customerId']}' == correction['customerId'] &&
          t['type'] == correction['from'];
      List<Map<String, dynamic>> correctedTransactions() => [
            for (final t in transactions)
              if (matches(t))
                {
                  ...t,
                  'correctedFrom': t['type'],
                  'correctedAt': stamp,
                  'auditCorrection': auditCorrectionId,
                  'type': correction['to'],
                  'priorDebtPayment': true,
                  'description': 'قبض فعلي (كان مسجلاً إسقاطاً بالخطأ)',
                }
              else
                t,
            ...additions,
          ];
      final original = transactions.singleWhere(matches);
      Map<String, dynamic> correctedSettings() => {
            ...settings,
            'auditCorrections': {
              ..._map(settings['auditCorrections']),
              auditCorrectionId: {
                'at': stamp,
                'before': plan.before,
                'after': plan.after,
                'original': original,
              },
            },
          };
      final backup = jsonEncode(localState);
      final updated = {
        ...localState,
        'transactions': correctedTransactions(),
        'settings': correctedSettings(),
      };
      await _writeState(jsonEncode(updated), backup: backup);
      localState['transactions'] = correctedTransactions();
      localState['settings'] = correctedSettings();
      _dataVersion++;
      _scheduleCloudBackup();
      notifyListeners();
      return plan;
    });
    _persistTail = next.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return next;
  }

  // ───────── دفتر المالك والصندوق (settings['ownerLedger']) ─────────
  List<Map<String, dynamic>> get ownerEntries => _list(settings['ownerLedger']);

  OwnerSummary get ownerSummary {
    final cycle = _map(settings[ownerCycleKey]);
    final excluded = cycle['excludedIds'];
    final ids = excluded is List ? excluded.whereType<String>().toSet() : <String>{};
    return OwnerLedger.summarize(
      ownerEntries.where((entry) => !ids.contains(entry['id'])),
      carriedCapital: _num(cycle['capital']),
      carriedOtherDue: _num(cycle['otherDue']),
    );
  }

  FinanceEngine? _workflowEngine;
  SmartWorkflow? _workflowCache;

  SmartWorkflow get smartWorkflow {
    final engine = finance;
    if (identical(engine, _workflowEngine)) return _workflowCache!;
    final value = SmartWorkflow(engine.txs.map((entry) => entry.raw));
    _workflowEngine = engine;
    return _workflowCache = value;
  }

  WorkExpenseCategory get lastSmartExpenseCategory {
    for (final tx in finance.query(kinds: const {FinKind.expense})) {
      if (workflowKind(tx.raw)?.acceptsExpenseCategory != true) continue;
      final category = WorkExpenseCategory.fromStored(tx.raw['workExpenseCategory']);
      if (category != null) return category;
    }
    return WorkExpenseCategory.other;
  }

  Future<void> saveSmartWork({
    required String id,
    required WorkKind kind,
    required int amount,
    required String month,
    String? account,
    WorkExpenseCategory? expenseCategory,
    String ref = '',
    String item = '',
    int? salePrice,
    int? capitalPart,
    String subscriber = '',
    String note = '',
    bool confirmSimilar = false,
  }) async {
    if (centralMode) {
      return _viaCentral((o) => o.smartWork({
            'kind': kind.name,
            'amount': amount,
            'month': month,
            'account': account,
            'expenseCategory': expenseCategory?.name,
            'ref': ref,
            'item': item,
            'salePrice': salePrice,
            'capitalPart': capitalPart,
            'subscriber': subscriber,
            'note': note,
            'confirmSimilar': confirmSimilar,
          }, opId: id));
    }
    if (!_ready) await loadLocal();
    final next = _persistTail.then((_) async {
      if (id.trim().isEmpty || readWholeDinars(amount) == null ||
          (amount == 0 && !{WorkKind.planSalary, WorkKind.planRent,
            WorkKind.planPower, WorkKind.reversal}.contains(kind)) ||
          !RegExp(r'^\d{4}-(0[1-9]|1[0-2])$').hasMatch(month)) {
        throw StateError('راجع المبلغ والشهر');
      }
      if (SmartWorkflow.needsAccount(kind) && !{'cash', 'electronic'}.contains(account)) {
        throw StateError('اختر طريقة الدفع أو القبض');
      }
      if (kind == WorkKind.itemBuy &&
          (item.trim().isEmpty || (salePrice != null &&
              (salePrice <= 0 || readWholeDinars(salePrice) == null)))) {
        throw StateError('راجع اسم المادة وسعر البيع');
      }
      final row = <String, dynamic>{
        'id': id, 'opId': id, 'type': kind.transactionType, 'amount': amount,
        'workKind': kind.name, 'workMonth': month, 'workRef': ref,
        'itemName': item.trim(), 'salePrice': salePrice,
        'capitalPart': capitalPart,
        if (kind.acceptsExpenseCategory && expenseCategory != null) ...{
          'workExpenseCategory': expenseCategory.name,
          'category': expenseCategory.label,
        },
        'workSubscriber': subscriber.trim(), 'note': note.trim(),
        if (account != null) 'fundingAccount': account,
        if (kind == WorkKind.rebate) 'rebateMonth': month,
      };
      final rows = transactions;
      final existing = rows.where((r) => r['id'] == id || r['opId'] == id).firstOrNull;
      if (existing != null) {
        if (!row.entries.every((p) => existing[p.key] == p.value)) {
          throw StateError('معرّف الحركة محفوظ بمحتوى مختلف');
        }
        return;
      }
      if (kind == WorkKind.reversal) {
        final target = finance.txs.where((entry) => entry.rawId == ref &&
          workflowKind(entry.raw) != null &&
          workflowKind(entry.raw) != WorkKind.reversal).firstOrNull;
        final storedOpening = _map(settings[ownerOpeningKey]);
        final opening = BaghdadTime.parse(storedOpening['time'] == null
            ? storedOpening['date']
            : "${storedOpening['date']}T${storedOpening['time']}");
        final lastMatch = BaghdadTime.parse(ownerMatches.firstOrNull?['at']);
        final cycle = FinRange.cycle();

        if (target == null || target.wall == null || !cycle.contains(target.wall!) ||
            note.trim().isEmpty ||
            (lastMatch != null && (target.wall == null || target.wall!.isBefore(lastMatch))) ||
            (opening != null && (target.wall == null || target.wall!.isBefore(opening)))) {
          throw StateError('اختر حركة قائمة في الدورة المفتوحة وبعد الافتتاحي وآخر جرد واكتب سبب الإلغاء');
        }
      }
      final recent = DateTime.now().toUtc().subtract(const Duration(minutes: 2));
      if (!confirmSimilar && kind != WorkKind.reversal &&
          rows.any((other) => workflowKind(other) == kind &&
              other['amount'] == amount && other['workMonth'] == month &&
              other['fundingAccount'] == account && other['workRef'] == ref &&
              other['itemName'] == item.trim() &&
              other['workExpenseCategory'] ==
                  (kind.acceptsExpenseCategory ? expenseCategory?.name : null) &&
              (DateTime.tryParse('${other['createdAt']}')?.isAfter(recent) ?? false))) {
        throw StateError('هاي الحركة تشبه حركة قبل قليل. راجعها قبل تكرارها.');
      }
      row['createdAt'] = DateTime.now().toUtc().toIso8601String();
      SmartWorkflow([...finance.txs.map((t) => t.raw), row],
          legacyCapital: ownerSummary.capitalOutstanding.toInt());
      final updated = [...rows, row];
      await _writeState(jsonEncode({...localState, 'transactions': updated}));
      // Legacy receipts can update the live list while SQLite is writing.
      // Their queued write follows this one; keep them in memory for that write.
      localState['transactions'] = [...transactions, row];
      _dataVersion++;
      notifyListeners();
      _scheduleCloudBackup();
    });
    _persistTail = next.catchError((_) {});
    await next;
  }

  String _cycleDebtSubject(String id) {
    if (!id.startsWith('local:')) return id;
    final customerId = id.substring(6);
    final customer = customers.where((row) => '${row['id']}' == customerId).firstOrNull;
    final portalId = '${customer?['portalSubscriptionId'] ?? ''}'.trim();
    return portalId.isEmpty ? customerId : portalId;
  }

  Map<String, DateTime> _archiveDebtEnds() => {
    for (final period in closedPeriods)
      if (readFinanceFlag(period['legacy']) != true &&
          readFinanceFlag(period['isTest']) != true)
        if (DateTime.tryParse('${period['cycleTo'] ?? ''}') case final DateTime end)
          archiveKeyOf(period): end.toUtc(),
  };

  List<({String name, DateTime? originated, double remaining, bool carried})>
      cycleDebtRows() {
    final engine = finance;
    final cycle = FinRange.cycle();
    final from = cycle.from;
    final ends = _archiveDebtEnds();
    return [
      for (final debtor in currentDebtors())
        for (final lot in outstandingDebt(
          engine,
          _cycleDebtSubject('${debtor['id']}'),
          _num(debtor['debt']),
          ends,
        ))
          (
            name: '${debtor['name']}',
            originated: lot.originated,
            remaining: lot.remaining,
            carried: !FinRange.startsAtOrigin(cycle) &&
                (lot.originated?.isBefore(from) ?? true),
          )
    ];
  }

  double get ownerArchivedDebt => cycleDebtRows()
      .where((row) => row.carried)
      .fold<double>(0, (sum, row) => sum + row.remaining);

  Map<String, int>? get ownerComparisonInputs => readFinanceSnapshot({
        'debt': totalDebt,
        'archivedDebt': ownerArchivedDebt,
        'ownerDue': ownerSummary.totalDue,
      });

  List<Map<String, dynamic>> get ownerMatches =>
      _list(settings[ownerMatchesKey])..sort((a, b) =>
          '${b['at']}'.compareTo('${a['at']}'));

  Map<BoxAccount, double> get ownerExpectedBalances {
    final opening = _map(settings[ownerOpeningKey]);
    final from = BaghdadTime.parse(opening['date']);
    if (from == null) return {};
    final start = opening['time'] == null ? BaghdadTime.startOfDay(from)
        : BaghdadTime.parse("${opening['date']}T${opening['time']}") ?? BaghdadTime.startOfDay(from);
    return expectedBoxAmounts(
      from: start,
      openings: readBoxAmounts(opening['amounts']),
      ownerEntries: ownerEntries,
      transactions: finance.query(range: FinRange(start, BaghdadTime.nowWall())),
    );
  }

  Future<void> _saveOwnerReconciliation(Map<String, dynamic> Function() patch,
      {bool backUp = false}) async {
    if (!_ready) await loadLocal();
    final next = _persistTail.then((_) async {
      final updates = patch();
      if (updates.isEmpty) return;
      final encoded = jsonEncode({
        ...localState,
        'settings': {...settings, ...updates},
      });
      String? backup;
      if (backUp) {
        backup = jsonEncode(localState);
        final verified = FinanceBackup.build(_map(jsonDecode(backup)));
        if (FinanceBackup.verify(verified) != null) {
          throw StateError('تعذّر التحقق من النسخة السابقة');
        }
      }
      await _writeState(encoded, backup: backup);
      localState['settings'] = {...settings, ...updates};
      _dataVersion++;
      notifyListeners();
      _scheduleCloudBackup();

    });
    _persistTail = next.catchError((_) {});
    await next;
  }

  Map<String, int> _validatedBoxAmounts(Map<BoxAccount, double> amounts) {
    if (amounts.isEmpty || amounts.values.any((v) => readWholeDinars(v) == null)) {
      throw StateError('أدخل رصيداً واحداً على الأقل بمبلغ صالح');
    }
    return {for (final e in amounts.entries) e.key.name: e.value.toInt()};
  }

  Future<void> saveOwnerOpening(DateTime date, Map<BoxAccount, double> amounts,
      {bool includeTime = false}) {
    if (centralMode) {
      final day = DateTime.utc(date.year, date.month, date.day,
          includeTime ? date.hour : 0, includeTime ? date.minute : 0);
      return _viaCentral((o) => o.reconcile('opening', {
            'date': day.toIso8601String(),
            'includeTime': includeTime,
            'amounts': {for (final e in amounts.entries) e.key.name: e.value},
          }, opId: 'open-${day.toIso8601String()}-${DateTime.now().millisecondsSinceEpoch}'));
    }
    final checked = _validatedBoxAmounts(amounts);
    final day = DateTime.utc(date.year, date.month, date.day,
        includeTime ? date.hour : 0, includeTime ? date.minute : 0);
    if (day.isAfter(BaghdadTime.nowWall())) {
      throw StateError('حدد تاريخ بداية غير مستقبلي');
    }
    final time = '${day.hour.toString().padLeft(2, '0')}:${day.minute.toString().padLeft(2, '0')}:00';
    return _saveOwnerReconciliation(() {
      final previous = settings[ownerOpeningKey];
      final current = {'date': BaghdadTime.dayKey(day),
        if (includeTime) 'time': time, 'amounts': checked};
      if (jsonEncode(previous) == jsonEncode(current)) return {};
      return {
        ownerOpeningKey: current,
        if (previous is Map) ownerOpeningHistoryKey: FinanceBackup.mergeOwnerEntries(
          _list(settings[ownerOpeningHistoryKey]), [_map(previous)]),
      };
    });
  }

  Future<void> saveOwnerMatch(String id, Map<BoxAccount, double> amounts) {
    if (centralMode) {
      return _viaCentral((o) => o.reconcile('matches', {
            'amounts': {for (final e in amounts.entries) e.key.name: e.value},
          }, opId: id));
    }
    final actual = _validatedBoxAmounts(amounts);
    return _saveOwnerReconciliation(() {
      final history = ownerMatches;
      final previous = history.where((row) => row['id'] == id).firstOrNull;
      if (previous != null) {
        final original = _map(previous['actual']);
        if (original.length != actual.length ||
            actual.entries.any((entry) => original[entry.key] != entry.value)) {
          throw StateError('تختلف الأرصدة عن المطابقة المحفوظة بالمعرّف نفسه');
        }
        return {};
      }
      final expected = ownerExpectedBalances;
      final snapshot = ownerComparisonInputs;
      return {
        ownerMatchesKey: [
          ...history,
          {
            'id': id,
            'at': DateTime.now().toUtc().toIso8601String(),
            'actual': actual,
            if (snapshot != null) 'snapshot': snapshot,
            'expected': {for (final e in expected.entries) e.key.name: e.value},
          },
        ],
      };
    });
  }

  List<Map<String, dynamic>> get financeResetHistory =>
      _list(settings[financeResetHistoryKey]);

  Map<String, dynamic> _financeResetScope() => {
        'match': ownerMatches.firstOrNull,
        'opening': settings[ownerOpeningKey],
        'cycle': settings[ownerCycleKey],
        'owner': ownerComparisonInputs?['ownerDue'],
        'ownerEntries': FinanceBackup.checksum({'entries': ownerEntries}),
      };

  String get financeResetRevision => FinanceBackup.checksum(_financeResetScope());

  Future<void> resetOwnerFinance(
    String id, {
    required String revision,
    Set<BoxAccount> zero = const {},
    bool clearOpening = false,
    bool closeOwnerCycle = false,
    bool carryCapital = false,
    bool carryOwnerDue = false,
    Set<BoxAccount> carryOpenings = const {},
  }) =>
      centralMode
          ? _viaCentral((o) => o.reconcile('reset', {
                'revision': revision,
                'zero': [for (final a in zero) a.name],
                'clearOpening': clearOpening,
                'closeOwnerCycle': closeOwnerCycle,
                'carryCapital': carryCapital,
                'carryOwnerDue': carryOwnerDue,
                'carryOpenings': [for (final a in carryOpenings) a.name],
              }, opId: id))
          : _saveOwnerReconciliation(() {
        final audit = financeResetHistory;
        if (audit.any((row) => row['id'] == id)) return {};
        final before = _financeResetScope();
        if (FinanceBackup.checksum(before) != revision) {
          throw StateError('تغيرت البيانات. اعرض المعاينة مرة أخرى.');
        }
        if (zero.isEmpty && !clearOpening && !closeOwnerCycle) {
          throw StateError('حدد البيانات المطلوب إعادة ضبطها.');
        }
        if (!visibleBoxAccounts.toSet().containsAll({...zero, ...carryOpenings}) ||
            (!closeOwnerCycle && (carryCapital || carryOwnerDue || carryOpenings.isNotEmpty)) ||
            (clearOpening && carryOpenings.isNotEmpty)) {
          throw StateError('خيارات الترحيل غير متوافقة.');
        }
        final stamp = DateTime.now().toUtc().toIso8601String();
        final history = ownerMatches;
        final prior = history.firstOrNull;
        final priorActual = readBoxAmounts(prior?['actual']);
        final summary = ownerSummary;
        final patch = <String, dynamic>{};
        final after = {...before};
        if (zero.isNotEmpty) {
          final resetRecord = {
            'id': id,
            'at': stamp,
            'reset': true,
            'actual': {
              for (final account in visibleBoxAccounts)
                if (zero.contains(account))
                  account.name: 0
                else if (priorActual[account] case final double amount)
                  account.name: amount.toInt(),
            },
          };
          patch[ownerMatchesKey] = [...history, resetRecord];
          after['match'] = resetRecord;
        }
        if (clearOpening || carryOpenings.isNotEmpty) {
          final actual = <String, int>{};
          final captured = readFinanceSnapshot(prior?['snapshot']);
          final observed = DateTime.tryParse('${prior?['measuredAt'] ?? prior?['at']}');
          final expectedNow = ownerExpectedBalances;
          final expectedThen = readBoxAmounts(prior?['expected'], calculated: true);
          if (carryOpenings.isNotEmpty &&
              (observed == null ||
                  DateTime.now().toUtc().difference(observed) > const Duration(hours: 24) ||
                  captured == null ||
                  observed.isAfter(DateTime.now().toUtc()) ||
                  expectedNow.length != expectedThen.length ||
                  expectedNow.entries.any((entry) => expectedThen[entry.key] != entry.value) ||
                  jsonEncode(captured) != jsonEncode(ownerComparisonInputs) ||
                  !carryOpenings.every(priorActual.containsKey))) {
            throw StateError('حدّث المطابقة الفعلية قبل ترحيل الأرصدة.');
          }
          for (final account in carryOpenings) {
            actual[account.name] = priorActual[account]!.toInt();
          }
          final wall = BaghdadTime.nowWall();
          final opening = actual.isEmpty
              ? null
              : {
                  'date': BaghdadTime.dayKey(wall),
                  'time': wall.toIso8601String().split('T').last,
                  'amounts': actual,
                };
          if (before['opening'] case final Map previous) {
            patch[ownerOpeningHistoryKey] = FinanceBackup.mergeOwnerEntries(
                _list(settings[ownerOpeningHistoryKey]), [_map(previous)]);
          }
          patch[ownerOpeningKey] = opening;
          after['opening'] = opening;
        }
        if (closeOwnerCycle) {
          final ids = ownerEntries.map((entry) => entry['id']).toList();
          if (ids.any((value) => value is! String || value.isEmpty) ||
              ids.toSet().length != ids.length) {
            throw StateError('توجد حركات مالك بلا معرّفات موثوقة. لم تُغلق الدورة.');
          }
          final capital = carryCapital ? summary.capitalOutstanding : 0.0;
          final other = carryOwnerDue ? summary.totalDue - summary.capitalOutstanding : 0.0;
          if (readWholeDinars(capital, signed: true) == null ||
              readWholeDinars(other, signed: true) == null) {
            throw StateError('توجد مبالغ غير صالحة للترحيل بالدينار الكامل.');
          }
          final cycle = {
            'id': id,
            'at': stamp,
            'capital': capital.toInt(),
            'otherDue': other.toInt(),
            'excludedIds': ids,
          };
          patch[ownerCycleKey] = cycle;
          after['cycle'] = cycle;
          after['owner'] = (capital + other).toInt();
        }
        patch[financeResetHistoryKey] = [
          ...audit,
          {
            'id': id,
            'at': stamp,
            'before': before,
            'after': after,
            'checksum': FinanceBackup.checksum(before),
            if (closeOwnerCycle)
              'archivedOwner': {
                'capitalIn': summary.capitalIn,
                'capitalOut': summary.capitalOut,
                'capitalOutstanding': summary.capitalOutstanding,
                'withdrawals': summary.withdrawals,
                'rebateShare': summary.rebateShare,
                'settlements': summary.settlements,
                'totalDue': summary.totalDue,
                'debts': totalDebt,
              },
          },
        ];
        return patch;
      }, backUp: true);

  Future<void> restoreLastOwnerReset(String resetId, String id) =>
      centralMode
          ? _viaCentral((o) =>
              o.reconcile('restore', {'resetId': resetId}, opId: id))
          : _saveOwnerReconciliation(() {
        final audit = financeResetHistory;
        if (audit.any((row) => row['id'] == id)) return {};
        final reset = audit.lastOrNull;
        final before = _map(reset?['before']);
        final after = _map(reset?['after']);
        if (reset?['id'] != resetId ||
            reset?['restoreOf'] != null ||
            reset?['checksum'] != FinanceBackup.checksum(before) ||
            FinanceBackup.checksum(after) != financeResetRevision) {
          throw StateError('تغير نطاق التصفير. لا يمكن استرجاعه دون مراجعة.');
        }
        final now = DateTime.now().toUtc().toIso8601String();
        return {
          ownerOpeningKey: before['opening'],
          ownerCycleKey: before['cycle'],
          if (jsonEncode(before['match']) != jsonEncode(after['match']))
            ownerMatchesKey: [
              ...ownerMatches,
              {
                ..._map(before['match']),
                'id': id,
                'at': now,
                'measuredAt': _map(before['match'])['measuredAt'] ??
                    _map(before['match'])['at'],
                'reset': false,
              },
            ],
          financeResetHistoryKey: [
            ...audit,
            {'id': id, 'at': now, 'restoreOf': resetId},
          ],
        };
      }, backUp: true);

  Future<void> addOwnerEntry({
    required String kind,
    required double amount,
    required String date,
    String note = '',
    String? opId,
    DateTime? recordedWall,
    bool cashAffected = true,
  }) async {
    if (centralMode) {
      final err = OwnerLedger.validate(kind, amount);
      if (err != null) throw StateError(err);
      return _viaCentral((o) => o.ownerEntry(
          kind, amount, date,
          opId: opId ?? 'own_${DateTime.now().microsecondsSinceEpoch}',
          note: note.trim(),
          cashAffected: cashAffected));
    }
    final err = OwnerLedger.validate(kind, amount);
    if (err != null) throw StateError(err);
    final now = DateTime.now();
    final id = opId ?? 'own_${now.microsecondsSinceEpoch}';
    final memo = note.trim();
    final effectiveAt = recordedWall == null ? null : _financeWallStamp(recordedWall);
    if ((kind == 'settlement' || kind == 'rebateShare') && memo.isEmpty) {
      throw StateError('وثّق الحركة بملاحظة تتضمن سببها ومرجعها');
    }
    await _saveOwnerReconciliation(() {
      final list = ownerEntries;
      final previous = list.where((entry) => entry['id'] == id).firstOrNull;
      if (previous != null) {
        if (previous['kind'] != kind || previous['amount'] != amount ||
            previous['date'] != date || previous['note'] != memo || previous['effectiveAt'] != effectiveAt ||
            (previous['cashAffected'] != false) != cashAffected) {
          throw StateError('تختلف هذه الحركة عن الحركة المحفوظة بالمعرّف نفسه');
        }
        return {};
      }
      if (kind == 'rebateShare' && list.any((entry) =>
          entry['voided'] != true && entry['kind'] == kind && entry['note'] == memo)) {
        throw StateError('سبق تخصيص حصة بهذا المرجع. راجع الحركة المحفوظة.');
      }
      return {'ownerLedger': [
        ...list,
        {'id': id, 'kind': kind, 'amount': amount.toInt(), 'date': date, 'note': memo,
         'createdAt': now.toUtc().toIso8601String(),
         if (effectiveAt != null) 'effectiveAt': effectiveAt,
         if (!cashAffected) 'cashAffected': false},
      ]};
    });
    notifyListeners();
  }

  /// تسديد حساب المالك (كلياً أو جزئياً). يسجّل حركة تسوية دائمة ولا يحذف شيئاً.
  /// [full] يسدّد كامل المستحق الحالي. [alreadyDeducted] لتسديد سابق خرج من الصندوق فعلاً.
  /// المعرّف [opId] يمنع التكرار عند الضغط المتكرر. يعيد المتبقي للمالك بعد التسديد.
  Future<double> payOwnerAccount({
    double? amount,
    bool full = false,
    String? date,
    DateTime? recordedWall,
    bool alreadyDeducted = false,
    String note = '',
    required String opId,
  }) async {
    if (centralMode) {
      await _viaCentral((o) => o.ownerSettlement(
          opId: opId,
          amount: amount,
          full: full,
          date: date,
          alreadyDeducted: alreadyDeducted,
          note: note));
      return ownerSummary.totalDue;
    }
    final due = ownerSummary.totalDue;
    final existing =
        ownerEntries.where((e) => '${e['id']}' == opId).firstOrNull;
    if (existing != null) return due;
    if (due <= 0) throw StateError('لا يوجد مبلغ مستحق للمالك');
    final pay = full ? due : amount;
    if (pay == null || pay <= 0) throw StateError('المبلغ غير صالح');
    if (pay > due) throw StateError('المبلغ أكبر من المستحق للمالك');
    final wall = recordedWall ?? BaghdadTime.nowWall();
    await addOwnerEntry(
      kind: 'settlement',
      amount: pay,
      date: date ?? BaghdadTime.dayKey(wall),
      note: note.trim().isEmpty
          ? (full ? 'تسديد كامل حساب المالك' : 'تسديد جزئي لحساب المالك')
          : note,
      opId: opId,
      recordedWall: recordedWall,
      cashAffected: !alreadyDeducted,
    );
    return ownerSummary.totalDue;
  }

  /// إلغاء (void) لا حذف: تبقى الحركة ظاهرة بالسجل.
  Future<void> voidOwnerEntry(String id, String reason) async {
    if (centralMode) {
      return _viaCentral((o) =>
          o.voidOwnerEntry(id, reason.trim(), opId: 'void-$id'));
    }
    final saved = settings;
    final list = _list(saved['ownerLedger']);
    for (final e in list) {
      if ('${e['id']}' == id) {
        e['voided'] = true;
        e['voidReason'] = reason.trim();
        e['voidedAt'] = DateTime.now().toUtc().toIso8601String();
      }
    }
    saved['ownerLedger'] = list;
    localState['settings'] = saved;
    await _persist();
    notifyListeners();
  }

  /// للعرض فقط: المخطط القديم يُحوَّل دون تعديل المخزَّن (انظر closed_period_compat.dart).
  List<Map<String, dynamic>> get closedPeriods =>
      [for (final p in _list(localState['closedPeriods'])) normalizeClosedPeriod(p)]
        ..sort((a, b) => '${b['month']}'.compareTo('${a['month']}'));

  static String monthKey(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}';

  bool _inMonth(Map<String, dynamic> t, String month) {
    final created = DateTime.tryParse('${t['createdAt'] ?? ''}')?.toLocal();
    if (created != null) return monthKey(created) == month;
    return '${t['date'] ?? ''}'.startsWith(month);
  }

  /// قائمة المدينين الحالية (مفتاح المشترك = نفس id الظاهر بالقائمة)
  List<Map<String, dynamic>> currentDebtors() {
    final out = <Map<String, dynamic>>[];
    for (final item in subs) {
      final id = '${_map(item['self'])['id'] ?? ''}';
      final debt = debtFor(id, username: '${item['username'] ?? ''}');
      if (debt <= 0) continue;
      out.add({
        'id': id,
        'name':
            '${_map(item['customer'])['displayValue'] ?? item['username'] ?? ''}',
        'phone': '${item['localPhone'] ?? ''}',
        'debt': debt,
      });
    }
    for (final customer in unmatchedCustomers) {
      final debt = debtForCustomer(customer);
      if (debt <= 0) continue;
      out.add({
        'id': 'local:${customer['id']}',
        'name': '${customer['name'] ?? ''}',
        'phone': '${customer['phone'] ?? ''}',
        'debt': debt,
      });
    }
    out.sort((a, b) => (b['debt'] as double).compareTo(a['debt'] as double));
    return out;
  }

  /// راجع الشركة عن كل مشترك مفعّل بالشهر (الافتراضي 7,000 د.ع).
  double get rebatePerActivation {
    final exact = settings['rebatePerActivationIqd'];
    if (exact is num && exact.isFinite && exact >= 0) return exact.toDouble();
    final raw = '${settings['rebatePerActivation'] ?? ''}'
        .replaceAll(',', '')
        .trim();
    final v = double.tryParse(raw);
    return v == null || !v.isFinite || v <= 0 ? 7000 : (v < 1000 ? v * 1000 : v);
  }

  /// الراجع المسجّل فعلياً عن شهر معيّن (type = rebate، حقل rebateMonth).
  double rebateRecorded(String month) {
    var sum = 0.0;
    for (final t in transactions) {
      if ('${t['type']}' != 'rebate') continue;
      if ('${t['rebateMonth'] ?? ''}' != month) continue;
      sum += _num(t['amount']);
    }
    return sum;
  }

  /// هل سُجّل راجع بهذا الشهر التقويمي (بغض النظر عن الشهر المختار بالتسجيل)؟
  /// يُستعمل لإخفاء تذكير «نزل راجع الشركة؟» بعد تسجيله.
  bool rebateHandledThisMonth() {
    final now = DateTime.now();
    final prev = monthKey(DateTime(now.year, now.month - 1, 1));
    if (rebateRecorded(prev) > 0 || rebateRecorded(monthKey(now)) > 0) {
      return true;
    }
    for (final t in transactions) {
      if ('${t['type']}' != 'rebate') continue;
      final d = DateTime.tryParse('${t['createdAt'] ?? ''}')?.toLocal();
      if (d != null && d.year == now.year && d.month == now.month) return true;
    }
    return false;
  }

  /// تسجيل راجع الشركة المستلم عن شهر (يُحسب دخلاً وليس مصروفاً).
  Future<void> addRebate({
    required double amount,
    required String forMonth,
    String note = '',
    DateTime? recordedDay,
    DateTime? recordedWall,
    FinanceAccount? account,
    String? opId,
  }) async {
    if (centralMode) {
      if (!amount.isFinite || amount <= 0) throw StateError('المبلغ غير صالح');
      return _viaCentral((o) => o.rebate(amount, forMonth,
          opId: opId ?? FinanceIds.next(),
          note: note.trim().isEmpty ? 'راجع الشركة' : note.trim(),
          fundingAccount: account?.name,
          recordedWall: recordedWall ??
              (recordedDay == null ? null : BaghdadTime.startOfDay(recordedDay))));
    }
    if (!amount.isFinite || amount <= 0) throw StateError('المبلغ غير صالح');
    final now = DateTime.now();
    final key = opId ?? FinanceIds.next(now);
    final description = note.trim().isEmpty ? 'راجع الشركة' : note.trim();
    final old = _financialOperation(key);
    if (old == null) {
      final day = recordedWall != null ? BaghdadTime.dayKey(recordedWall) : recordedDay == null ? _date(now) : BaghdadTime.dayKey(recordedDay);
      localState['transactions'] = [...transactions, {
        'id': now.microsecondsSinceEpoch.toString(),
        'opId': key,
        'customerId': '',
        'type': 'rebate',
        'rebateMonth': forMonth,
        'amount': amount,
        'date': day,
        'createdAt': recordedWall != null ? _financeWallStamp(recordedWall) : recordedDay == null ? now.toUtc().toIso8601String() : '${day}T00:00:00',
        'description': description,
        if (account != null) 'fundingAccount': account.name,
      }];
    } else if (old['type'] != 'rebate' || old['amount'] != amount ||
        old['rebateMonth'] != forMonth || old['description'] != description ||
        old['fundingAccount'] != account?.name ||
        (recordedWall != null && old['createdAt'] != _financeWallStamp(recordedWall))) {
      throw StateError('تختلف هذه الحركة عن الحركة المحفوظة');
    }
    await _persistFinancialOperation(key);
    notifyListeners();
  }

  Future<void> deleteRebate(String id) async {
    if (centralMode) {
      await _viaCentral((o) => o.removeEntry(
          'id:local:$id', 'إلغاء من التطبيق',
          opId: 'rm-$id'));
      return;
    }
    final all = _list(localState['transactions']);
    for (final r in all) {
      if ('${r['type']}' == 'rebate' && '${r['id']}' == id) {
        _archiveDeleted(r, 'local');
      }
    }
    final records = all
        .where((r) => !('${r['type']}' == 'rebate' && '${r['id']}' == id))
        .toList();
    localState['transactions'] = records;
    await _persist();
    notifyListeners();
  }

  /// سجلات الراجع المسجّلة (الأحدث أولاً)
  List<Map<String, dynamic>> rebateEntries() => transactions
      .where((t) => '${t['type']}' == 'rebate')
      .toList()
    ..sort((a, b) => '${b['createdAt']}'.compareTo('${a['createdAt']}'));

  /// ترحيل لمرة واحدة: ما سجّلته سابقاً كمصروف «راجع الشركة» يصير راجعاً (عن الشهر السابق لتاريخه).
  bool _migrateRebates() {
    if (settings['rebateMigV1'] == true) return false;
    var changed = false;
    final records = _list(localState['transactions']);
    for (final r in records) {
      if (workflowKind(r) != null || '${r['type']}' != 'expense') continue;
      if (!'${r['description'] ?? r['note'] ?? ''}'.contains('راجع')) continue;
      final d = DateTime.tryParse('${r['createdAt'] ?? ''}')?.toLocal();
      final base = d ?? DateTime.now();
      r['type'] = 'rebate';
      r['rebateMonth'] = monthKey(DateTime(base.year, base.month - 1, 1));
      r['category'] = '';
      changed = true;
    }
    final sv = settings;
    sv['rebateMigV1'] = true;
    localState['settings'] = sv;
    if (changed) localState['transactions'] = records;
    return true;
  }

  /// المشتركون المفعّلون (بدون تكرار) في الشهر: من حركات التطبيق + اشتراكات
  /// البوابة التي بدأت دورتها في هذا الشهر (تشمل التفعيل الخارجي).
  List<({String name, DateTime? when, bool fromApp})> activatedList(
      String month) {
    final out = <String, ({String name, DateTime? when, bool fromApp})>{};
    for (final t in transactions) {
      final type = '${t['type']}';
      if (type != 'activation' &&
          type != 'renewal' &&
          type != 'activation_paid' &&
          type != 'activation_debt') {
        continue;
      }
      if (!_inMonth(t, month)) continue;
      final u = '${t['username'] ?? ''}'.trim().toLowerCase();
      final key = u.isNotEmpty && u != 'null' ? u : 'c:${t['customerId']}';
      final name = '${t['customerName'] ?? ''}'.trim();
      out[key] = (
        name: name.isNotEmpty ? name : (u.isNotEmpty ? u : 'مشترك'),
        when: DateTime.tryParse('${t['createdAt'] ?? ''}')?.toLocal(),
        fromApp: true,
      );
    }
    for (final row in subs) {
      try {
        final sub = Subscriber.fromPortal(row, suspended: false, debt: 0);
        if (sub.name.isEmpty) continue;
        if (monthKey(sub.periodBegin.toLocal()) != month) continue;
        final u = sub.username.trim().toLowerCase();
        final key = u.isNotEmpty ? u : 'p:${sub.portalId}';
        final prev = out[key];
        out[key] = (
          name: sub.name,
          when: prev?.when ?? sub.periodBegin.toLocal(),
          fromApp: prev != null,
        );
      } catch (_) {}
    }
    final list = out.values.toList()
      ..sort((a, b) => (b.when ?? DateTime(0)).compareTo(a.when ?? DateTime(0)));
    return list;
  }

  int activatedSubscribers(String month) => activatedList(month).length;

  Map<String, dynamic> monthSummary(String month) {
    final tx = transactions.where((t) => _inMonth(t, month)).toList();
    bool isAct(Map<String, dynamic> t) =>
        t['type'] == 'activation' ||
        t['type'] == 'renewal' ||
        t['type'] == 'activation_paid' ||
        t['type'] == 'activation_debt';
    double sum(Iterable<Map<String, dynamic>> l) =>
        l.fold<double>(0, (n, t) => n + _num(t['amount']));
    final acts = tx.where(isAct).toList();
    final unified = finance.summarize(FinRange.monthOf(month));
    return {
      'activations': acts.length,
      'activationsAmount': sum(acts),
      // المقبوض والمصروف من المحرك الموحّد (المخزنان + تجديد نقدي + توقيت بغداد)
      'collected': unified.collected,
      'expenses': unified.expenses,
      'portalFunding': unified.portalFunding,
      'activationCosts': unified.activationCosts,
    };
  }

  /// ملخص دورة (نفس منطق monthSummary لكن على فترة من المحرك الموحّد).
  Map<String, dynamic> cycleSummary(FinRange r) {
    final u = finance.summarize(r);
    final acts = finance.query(
        range: r, kinds: const {FinKind.cashActivation, FinKind.debtActivation});
    return {
      'activations': acts.length,
      'activationsAmount': acts.fold<double>(0, (n, t) => n + t.amount),
      'collected': u.collected - u.priorDebtCollected,
      'priorDebtCollected': u.priorDebtCollected,
      'currentDebtCollected': u.collectedOnCurrent,
      'expenses': u.expenses,
      'portalFunding': u.portalFunding,
      'activationCosts': u.activationCosts,
      'rebateReceived': u.rebateReceived,
      'archivedDebtCollected': u.archivedDebtCollected,
      'netCashFlow': u.netCashFlow,
      'previousDebtCollected': u.previousDebtCollected,
      'subscriptionNetFlow': u.subscriptionNetFlow,
    };
  }

  bool _closing = false;

  /// عمليات وصلت (مزامنة/استيراد) بعد إقفال الدورة ووقتها داخل الدورة المقفولة ولم تكن بلقطة الإقفال.
  /// الدورة المقفولة نفسها لا تُعدَّل: هذه تحتاج مراجعة يدوية.
  List<FinTx> lateArrivals(Map<String, dynamic> period) {
    final from = DateTime.tryParse('${period['cycleFrom'] ?? ''}');
    final to = DateTime.tryParse('${period['cycleTo'] ?? ''}');
    final snap = period['uids'];
    if (from == null || to == null || snap is! List) return const [];
    final known = {for (final x in snap) '$x'};
    return finance
        .query(range: FinRange(from.toUtc(), to.toUtc()))
        .where((t) => !known.contains(t.uid))
        .toList();
  }

  /// معرّفات عمليات دورة مقفولة وقت إقفالها (null إن لم تكن مقفولة بلقطة).
  Set<String>? closedUids(String cycleId) {
    for (final p in closedPeriods) {
      if ('${p['cycleFrom'] ?? ''}' == cycleId && p['uids'] is List) {
        return {for (final x in p['uids'] as List) '$x'};
      }
    }
    return null;
  }

  /// إقفال الحساب: تنتهي الدورة المفتوحة لحظة الإقفال، وتبدأ الجديدة منها.
  Future<void> closeCycle({
    required double ownerDue,
    required double ownerPaid,
    String note = '',
    DateTime? expectedFrom,
    String? opId,
  }) async {
    if (centralMode) {
      _validateOwnerSettlement(ownerDue, ownerPaid);
      finance;
      final from = expectedFrom ?? FinRange.cycle().from;
      return _viaCentral((o) => o.closeCycle(
          expectedFrom: from.toIso8601String(),
          ownerDue: ownerDue,
          ownerPaid: ownerPaid,
          note: note.trim(),
          opId: opId ?? FinanceIds.next()));
    }
    _validateOwnerSettlement(ownerDue, ownerPaid);
    // منع التكرار (ضغطتان / استدعاءان متزامنان): واحد فقط يمر.
    if (_closing) throw StateError('الإقفال قيد التنفيذ');
    _closing = true;
    try {
      final periods = _list(localState['closedPeriods']);
      final previous = opId == null
          ? null
          : periods.where((period) => period['opId'] == opId).firstOrNull;
      if (previous != null) {
        if (_num(previous['ownerDue']) != ownerDue ||
            _num(previous['ownerPaid']) != ownerPaid ||
            previous['note'] != note.trim()) {
          throw StateError('معرّف الإقفال مسجّل ببيانات مختلفة');
        }
        await _persistFinancialOperation(opId!);
        notifyListeners();
        return;
      }
      finance; // يضبط FinRange.closedCycles من السجلات الحالية
      final open = FinRange.cycle();
      if (expectedFrom != null && open.from != expectedFrom) {
        throw StateError('تغيّرت الدورة. افتح معاينة الإقفال مجدداً');
      }
      final to = BaghdadTime.nowWall();
      if (!to.isAfter(open.from)) {
        throw StateError('ما تكدر تقفل دورة بعدها ما بدت');
      }
      final range = FinRange(open.from, to);
      final inCycle = finance.query(range: range);
      if (inCycle.isEmpty) {
        throw StateError('ماكو عمليات من آخر إقفال: ماكو حاجة لإقفال جديد');
      }
      final debtors = currentDebtors();
      periods.add({
        'id': 'cycle-${open.from.toIso8601String()}',
        if (opId != null) 'opId': opId,
        'month': BaghdadTime.monthKey(open.from),
        'cycleFrom': open.from.toIso8601String(),
        'cycleTo': to.toIso8601String(),
        'closedAt': DateTime.now().toUtc().toIso8601String(),
        ...cycleSummary(range),
        'uids': [for (final t in inCycle) t.uid], // لقطة العمليات وقت الإقفال
        'ownerDue': ownerDue,
        'ownerPaid': ownerPaid,
        'note': note.trim(),
        'debtors': debtors,
        'debtTotal':
            debtors.fold<double>(0, (n, d) => n + (d['debt'] as double)),
      });
      // الإقفال يضيف سجل الدورة فقط: لا تعديل أرصدة ولا حذف عمليات.
      localState['closedPeriods'] = periods;
      await _persistFinancialOperation(opId ?? 'cycle-${open.from.toIso8601String()}');
      notifyListeners();
    } finally {
      _closing = false;
    }
  }

  static void _validateOwnerSettlement(double due, double paid) {
    if (!due.isFinite || !paid.isFinite || due < 0 || paid < 0) {
      throw StateError('مبالغ إقفال الحساب غير صالحة');
    }
  }

  Future<void> closeMonth({
    required String month,
    required double ownerDue,
    required double ownerPaid,
    String note = '',
  }) async {
    if (centralMode) {
      throw StateError('إقفال الشهر القديم غير متاح: استعمل إقفال الدورة.');
    }
    _validateOwnerSettlement(ownerDue, ownerPaid);
    final periods = _list(localState['closedPeriods']);
    if (periods.any((p) => p['id'] == 'month-$month')) {
      throw StateError('هذا الشهر مقفل مسبقاً');
    }
    final debtors = currentDebtors();
    periods.add({
      'id': 'month-$month',
      'month': month,
      'closedAt': DateTime.now().toUtc().toIso8601String(),
      ...monthSummary(month),
      'ownerDue': ownerDue,
      'ownerPaid': ownerPaid,
      'note': note.trim(),
      'debtors': debtors,
      'debtTotal': debtors.fold<double>(0, (n, d) => n + (d['debt'] as double)),
    });
    localState['closedPeriods'] = periods;
    await _persist();
    notifyListeners();
  }

  // ───────── تسديد ديون من أرشيف دورة مغلقة ─────────
  bool _archivePaying = false;

  /// مفتاح الدورة المؤرشفة كما يُوسَم به تسديدها.
  static String archiveKeyOf(Map<String, dynamic> p) {
    final cf = '${p['cycleFrom'] ?? ''}';
    return cf.isNotEmpty ? cf : '${p['id'] ?? p['month'] ?? ''}';
  }

  /// تسديدات الدورة المؤرشفة (الأقدم أولاً). لا تغيّر ملخص الإقفال المحفوظ.
  List<FinTx> archivePayments(String cycleKey) {
    final out = [
      for (final t in finance.txs)
        if (t.kind == FinKind.archivedDebt && '${t.raw['archiveCycleId']}' == cycleKey) t
    ]..sort((a, b) {
        final x = a.wall, y = b.wall;
        if (x == null || y == null) return x == null ? 1 : -1;
        return x.compareTo(y);
      });
    return out;
  }

  /// المسدّد من الأرشيف لمدين معيّن في دورة معيّنة.
  double archivedPaid(String cycleKey, String debtorId) {
    var sum = 0.0;
    for (final t in archivePayments(cycleKey)) {
      if ('${t.raw['archiveSubject']}' == debtorId) sum += t.amount;
    }
    return sum;
  }

  /// أقصى مبلغ يمكن تسديده الآن: المتبقي بالأرشيف وبالرصيد الحقيقي أيهما أقل (لا ينشئ رصيداً دائناً).
  double archiveAllowed(Map<String, dynamic> period, String debtorId) {
    final key = archiveKeyOf(period);
    final d = _list(period['debtors']).where((x) => '${x['id']}' == debtorId);
    if (d.isEmpty) return 0;
    final left = _num(d.first['debt']) - archivedPaid(key, debtorId);
    final real = remainingFor(debtorId);
    final ends = _archiveDebtEnds();
    final end = ends[key];
    final eligible = end == null ? real : outstandingDebt(
      finance, _cycleDebtSubject(debtorId), real, ends,
    ).where((lot) => lot.originated?.isBefore(end) ?? true)
        .fold<double>(0, (sum, lot) => sum + lot.remaining);
    return left.clamp(0.0, eligible).toDouble();
  }

  /// تسديد جزئي/كامل لدين مؤرشف. يُسجَّل مرة واحدة كحركة تسديد بوسم الدورة الأصلية،
  /// فيتحدّث الرصيد الحقيقي مرة واحدة ولا يدخل مقبوضات الدورة المفتوحة.
  Future<bool> payArchivedDebt({
    required String cycleKey,
    required String debtorId,
    required double amount,
    String? opId,
    FinanceAccount? account,
  }) async {
    if (centralMode) {
      if (!amount.isFinite || amount <= 0) {
        throw StateError('المبلغ يجب أن يكون أكبر من صفر');
      }
      await _viaCentral((o) => o.archivedCollection(debtorId, amount,
          opId: opId ?? FinanceIds.next(),
          archiveCycleId: cycleKey,
          fundingAccount: account?.name));
      return true;
    }
    if (_archivePaying) throw StateError('تسديد قيد التنفيذ');
    _archivePaying = true;
    try {
      final matches =
          _list(localState['closedPeriods']).where((p) => archiveKeyOf(p) == cycleKey);
      if (matches.isEmpty) throw StateError('الدورة المؤرشفة غير موجودة');
      final period = matches.first;
      final d = _list(period['debtors']).where((x) => '${x['id']}' == debtorId);
      if (d.isEmpty) throw StateError('المشترك ليس ضمن مدينـي هذه الدورة');
      if (!amount.isFinite || amount <= 0) {
        throw StateError('المبلغ يجب أن يكون أكبر من صفر');
      }
      final operation = opId ?? FinanceIds.next();
      final allowed = archiveAllowed(period, debtorId);
      if (_financialOperation(operation) == null && amount > allowed + 0.0001) {
        throw StateError('المبلغ أكبر من المتبقي المسموح (${allowed.round()})');
      }
      String? username;
      if (!debtorId.startsWith('local:')) {
        final row = subs.where((s) => '${_map(s['self'])['id']}' == debtorId);
        if (row.isNotEmpty) username = '${row.first['username'] ?? ''}';
      }
      final saved = await _recordCashReceipts([(
        opId: operation,
        id: debtorId,
        amount: amount,
        username: username,
        note: 'تسديد دين من أرشيف دورة ${'${period['cycleFrom'] ?? period['month'] ?? ''}'.split('T').first}',
        extra: <String, dynamic>{
          if (account != null) 'fundingAccount': account.name,
          'archiveCycleId': cycleKey,
          'archiveSubject': debtorId,
          'customerName': '${d.first['name'] ?? ''}',
        },
        expectedDebt: null,
      )]);
      if (saved.contains(operation) && !debtorId.startsWith('local:')) {
        logActivity('تسديد دين من دورة مؤرشفة',
            '${d.first['name'] ?? ''} — ${amount.toStringAsFixed(0)} د.ع',
            type: NotifType.finance,
            link: NotifLink(NotifKind.subscriber, debtorId),
            eventKey: 'arch:$operation');
      }
      return saved.contains(operation);
    } finally {
      _archivePaying = false;
    }
  }

  /// المتبقي الحالي لمدين مؤرشف (يتحدّث تلقائياً عند التسديد)
  double remainingFor(String subscriberId) {
    if (subscriberId.startsWith('local:')) {
      final id = subscriberId.substring(6);
      final c = customers.where((c) => '${c['id']}' == id).toList();
      return c.isEmpty ? 0 : debtForCustomer(c.first);
    }
    final row = subs.where((s) => '${_map(s['self'])['id']}' == subscriberId);
    if (row.isEmpty) return debtFor(subscriberId);
    return debtFor(subscriberId, username: '${row.first['username'] ?? ''}');
  }

  /// إذا كان المشترك مدين من شهر مقفول ولم يسدّد، يرجع الشهر (yyyy-MM)
  String? carriedDebtFrom(String subscriberId, double currentDebt) {
    if (currentDebt <= 0) return null;
    for (final p in closedPeriods) {
      final debtors = _list(p['debtors']);
      if (debtors.any((d) => '${d['id']}' == subscriberId)) {
        return '${p['month']}';
      }
    }
    return null;
  }

  static String _date(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  bool _isExpired(Map<String, dynamic> c) {
    final end = DateTime.tryParse(
      '${c['renewalDate'] ?? c['expiryDate'] ?? ''}',
    );
    return end != null && end.isBefore(DateTime.now());
  }
}


class _AppNotifLookup implements NotifLookup {
  _AppNotifLookup(this._s);
  final AppState _s;

  @override
  bool subscriberExists(String ref) =>
      _s.subs.any((r) => '${AppState._map(r['self'])['id'] ?? ''}' == ref);

  @override
  bool operationExists(String ref) =>
      _s.hasIntent(ref) ||
      _s.transactions.any((t) => '${t['id'] ?? ''}' == ref);

  @override
  String? ticketStatus(String ref) {
    final v = AppState._map(AppState._map(_s.settings['ticketSnapshot'])[ref]);
    final st = '${v['s'] ?? ''}';
    return v.isEmpty ? null : st;
  }

  @override
  bool issueActive(String ref) {
    // مشكلة فات: ما زالت قائمة إذا بقي مشترك منقطع على نفس الفات
    if (!ref.startsWith('fat:')) return false;
    final fat = ref.substring(4);
    for (final row in _s.subs) {
      final id = '${AppState._map(row['self'])['id'] ?? ''}';
      if (id.isEmpty || row['status'] != 'Active') continue;
      final online = row['hasActiveSession'] == true && !_s.subscriptionSuspended(id);
      if (!online && _s.fatLabel(id) == fat) return true;
    }
    return false;
  }
}
