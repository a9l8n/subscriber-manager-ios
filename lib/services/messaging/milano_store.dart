import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'gateway_models.dart';
import 'milano_catalog.dart';
import 'outbox.dart';
import 'rules_engine.dart';

/// تخزين ملف مركز الواتساب (منفصل عن إعدادات التطبيق حتى لا يثقل حفظها).
/// ما يحتوي المفتاح أبداً — المفتاح بالـ Secure Storage فقط.
abstract class MilanoPersistence {
  Future<Map<String, dynamic>?> read();
  Future<void> write(Map<String, dynamic> data);
}

class MemoryMilanoPersistence implements MilanoPersistence {
  Map<String, dynamic>? data;
  int writes = 0;
  @override
  Future<Map<String, dynamic>?> read() async =>
      data == null ? null : jsonDecode(jsonEncode(data)) as Map<String, dynamic>;
  @override
  Future<void> write(Map<String, dynamic> d) async {
    writes++;
    data = jsonDecode(jsonEncode(d)) as Map<String, dynamic>;
  }
}

/// ملف JSON بمجلد دعم التطبيق؛ الكتابة ذرية (ملف مؤقت ثم إعادة تسمية) فما يتلف عند الإغلاق المفاجئ.
class FileMilanoPersistence implements MilanoPersistence {
  Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}/milano_connect.json');
  }

  @override
  Future<Map<String, dynamic>?> read() async {
    try {
      final f = await _file();
      if (!await f.exists()) return null;
      final v = jsonDecode(await f.readAsString());
      return v is Map ? Map<String, dynamic>.from(v) : null;
    } catch (_) {
      return null; // ملف تالف: نبدأ بالقيم الافتراضية الآمنة (كل شي متوقف)
    }
  }

  @override
  Future<void> write(Map<String, dynamic> data) async {
    final f = await _file();
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(data), flush: true);
    await tmp.rename(f.path);
  }
}

/// وضع الإرسال العام. الافتراضي يدوي؛ التلقائي يُفعَّل يدوياً فقط. «متوقف» = لا تُبنى رسائل أبداً
/// (الإلغاء والمزامنة يستمرون).
enum SendMode { manual, auto, dryRun, off }

/// سيرفر MILANO Connect Gateway (حاسبة البيت/العمل). سيرفر واحد فقط «رئيسي» يرسل فعلاً؛
/// «الاحتياطي» للمراقبة واختبار الاتصال فقط — لا تحويل تلقائي بالمرحلة الحالية.
class GatewayServer {
  final String id, name, url, role; // role: primary | backup | off
  /// العنوان الثاني لنفس السيرفر (مثلاً Tailscale HTTPS بجانب عنوان LAN). فارغ = غير مستعمل.
  final String altUrl;
  /// آخر مسار نجح: 'url' أو 'alt'.
  final String lastGood;
  const GatewayServer(this.id, this.name, this.url, this.role,
      {this.altUrl = '', this.lastGood = 'url'});
  GatewayServer copyWith(
          {String? name, String? url, String? role, String? altUrl, String? lastGood}) =>
      GatewayServer(id, name ?? this.name, url ?? this.url, role ?? this.role,
          altUrl: altUrl ?? this.altUrl, lastGood: lastGood ?? this.lastGood);
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'url': url,
        'role': role,
        if (altUrl.isNotEmpty) 'altUrl': altUrl,
        if (altUrl.isNotEmpty) 'lastGood': lastGood,
      };
  static GatewayServer? fromJson(Object? v) {
    if (v is! Map || '${v['id'] ?? ''}'.isEmpty) return null;
    final role = '${v['role']}';
    return GatewayServer('${v['id']}', '${v['name'] ?? ''}', '${v['url'] ?? ''}',
        const {'primary', 'backup', 'off'}.contains(role) ? role : 'off',
        altUrl: '${v['altUrl'] ?? ''}',
        lastGood: '${v['lastGood']}' == 'alt' ? 'alt' : 'url');
  }
}

/// قيد بسجل التواصل.
class CommEntry {
  final DateTime at;
  final String eventType, channel, status, note;

  /// channel: gateway | manual | dry | local
  const CommEntry(this.at, this.eventType, this.channel, this.status, [this.note = '']);

  Map<String, dynamic> toJson() => {
        'at': at.toUtc().toIso8601String(),
        't': eventType,
        'c': channel,
        's': status,
        if (note.isNotEmpty) 'n': note,
      };

