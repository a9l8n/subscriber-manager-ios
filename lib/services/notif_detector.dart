import 'notification_center.dart';

/// لقطة مشترك واحدة بوقت المزامنة. أعلام جاهزة تُحسب عند البناء، فيقارن المحرك لقطتين فقط.
class SubSnap {
  const SubSnap({
    required this.id,
    required this.name,
    this.active = true,
    this.expired = false,
    this.nearEnd = false,
    this.suspended = false,
    this.online = true,
    this.weak = false,
    this.expiresIso = '',
  });

  final String id;
  final String name;
  final bool active;
  final bool expired;
  final bool nearEnd;
  final bool suspended;
  final bool online;

  /// إشارة ضعيفة أو سيئة بقراءة فعلية (null = لا قراءة، فلا إنذار).
  final bool weak;
  final String expiresIso;

  Map<String, dynamic> toJson() => {
        'n': name,
        'a': active,
        'x': expired,
        'ne': nearEnd,
        's': suspended,
        'o': online,
        'w': weak,
        'e': expiresIso,
      };

  static SubSnap? fromJson(String id, Object? v) {
    if (v is! Map) return null;
    return SubSnap(
      id: id,
      name: '${v['n'] ?? ''}',
      active: v['a'] != false,
      expired: v['x'] == true,
      nearEnd: v['ne'] == true,
      suspended: v['s'] == true,
      online: v['o'] != false,
      weak: v['w'] == true,
      expiresIso: '${v['e'] ?? ''}',
    );
  }
}

/// حدث مكتشف جاهز للإرسال: إما مفرد (مشترك واحد) أو مجمّع (عدة مشتركين بنفس الحدث).
class ChangeEvent {
  const ChangeEvent({
    required this.type,
    required this.link,
    required this.title,
    required this.body,
    required this.key,
    this.bucket = '',
    this.ids = const [],
  });

  final NotifType type;
  final NotifLink link;
  final String title;
  final String body;

  /// مفتاح ثابت للحدث لمنع تكراره عبر المزامنات.
  final String key;

  /// نوع الحدث نفسه (مثلاً «قرّب ينتهي اشتراكهم») + المشتركون المعنيون: لمنع تكرار نفس
  /// المشتركين بنفس اليوم حتى لو تغيّر عدد المجموعة بين مزامنة وأخرى.
  final String bucket;
  final List<String> ids;
}

/// مرشّح «مرة لكل مشترك بنفس اليوم» لكل نوع حدث: يمنع تكرار إشعار الديون/قرب الانتهاء/الإشارة
/// عند كل مزامنة حتى لو تغيّر عدد المجموعة. الحالة قابلة للحفظ (تنجو من إعادة التشغيل).
class SeenToday {
  SeenToday(this.day, Map<String, Set<String>> seen) : _seen = seen;

  final String day;
  final Map<String, Set<String>> _seen;

  factory SeenToday.load(Object? raw, String day) {
    final m = <String, Set<String>>{};
    if (raw is Map && raw['d'] == day && raw['b'] is Map) {
      (raw['b'] as Map).forEach((k, v) {
        if (v is List) m['$k'] = {for (final x in v) '$x'};
      });
    }
    return SeenToday(day, m);
  }

  Map<String, dynamic> toJson() => {
        'd': day,
        'b': {for (final e in _seen.entries) e.key: e.value.toList()..sort()},
      };

  /// يرجع الأحداث الجديدة فقط (فيها مشترك واحد على الأقل ما انبلّغ عنه اليوم بنفس النوع).
  List<ChangeEvent> filter(List<ChangeEvent> events) {
    final out = <ChangeEvent>[];
    for (final e in events) {
      if (e.bucket.isEmpty || e.ids.isEmpty) {
        out.add(e);
        continue;
      }
      final s = _seen.putIfAbsent(e.bucket, () => <String>{});
      if (e.ids.every(s.contains)) continue;
      s.addAll(e.ids);
      out.add(e);
    }
    return out;
  }
}

/// محرك اكتشاف التغييرات بين لقطتين (بلا شبكة ولا Flutter، فيُختبر بدقة).
class ChangeDetector {
  const ChangeDetector._();

  /// أقل عدد مشتركين بنفس الحدث ليُجمَّع بإشعار واحد.
  static const groupMin = 2;

  static String dayKey(DateTime d) => _day(d);

