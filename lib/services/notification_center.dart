import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../core/trusted_clock.dart';

/// نوع الحدث (للإعدادات والفلترة والتجميع). غير نوع الهدف [NotifKind].
enum NotifType {
  ticket('تذاكر الصيانة', true),
  fat('أعطال الفات', true),
  finance('العمليات المالية', true),
  external('التفعيل الخارجي', true),
  expired('انتهاء الاشتراك', true),
  nearEnd('قرب انتهاء الاشتراك', true),
  suspended('إيقاف واستئناف المشتركين', true),
  offline('انقطاع مشترك', false),
  weakSignal('إشارة ضوئية ضعيفة', true),
  promise('وعود التسديد', true),
  overdue('ديون متأخرة', true),
  wallet('رصيد المحفظة', true),
  sync('حالة المزامنة', true);

  const NotifType(this.label, this.defaultOn);
  final String label;
  final bool defaultOn;

  static NotifType? byName(Object? n) {
    for (final t in values) {
      if (t.name == '$n') return t;
    }
    return null;
  }

  /// هل النوع مفعّل بالإعدادات (الافتراضي حسب النوع).
  static bool enabled(Object? savedMap, NotifType t) {
    if (savedMap is Map && savedMap[t.name] is bool) {
      return savedMap[t.name] as bool;
    }
    return t.defaultOn;
  }
}

/// نوع الهدف الذي يفتحه الإشعار (روابط عميقة داخلية).
enum NotifKind { subscriber, operation, ticket, issue, group }

/// رابط عميق بمعرّف ثابت: لا يعتمد على موضع العنصر بالقائمة ولا على نص الإشعار.
/// [refs] للإشعار المجمّع (مثلاً مشتركو فات انقطع)؛ [ref] للعنصر المفرد.
@immutable
class NotifLink {
  const NotifLink(this.kind, this.ref, {this.refs = const []});

  final NotifKind kind;
  final String ref;
  final List<String> refs;

  Map<String, dynamic> toJson() =>
      {'k': kind.name, 'r': ref, if (refs.isNotEmpty) 'g': refs};

  static NotifLink? fromJson(Object? v) {
    if (v is! Map) return null;
    final k = NotifKind.values.where((e) => e.name == '${v['k']}');
    if (k.isEmpty) return null;
    final g = v['g'];
    return NotifLink(k.first, '${v['r'] ?? ''}',
        refs: g is List ? g.map((e) => '$e').toList() : const []);
  }

  /// مفتاح ثابت للحدث نفسه (يمنع تكرار سجلين لنفس الحدث).
  String get key => '${kind.name}:$ref';
}

/// حالة الهدف الآن (تُحسب عند الفتح لا عند الإنشاء، فلا تُحذف سجلات الإشعارات).
enum TargetState {
  /// الحدث موجود وما زال يحتاج انتباه.
  open,

  /// الحدث انتهى/انحلّت المشكلة؛ يُعرض بحالته الحالية.
  resolved,

  /// الهدف لم يعد موجوداً.
  gone,
}

class NotifRecord {
  NotifRecord({
    required this.id,
    required this.link,
    required this.title,
    required this.body,
    required this.at,
    this.occurredAt,
    this.read = false,
    this.type = NotifType.finance,
  });

  final String id;
  NotifType type;
  NotifLink link;
  String title;
  String body;

  /// لحظة اكتشاف التطبيق/السيرفر للحدث أول مرة (UTC، بساعة السيرفر). لا تتغير عند المزامنة.
  DateTime at;

  /// لحظة وقوع الحدث نفسه إن عُرفت من مصدره (إنشاء التذكرة مثلاً)، وإلا null.
  DateTime? occurredAt;
  bool read;

  /// الوقت المعروض: وقوع الحدث إن عُرف، وإلا لحظة اكتشافه.
  DateTime get eventTime => occurredAt ?? at;

  Map<String, dynamic> toJson() => {
        'id': id,
        'l': link.toJson(),
        't': title,
        'b': body,
        'at': at.toUtc().toIso8601String(),
        if (occurredAt != null) 'oc': occurredAt!.toUtc().toIso8601String(),
        'rd': read,
        'ty': type.name,
      };