  static CommEntry? fromJson(Object? v) {
    if (v is! Map) return null;
    final at = DateTime.tryParse('${v['at'] ?? ''}');
    if (at == null) return null;
    return CommEntry(at, '${v['t'] ?? ''}', '${v['c'] ?? ''}', '${v['s'] ?? ''}',
        '${v['n'] ?? ''}');
  }
}

/// نسخة قالب لنوع حدث.
class TemplateVariant {
  final String id, name, text;
  const TemplateVariant(this.id, this.name, this.text);
  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'text': text};
}

/// كل بيانات مركز الواتساب المحلية. الحفظ مؤجل قليلاً ويُجمع بكتابة واحدة.
class MilanoStore {
  final MilanoPersistence persistence;
  final Duration debounce;
  MilanoStore(this.persistence, {this.debounce = const Duration(milliseconds: 400)});

  static const commPerSubscriber = 60;
  static const handledMax = 6000;
  static const historyPerSubscriber = 20;

  // ── الإعدادات ──
  List<GatewayServer> servers = [];

  GatewayServer? get primary {
    for (final s in servers) {
      if (s.role == 'primary') return s;
    }
    return null;
  }

  /// عنوان السيرفر الرئيسي (توافق مع النسخة السابقة: سيرفر واحد).
  String get serverUrl => primary?.url ?? '';
  set serverUrl(String v) {
    final p = primary;
    if (p != null) {
      servers = [for (final s in servers) s.id == p.id ? s.copyWith(url: v) : s];
    } else {
      servers = [...servers, GatewayServer('main', 'الحاسبة الرئيسية', v, 'primary')];
    }
  }

  /// ساعات الهدوء العامة (بتوقيت بغداد، دقائق من منتصف الليل). الرسائل داخلها تتأجل لنهايتها.
  bool quietEnabled = true;
  int quietStart = 22 * 60, quietEnd = 9 * 60;

  /// تذكيرات أُرسلت عبر السيرفر تنتظر تأكيد الإرسال الفعلي: eventId → subscriberId.
  final Map<String, String> reminderWatch = {};
  SendMode sendMode = SendMode.manual;
  bool emergencyStop = false;
  DateTime? emergencyAt;

  Map<String, RuleConfig> rules = MilanoCatalog.defaultRules();

  /// eventType → (النسخة الفعالة، النسخ). «default» افتراضية افتراضياً ولا تُحفظ.
  final Map<String, String> activeTemplate = {};
  final Map<String, List<TemplateVariant>> variants = {};

  final Map<String, Consent> consents = {};
  final Map<String, List<Map<String, dynamic>>> consentHistory = {};
  final Set<String> stopped = {};

  /// subscriberId → {rev, fp, at, exp, debt}
  final Map<String, Map<String, dynamic>> revisions = {};

  /// eventId → وقت المعالجة (مرسلة/محاكاة/ملغاة/أُرسلت يدوياً)
  final Map<String, String> handled = {};

  final Map<String, List<CommEntry>> comm = {};
  List<Map<String, dynamic>> outboxOps = [];

  /// رسائل عمليات (تسديد/تجديد/دين) تنتظر المراجعة — تنحفظ حتى ما تضيع بإغلاق التطبيق.
  List<Map<String, dynamic>> opReview = [];
  int rulesDocVersion = 0, templatesDocVersion = 0;
  DateTime? lastFlushAt, lastFullSyncAt, lastConfirmedSyncAt;

  Timer? _t;
  Future<void>? _writing;
  bool _dirty = false;