  static String _day(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// [prev] null أو فارغ = أول تحميل: لا أحداث (نسجّل الأساس فقط، لا إشعارات وهمية).
  /// المشترك الجديد (غير موجود بالسابقة) لا يُعدّ تغييراً.
  static List<ChangeEvent> diff({
    required Map<String, SubSnap>? prev,
    required List<SubSnap> cur,
    required DateTime now,
    Map<String, String> promisesDue = const {},
    Map<String, String> overdue = const {},
  }) {
    if (prev == null || prev.isEmpty) return const [];
    final day = _day(now);
    final out = <ChangeEvent>[];

    void emit(NotifType type, String what, List<SubSnap> list, String stamp(SubSnap s)) {
      if (list.isEmpty) return;
      if (list.length >= groupMin) {
        final ids = list.map((e) => e.id).toList()..sort();
        out.add(ChangeEvent(
          type: type,
          link: NotifLink(NotifKind.group, '${type.name}:$day', refs: ids),
          title: '${list.length} مشتركين $what',
          body: _names(list.map((e) => e.name).toList()),
          key: '${type.name}|g|$day|${ids.length}|${ids.first}',
          bucket: '${type.name}:$what',
          ids: ids,
        ));
      } else {
        final s = list.first;
        out.add(ChangeEvent(
          type: type,
          link: NotifLink(NotifKind.subscriber, s.id),
          title: '${s.name.isEmpty ? 'مشترك' : s.name} $what',
          body: 'اضغط لفتح بطاقته',
          key: '${type.name}|${s.id}|${stamp(s)}',
          bucket: '${type.name}:$what',
          ids: [s.id],
        ));
      }
    }

    final expired = <SubSnap>[],
        near = <SubSnap>[],
        susp = <SubSnap>[],
        resumed = <SubSnap>[],
        off = <SubSnap>[],
        back = <SubSnap>[],
        weak = <SubSnap>[],
        okSignal = <SubSnap>[];
    for (final c in cur) {
      final p = prev[c.id];
      if (p == null) continue;
      if (!p.expired && c.expired) expired.add(c);
      if (!p.nearEnd && !p.expired && !c.expired && c.nearEnd) near.add(c);
      if (!p.suspended && c.suspended) susp.add(c);
      if (p.suspended && !c.suspended) resumed.add(c);
      if (p.online && !c.online && c.active && !c.suspended && !c.expired) {
        off.add(c);
      }
      if (!p.online && c.online && c.active && !c.suspended && !c.expired) {
        back.add(c);
      }
      if (!p.weak && c.weak) weak.add(c);
      if (p.weak && !c.weak) okSignal.add(c);
    }
    emit(NotifType.expired, 'انتهى اشتراكهم', expired, (s) => s.expiresIso);
    near.sort((a, b) => a.name.compareTo(b.name));
    emit(NotifType.nearEnd, 'قرّب ينتهي اشتراكهم', near, (s) => s.expiresIso);
    emit(NotifType.suspended, 'انوقفوا مؤقتاً', susp, (s) => day);
    emit(NotifType.suspended, 'رجعوا شغّالين', resumed, (s) => 'r$day');
    emit(NotifType.offline, 'انقطعوا', off, (s) => day);
    emit(NotifType.offline, 'رجعوا متصلين', back, (s) => 'b$day');
    emit(NotifType.weakSignal, 'إشارتهم الضوئية ضعيفة', weak, (s) => day);
    emit(NotifType.weakSignal, 'رجعت إشارتهم طبيعية', okSignal, (s) => 'k$day');

    void timeBased(NotifType type, String what, Map<String, String> m) {
      if (m.isEmpty) return;
      final ids = m.keys.toList()..sort();
      if (ids.length >= groupMin) {
        out.add(ChangeEvent(
          type: type,
          link: NotifLink(NotifKind.group, '${type.name}:$day', refs: ids),
          title: '${ids.length} مشتركين $what',
          body: _names(ids.map((i) => m[i] ?? '').toList()),
          key: '${type.name}|g|$day|${ids.length}|${ids.first}',
          bucket: '${type.name}:$what',
          ids: ids,
        ));
      } else {
        final id = ids.first;
        final n = m[id] ?? '';
        out.add(ChangeEvent(
          type: type,
          link: NotifLink(NotifKind.subscriber, id),
          title: '${n.isEmpty ? 'مشترك' : n} $what',
          body: 'اضغط لفتح بطاقته',
          key: '${type.name}|$id|$day',
          bucket: '${type.name}:$what',
          ids: [id],
        ));
      }
    }

    timeBased(NotifType.promise, 'حان موعد وعد تسديدهم', promisesDue);
    timeBased(NotifType.overdue, 'مرّ على دينهم وما سدّدوا', overdue);
    return out;
  }

  static String _names(List<String> names) {
    final n = names.where((e) => e.trim().isNotEmpty).toList();
    if (n.isEmpty) return '';
    final head = n.take(3).join('، ');
    return n.length > 3 ? '$head … و${n.length - 3} غيرهم' : head;
  }
}
