import '../../models/subscriber.dart';
import '../app_state.dart';
import '../reminder_log.dart';
import 'arabic_text.dart';
import 'signal_cache.dart';
import 'smart_engine.dart';

/// صف جاهز لكل مشترك: بيانات + تقييم ذكي + نص بحث مطبَّع (يُحسب مرة لكل تغيير بيانات).
class SmartRow {
  final Subscriber sub;
  final SmartVerdict verdict;
  final bool favorite;
  final String haystack;
  final String phoneDigits;
  final DateTime? lastReminder;
  final DateTime? promiseDay;
  final double? rxDbm;
  const SmartRow(this.sub, this.verdict, this.favorite, this.haystack,
      this.phoneDigits, this.lastReminder, this.promiseDay, this.rxDbm);

  bool get online => sub.connected && !sub.suspended;
  bool get offline => verdict.offline;
}

class _Hay {
  final String text, hay;
  const _Hay(this.text, this.hay);
}

/// بيانات مشتركة تُقرأ مرة لكل بناء بدل نسخ الإعدادات لكل صف.
class _Ctx {
  final Set<String> suspended;
  final Map<String, dynamic> promises;
  const _Ctx(this.suspended, this.promises);
}

class SmartIndex {
  static final Expando<_Hay> _hayCache = Expando<_Hay>('smartHay');
  final List<SmartRow> rows;
  final SmartRules rules;
  final String key;
  const SmartIndex(this.rows, this.rules, this.key);

  static SmartIndex? _cache;
  static AppState? _owner;

  static Map<String, List<String>> _changes = {};
  static DateTime? _baseRefresh;

  /// تغيّرات المشترك بين آخر مزامنتين في هذه الجلسة (تُفقد عند إغلاق التطبيق؛ لا سجل تاريخي دائم).
  static List<String> changesFor(String id) => _changes[id] ?? const [];

  static String _st(SubStatus s) => switch (s) {
        SubStatus.active => 'ساري',
        SubStatus.nearEnd => 'قرب الانتهاء',
        SubStatus.expired => 'منتهي',
      };

  static Map<String, List<String>> diff(
      List<SmartRow> before, List<SmartRow> after) {
    final prev = {for (final r in before) r.sub.id: r};
    final out = <String, List<String>>{};
    for (final n in after) {
      final p = prev[n.sub.id];
      if (p == null) continue;
      final l = <String>[];
      if (p.online != n.online) {
        l.add(n.online ? 'أصبح متصلاً' : 'أصبح غير متصل');
      }
      if (p.sub.status != n.sub.status) {
        l.add('حالة الاشتراك: ${_st(p.sub.status)} ← ${_st(n.sub.status)}');
      }
      if ((p.sub.debt - n.sub.debt).abs() > 0.5) {
        l.add('الدين: ${p.sub.debt.round()} ← ${n.sub.debt.round()}');
      }
      if (p.sub.suspended != n.sub.suspended) {
        l.add(n.sub.suspended ? 'قُطعت خدمته إدارياً' : 'استُؤنفت خدمته');
      }
      if (p.verdict.weakSignal != n.verdict.weakSignal) {
        l.add(n.verdict.weakSignal ? 'ظهرت إشارة ضعيفة' : 'عادت الإشارة طبيعية');
      }
      if (l.isNotEmpty) out[n.sub.id] = l;
    }
    return out;
  }

  static SmartRules rulesOf(AppState state) =>
      SmartRules.fromJson(state.settings['smartRules']);

  static Set<String> favoritesOf(AppState state) {
    final v = state.settings['favoriteSubscribers'];
    return v is List ? {for (final e in v) '$e'} : <String>{};
  }

  /// الفهرس الحالي؛ يُعاد بناؤه فقط عند تغيّر revision أو اليوم أو قواعد الذكاء.
  static SmartIndex of(AppState state, {DateTime? now}) {
    final t = now ?? DateTime.now();
    final key = '${state.revision}|${t.year}${t.month}${t.day}|'
        '${state.settings['smartRules']}';
    final c = _cache;
    if (c != null && identical(_owner, state) && c.key == key) return c;
    final built = build(state, now: t, key: key);
    if (c != null &&
        identical(_owner, state) &&
        state.lastRefreshAt != _baseRefresh) {
      _changes = diff(c.rows, built.rows);
    }
    _baseRefresh = state.lastRefreshAt;
    _cache = built;
    _owner = state;
    return built;
  }

  static double _num(Object? v) =>
      v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

  static String _extra(Map<String, dynamic> raw) {
    final b = StringBuffer();
    for (final e in raw.entries) {
      final k = '${e.key}'.toLowerCase();
      if (!(k.contains('serial') || k.contains('mac') || k.contains('fdt'))) {
        continue;
      }
      final v = e.value;
      if (v is Map) {
        b.write(' ${v['displayValue'] ?? v['name'] ?? ''}');
      } else if (v != null) {
        b.write(' $v');
      }
    }
    return b.toString();
  }

  static SmartIndex build(AppState state, {required DateTime now, String key = ''}) {
    if (SignalCache.isEmpty) SignalCache.load(state.settings['signalCache']);
    final rules = rulesOf(state);
    final favs = favoritesOf(state);
    final prices = state.settings['prices'];
    final ctx = _Ctx(state.suspendedIdSet(), state.debtPromises);
    final rows = <SmartRow>[];
    final seen = <String>{};
    for (final raw in state.subs) {
      final self = raw['self'];
      final id = self is Map ? '${self['id'] ?? ''}'.trim() : '';
      if (id.isNotEmpty && !seen.add(id)) continue;
      rows.add(_row(state, raw, now, rules, favs, prices, ctx));
    }
    return SmartIndex(rows, rules, key);
  }