  Future<void> load() async {
    final j = await persistence.read();
    if (j == null) return;
    final sv = j['servers'];
    if (sv is List) {
      servers = sv.map(GatewayServer.fromJson).whereType<GatewayServer>().toList();
    } else if ('${j['serverUrl'] ?? ''}'.isNotEmpty) {
      serverUrl = '${j['serverUrl']}';
    }
    // سيرفر رئيسي واحد فقط مهما كان الملف
    var seen = false;
    final fixed = <GatewayServer>[];
    for (final s in servers) {
      if (s.role == 'primary' && seen) {
        fixed.add(s.copyWith(role: 'backup'));
      } else {
        if (s.role == 'primary') seen = true;
        fixed.add(s);
      }
    }
    servers = fixed;
    quietEnabled = j['quietEnabled'] != false;
    if (j['quietStart'] is num) quietStart = (j['quietStart'] as num).toInt().clamp(0, 1439);
    if (j['quietEnd'] is num) quietEnd = (j['quietEnd'] as num).toInt().clamp(0, 1439);
    final rw = j['reminderWatch'];
    if (rw is Map) rw.forEach((k, v) => reminderWatch['$k'] = '$v');
    sendMode = SendMode.values
        .firstWhere((m) => m.name == j['sendMode'], orElse: () => SendMode.manual);
    emergencyStop = j['emergencyStop'] == true;
    emergencyAt = DateTime.tryParse('${j['emergencyAt'] ?? ''}');
    final r = j['rules'];
    if (r is Map) {
      final base = MilanoCatalog.defaultRules();
      r.forEach((k, v) {
        if (v is Map && base.containsKey(k)) {
          base['$k'] = RuleConfig.fromJson(Map<String, dynamic>.from(v), eventType: '$k');
        }
      });
      rules = base;
    }
    final at = j['activeTemplate'];
    if (at is Map) at.forEach((k, v) => activeTemplate['$k'] = '$v');
    final vs = j['variants'];
    if (vs is Map) {
      vs.forEach((k, v) {
        if (v is List) {
          variants['$k'] = [
            for (final e in v.whereType<Map>())
              TemplateVariant('${e['id']}', '${e['name'] ?? ''}', '${e['text'] ?? ''}')
          ];
        }
      });
    }
    final cs = j['consents'];
    if (cs is Map) cs.forEach((k, v) => consents['$k'] = Consent.fromJson(v));
    final ch = j['consentHistory'];
    if (ch is Map) {
      ch.forEach((k, v) {
        if (v is List) {
          consentHistory['$k'] = [for (final e in v.whereType<Map>()) Map<String, dynamic>.from(e)];
        }
      });
    }
    final st = j['stopped'];
    if (st is List) stopped.addAll(st.map((e) => '$e'));
    final rv = j['revisions'];
    if (rv is Map) {
      rv.forEach((k, v) {
        if (v is Map) revisions['$k'] = Map<String, dynamic>.from(v);
      });
    }
    final h = j['handled'];
    if (h is Map) h.forEach((k, v) => handled['$k'] = '$v');
    final cm = j['comm'];
    if (cm is Map) {
      cm.forEach((k, v) {
        if (v is List) {
          comm['$k'] = v.map(CommEntry.fromJson).whereType<CommEntry>().toList();
        }
      });
    }
    final ob = j['outbox'];
    if (ob is List) {
      outboxOps = [for (final e in ob.whereType<Map>()) Map<String, dynamic>.from(e)];
    }
    final orv = j['opReview'];
    if (orv is List) {
      opReview = [for (final e in orv.whereType<Map>()) Map<String, dynamic>.from(e)];
    }
    rulesDocVersion = j['rulesDocVersion'] is num ? (j['rulesDocVersion'] as num).toInt() : 0;
    templatesDocVersion =
        j['templatesDocVersion'] is num ? (j['templatesDocVersion'] as num).toInt() : 0;
    lastFlushAt = DateTime.tryParse('${j['lastFlushAt'] ?? ''}');
    lastConfirmedSyncAt = DateTime.tryParse('${j['lastConfirmedSyncAt'] ?? ''}');
    lastFullSyncAt = DateTime.tryParse('${j['lastFullSyncAt'] ?? ''}');
  }

  Map<String, dynamic> toJson() => {
        'v': 1,
        'servers': [for (final s in servers) s.toJson()],
        'quietEnabled': quietEnabled,
        'quietStart': quietStart,
        'quietEnd': quietEnd,
        'reminderWatch': reminderWatch,
        'sendMode': sendMode.name,
        'emergencyStop': emergencyStop,
        if (emergencyAt != null) 'emergencyAt': emergencyAt!.toUtc().toIso8601String(),
        'rules': {for (final e in rules.entries) e.key: e.value.toJson()},
        'activeTemplate': activeTemplate,
        'variants': {
          for (final e in variants.entries) e.key: [for (final v in e.value) v.toJson()]
        },
        'consents': {for (final e in consents.entries) e.key: e.value.toJson()},
        'consentHistory': consentHistory,
        'stopped': stopped.toList(),
        'revisions': revisions,
        'handled': handled,
        'comm': {
          for (final e in comm.entries) e.key: [for (final c in e.value) c.toJson()]
        },
        'outbox': outboxOps,
        'opReview': opReview,
        'rulesDocVersion': rulesDocVersion,
        'templatesDocVersion': templatesDocVersion,
        if (lastFlushAt != null) 'lastFlushAt': lastFlushAt!.toUtc().toIso8601String(),
        if (lastConfirmedSyncAt != null) 'lastConfirmedSyncAt': lastConfirmedSyncAt?.toUtc().toIso8601String(),
        if (lastFullSyncAt != null) 'lastFullSyncAt': lastFullSyncAt!.toUtc().toIso8601String(),
      };