  static NotifRecord? fromJson(Object? v) {
    if (v is! Map) return null;
    final link = NotifLink.fromJson(v['l']);
    final at = DateTime.tryParse('${v['at'] ?? ''}');
    final occurred = DateTime.tryParse('${v['oc'] ?? ''}');
    final id = '${v['id'] ?? ''}';
    if (link == null || at == null || id.isEmpty) return null;
    return NotifRecord(
      id: id,
      link: link,
      title: '${v['t'] ?? ''}',
      body: '${v['b'] ?? ''}',
      at: at.toUtc(),
      occurredAt: occurred?.toUtc(),
      read: v['rd'] == true,
      type: NotifType.byName(v['ty']) ?? NotifType.finance,
    );
  }
}

/// مصدر الحقيقة الحالية للأهداف (تنفّذه AppState، وتستبدله الاختبارات).
abstract class NotifLookup {
  bool subscriberExists(String ref);
  bool operationExists(String ref);

  /// null = التذكرة غير معروفة محلياً.
  String? ticketStatus(String ref);

  /// هل ما زالت مشكلة الفات/العطل قائمة؟
  bool issueActive(String ref);
}

class NotifResolver {
  const NotifResolver._();

  static TargetState resolve(NotifLink l, NotifLookup lookup) {
    switch (l.kind) {
      case NotifKind.subscriber:
        return lookup.subscriberExists(l.ref) ? TargetState.open : TargetState.gone;
      case NotifKind.operation:
        return lookup.operationExists(l.ref) ? TargetState.open : TargetState.gone;
      case NotifKind.ticket:
        final s = lookup.ticketStatus(l.ref);
        if (s == null) return TargetState.gone;
        return s.toLowerCase() == 'closed' ? TargetState.resolved : TargetState.open;
      case NotifKind.issue:
        return lookup.issueActive(l.ref) ? TargetState.open : TargetState.resolved;
      case NotifKind.group:
        final alive = l.refs.where(lookup.subscriberExists).toList();
        return alive.isEmpty ? TargetState.gone : TargetState.open;
    }
  }

  /// المعرّفات الحيّة فقط للإشعار المجمّع (لقائمة المشتركين المفلترة).
  static List<String> liveRefs(NotifLink l, NotifLookup lookup) =>
      l.refs.where(lookup.subscriberExists).toList();

  static String stateText(TargetState s) => switch (s) {
        TargetState.open => 'لسا يحتاج انتباه',
        TargetState.resolved => 'انحلّت أو انتهت',
        TargetState.gone => 'هذا الحدث ما عاد متوفر',
      };
}

/// سجل الإشعارات داخل التطبيق: يبقى حتى لو انحلّت المشكلة، ويُحفظ مع الإعدادات.
class NotificationCenter extends ChangeNotifier {
  NotificationCenter({this.maxItems = 200, this.persist});

  final int maxItems;

  /// يُستدعى بعد كل تغيير لحفظ القائمة (تربطه AppState بالإعدادات).
  Future<void> Function(List<Map<String, dynamic>> json)? persist;

  final List<NotifRecord> _items = [];

  /// معرّف سجل ضغطه المستخدم من إشعار النظام قبل جاهزية الواجهة (تشغيل بارد/قفل).
  String? pendingOpenId;

  /// طلب فتح سجل (من ضغط إشعار النظام): تلتقطه الواجهة الجاهزة بعد التحقق من الهوية.
  void requestOpen(String id) {
    pendingOpenId = id;
    notifyListeners();
  }

  /// يأخذ الطلب المعلّق مرة واحدة فقط.
  String? takePending() {
    final id = pendingOpenId;
    pendingOpenId = null;
    return id;
  }

  List<NotifRecord> get items => List.unmodifiable(_items);
  int get unreadCount => _items.where((e) => !e.read).length;

  NotifRecord? byId(String id) {
    for (final e in _items) {
      if (e.id == id) return e;
    }
    return null;
  }