  static SmartRow _row(AppState state, Map<String, dynamic> raw, DateTime now,
      SmartRules rules, Set<String> favs, Object? prices, _Ctx ctx) {
    final self = raw['self'];
    final selfId = self is Map ? '${self['id'] ?? ''}' : '';
    final s = Subscriber.fromPortal(
      raw,
      suspended: ctx.suspended.contains(selfId),
      debt: state.debtFor(selfId, username: '${raw['username'] ?? ''}'),
    );
    final plan = s.planType.trim();
    if (prices is Map && prices[plan] != null) s.price = _num(prices[plan]);
    final pk = s.portalId.isEmpty ? s.id : s.portalId;
    final sig = SignalCache.of(s.username);
    final reminder = ReminderLog.lastAt(s.id);
    final promise = AppState.promiseIn(ctx.promises, pk);
    final input = SmartInput.fromSubscriber(
      s,
      now: now,
      promiseDay: s.debt > 0 ? promise : null,
      lastReminder: reminder,
      rxDbm: sig?.rxDbm,
      signalAt: sig?.at,
      ontStatus: sig?.status ?? '',
    );
    final verdict = SmartEngine.evaluate(input, rules: rules);
    final fat = state.fatLabel(s.portalId);
    // بيانات الجهاز المحفوظة (FDT/المصنّع/السيريال) تدخل البحث بلا أي طلب شبكة
    final di = state.deviceInfoFor(s.id);
    final text =
        '${s.name} ${s.username} ${s.phone} ${s.deviceName} ${s.ip} $fat '
        '${di.fdt} ${di.vendor} ${di.serial} ${state.deviceKeyCache[s.id] ?? ''} ${_extra(s.raw)}';
    // التطبيع (مرور على كل حرف) هو الجزء الأغلى؛ نعيد استعمال نتيجته لنفس الصف
    // طالما النص الخام لم يتغيّر حرفياً، فلا يتأثر صواب البيانات.
    final cachedHay = _hayCache[raw];
    final String hay;
    if (cachedHay != null && cachedHay.text == text) {
      hay = cachedHay.hay;
    } else {
      hay = ArabicText.normalize(text);
      _hayCache[raw] = _Hay(text, hay);
    }
    return SmartRow(s, verdict, favs.contains(s.id), hay,
        ArabicText.digitsOnly(s.phone), reminder, promise, sig?.rxDbm);
  }

  /// تحديث الصفوف المتأثرة فقط بقراءات ضوئية جديدة (بدون إعادة بناء كل المشتركين).
  /// يرجع عدد الصفوف التي حُدّثت.
  static int applySignals(AppState state, Set<String> usernames) {
    final c = _cache;
    if (c == null || !identical(_owner, state) || usernames.isEmpty) return 0;
    final want = {for (final u in usernames) u.trim().toLowerCase()};
    final now = DateTime.now();
    var n = 0;
    final rows = <SmartRow>[
      for (final r in c.rows)
        if (want.contains(r.sub.username.trim().toLowerCase()))
          () {
            n++;
            final signal = SignalCache.of(r.sub.username);
            final input = SmartInput.fromSubscriber(r.sub, now: now,
                promiseDay: r.promiseDay, lastReminder: r.lastReminder,
                rxDbm: signal?.rxDbm, signalAt: signal?.at, ontStatus: signal?.status ?? '');
            final verdict = SmartEngine.evaluate(input, rules: c.rules);
            return SmartRow(r.sub, verdict, r.favorite, r.haystack, r.phoneDigits,
                r.lastReminder, r.promiseDay, signal?.rxDbm);
          }()
        else
          r
    ];
    if (n > 0) _cache = SmartIndex(rows, c.rules, c.key);
    return n;
  }

  /// عدّادات سريعة للصفحة الرئيسية وشريط الإحصاءات (مرور واحد).
  SmartCounts counts() {
    var online = 0, offline = 0, active = 0, near = 0, expired = 0;
    var debtors = 0, remind = 0, priority = 0, weak = 0, suspended = 0;
    var debtTotal = 0.0, promisesDue = 0, overdue = 0;
    for (final r in rows) {
      final s = r.sub;
      if (r.online) online++;
      if (r.offline) offline++;
      switch (s.status) {
        case SubStatus.active:
          active++;
        case SubStatus.nearEnd:
          near++;
        case SubStatus.expired:
          expired++;
      }
      if (s.debt > 0) {
        debtors++;
        debtTotal += s.debt;
      }
      if (r.verdict.needsReminder) remind++;
      if (r.verdict.inPriority) priority++;
      if (r.verdict.weakSignal) weak++;
      if (s.suspended) suspended++;
      if (r.verdict.promiseDue) promisesDue++;
      if (r.verdict.overdueDebt) overdue++;
    }
    return SmartCounts(
      total: rows.length,
      online: online,
      offline: offline,
      active: active,
      nearEnd: near,
      expired: expired,
      debtors: debtors,
      debtTotal: debtTotal,
      needReminder: remind,
      priority: priority,
      weakSignal: weak,
      suspended: suspended,
      promisesDue: promisesDue,
      overdueDebts: overdue,
    );
  }
}

class SmartCounts {
  final int total,
      online,
      offline,
      active,
      nearEnd,
      expired,
      debtors,
      needReminder,
      priority,
      weakSignal,
      suspended,
      promisesDue,
      overdueDebts;
  final double debtTotal;
  const SmartCounts({
    required this.total,
    required this.online,
    required this.offline,
    required this.active,
    required this.nearEnd,
    required this.expired,
    required this.debtors,
    required this.debtTotal,
    required this.needReminder,
    required this.priority,
    required this.weakSignal,
    required this.suspended,
    required this.promisesDue,
    required this.overdueDebts,
  });
}