  /// حفظ مؤجل يجمع التغييرات المتتالية بكتابة وحدة.
  void save() {
    _dirty = true;
    _t?.cancel();
    _t = Timer(debounce, () => unawaited(flushNow()));
  }

  Future<void> flushNow() async {
    _t?.cancel();
    _t = null;
    while (_writing != null) {
      await _writing;
    }
    if (!_dirty) return;
    _dirty = false;
    final w = persistence.write(toJson());
    _writing = w;
    try {
      await w;
    } finally {
      _writing = null;
    }
  }

  void dispose() => _t?.cancel();

  // ── الموافقة ──
  Consent consentOf(String id) => consents[id] ?? Consent.unknown;

  /// تسجيل موافقة/رفض/إلغاء بتاريخها ومصدرها (يبقى أثرها بالسجل حتى بعد التغيير).
  void setConsent(String id, Consent c) {
    consents[id] = c;
    final h = consentHistory.putIfAbsent(id, () => []);
    h.insert(0, {...c.toJson(), 'at': (c.at ?? DateTime.now()).toUtc().toIso8601String()});
    if (h.length > historyPerSubscriber) h.removeRange(historyPerSubscriber, h.length);
    save();
  }

  // ── سجل التواصل ──
  void log(String subscriberId, CommEntry e) {
    final l = comm.putIfAbsent(subscriberId, () => []);
    l.insert(0, e);
    if (l.length > commPerSubscriber) l.removeRange(commPerSubscriber, l.length);
    save();
  }

  List<CommEntry> commOf(String id) => comm[id] ?? const [];

  // ── الأحداث المعالَجة ──
  void markHandled(String eventId, DateTime now) {
    handled[eventId] = now.toUtc().toIso8601String();
    if (handled.length > handledMax) _pruneHandled(now);
    save();
  }

  /// يحذف أقدم المعالَج بعد 45 يوم (أبعد من أي نافذة إرسال)، ثم الأقدم إن بقي فوق الحد.
  void _pruneHandled(DateTime now) {
    final cutoff = now.subtract(const Duration(days: 45));
    handled.removeWhere((_, v) => (DateTime.tryParse(v) ?? now).isBefore(cutoff));
    if (handled.length > handledMax) {
      final sorted = handled.entries.toList()..sort((a, b) => a.value.compareTo(b.value));
      for (final e in sorted.take(handled.length - handledMax)) {
        handled.remove(e.key);
      }
    }
  }

  // ── القوالب ──
  /// نص القالب الفعال للنوع. الافتراضي = نص المستخدم القديم المخصص إن وجد، وإلا نص الكتالوج.
  String templateText(String type, {Map<String, dynamic>? legacy}) {
    final active = activeTemplate[type];
    if (active != null && active != 'default') {
      for (final v in variants[type] ?? const <TemplateVariant>[]) {
        if (v.id == active) return v.text;
      }
    }
    return defaultTemplate(type, legacy: legacy);
  }

  static String defaultTemplate(String type, {Map<String, dynamic>? legacy}) {
    final k = MilanoCatalog.byType[type];
    if (k == null) return '';
    final lk = k.legacyKey;
    final custom = lk == null || legacy == null ? '' : '${legacy[lk] ?? ''}'.trim();
    // القالب القديم (للتذكير قبل الانتهاء) يخص «قبل الانتهاء» فقط؛ بعده يبقى نص الكتالوج.
    return custom.isNotEmpty ? custom : k.defaultText;
  }
}

/// تخزين الـ Outbox داخل نفس ملف المركز (يُحفظ مع باقي البيانات).
class StoreOutbox implements OutboxStore {
  final MilanoStore s;
  StoreOutbox(this.s);
  @override
  Future<List<Map<String, dynamic>>> load() async =>
      [for (final o in s.outboxOps) Map<String, dynamic>.from(o)];
  @override
  Future<void> save(List<Map<String, dynamic>> ops) async {
    s.outboxOps = [for (final o in ops) Map<String, dynamic>.from(o)];
    s.save();
  }
}