  void load(Object? raw) {
    _items.clear();
    if (raw is List) {
      for (final e in raw) {
        final r = NotifRecord.fromJson(e);
        if (r != null) _items.add(r);
      }
    }
    _items.sort((a, b) => b.eventTime.compareTo(a.eventTime));
    notifyListeners();
  }

  List<Map<String, dynamic>> toJson() => _items.map((e) => e.toJson()).toList();

  /// يسجّل إشعاراً. الحدث نفسه (نفس الرابط ونفس [eventKey]) يحدّث نصه ولا يكرّره،
  /// ويبقى وقته الأصلي: المزامنة المتكررة لا تحرّك الإشعار للأعلى ولا تغيّر ساعته.
  /// [at] لحظة الاكتشاف (الافتراضي وقت السيرفر الموثوق الآن)، و[occurredAt] لحظة وقوع
  /// الحدث إن كان مصدره يعرفها.
  NotifRecord record({
    required NotifLink link,
    required String title,
    required String body,
    String eventKey = '',
    NotifType type = NotifType.finance,
    DateTime? at,
    DateTime? occurredAt,
  }) {
    final id = _idFor(link, title, eventKey);
    final detected = (at ?? TrustedClock.now()).toUtc();
    final old = byId(id);
    if (old != null) {
      final changed = old.body != body;
      old
        ..link = link
        ..title = title
        ..body = body
        ..type = type;
      // وقوع الحدث يُملأ مرة إن لم يكن معروفاً، ولا يُستبدل بعدها.
      old.occurredAt ??= occurredAt?.toUtc();
      // نص تغيّر فعلاً (مشتركون جدد بنفس العطل): يعود غير مقروء بوقته الأصلي.
      if (changed) old.read = false;
      _items.sort((a, b) => b.eventTime.compareTo(a.eventTime));
    } else {
      _items.add(NotifRecord(
          id: id,
          link: link,
          title: title,
          body: body,
          at: detected,
          occurredAt: occurredAt?.toUtc(),
          type: type));
      _items.sort((a, b) => b.eventTime.compareTo(a.eventTime));
      if (_items.length > maxItems) _items.removeRange(maxItems, _items.length);
    }
    _changed();
    return _items.firstWhere((e) => e.id == id, orElse: () => old!);
  }

  static String _idFor(NotifLink l, String title, String eventKey) {
    final raw = '${l.key}|$title|$eventKey';
    var h = 0x811c9dc5;
    for (final c in utf8.encode(raw)) {
      h = ((h ^ c) * 0x01000193) & 0xffffffff;
    }
    return 'n${h.toRadixString(16)}';
  }

  /// هل هذا الحدث مسجّل مسبقاً (نفس الرابط والعنوان والمفتاح)؟ لمنع التكرار.
  bool exists(NotifLink link, String title, String eventKey) =>
      byId(_idFor(link, title, eventKey)) != null;

  void markRead(String id) {
    final r = byId(id);
    if (r == null || r.read) return;
    r.read = true;
    _changed();
  }

  void markAllRead() {
    var any = false;
    for (final e in _items) {
      if (!e.read) {
        e.read = true;
        any = true;
      }
    }
    if (any) _changed();
  }

  void _changed() {
    notifyListeners();
    final p = persist;
    if (p != null) {
      try {
        p(toJson()).ignore();
      } catch (_) {}
    }
  }
}

/// حمولة إشعار النظام: «sync:…» لتحديث المجال، واختيارياً «|nc:<id>» لفتح السجل.
class NotifPayload {
  const NotifPayload._();

  static String build(String sync, String? recordId) =>
      recordId == null ? sync : '$sync|nc:$recordId';

  static String syncPart(String? payload) =>
      payload == null ? '' : payload.split('|').first;

  static String? recordId(String? payload) {
    if (payload == null) return null;
    for (final p in payload.split('|')) {
      if (p.startsWith('nc:') && p.length > 3) return p.substring(3);
    }
    return null;
  }
}
