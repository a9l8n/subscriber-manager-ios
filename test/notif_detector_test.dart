import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/notif_detector.dart';
import 'package:wakeel_app/services/notification_center.dart';

SubSnap s(String id,
        {String name = '', bool expired = false, bool near = false, bool susp = false, bool online = true, bool weak = false, bool active = true, String exp = ''}) =>
    SubSnap(id: id, name: name.isEmpty ? 'م$id' : name, expired: expired, nearEnd: near, suspended: susp, online: online, weak: weak, active: active, expiresIso: exp);

Map<String, SubSnap> m(List<SubSnap> l) => {for (final e in l) e.id: e};
final now = DateTime(2026, 12, 2, 12);

void main() {
  test('أول تحميل بلا لقطة سابقة: صفر إشعارات (لا إشعارات وهمية)', () {
    final cur = [s('1', expired: true), s('2', near: true), s('3', weak: true, online: false)];
    expect(ChangeDetector.diff(prev: null, cur: cur, now: now), isEmpty);
    expect(ChangeDetector.diff(prev: {}, cur: cur, now: now), isEmpty);
  });

  test('نفس اللقطة مرتين: لا أحداث (لا تكرار)', () {
    final l = [s('1', expired: true), s('2', susp: true)];
    expect(ChangeDetector.diff(prev: m(l), cur: l, now: now), isEmpty);
  });

  test('انتقال الانتهاء ينتج حدثاً واحداً يفتح المشترك نفسه', () {
    final prev = m([s('1', name: 'علي', near: true)]);
    final cur = [s('1', name: 'علي', expired: true, exp: '2026-12-02T08:00:00Z')];
    final e = ChangeDetector.diff(prev: prev, cur: cur, now: now);
    expect(e, hasLength(1));
    expect(e.single.type, NotifType.expired);
    expect(e.single.link.kind, NotifKind.subscriber);
    expect(e.single.link.ref, '1');
    expect(e.single.title, contains('علي'));
  });

  test('قرب الانتهاء فقط عند الدخول للنافذة، وبعد الانتهاء ما يتكرر', () {
    final e = ChangeDetector.diff(
        prev: m([s('1')]), cur: [s('1', near: true)], now: now);
    expect(e.single.type, NotifType.nearEnd);
    // قريب ثم انتهى: حدث الانتهاء فقط
    final e2 = ChangeDetector.diff(
        prev: m([s('1', near: true)]), cur: [s('1', expired: true)], now: now);
    expect(e2.map((x) => x.type), [NotifType.expired]);
  });

  test('تجميع الأحداث المتشابهة: عدة مشتركين بنفس الحدث = إشعار مجمّع بمعرّفاتهم', () {
    final prev = m([s('1'), s('2'), s('3'), s('4')]);
    final cur = [s('1', expired: true), s('2', expired: true), s('3', expired: true), s('4')];
    final e = ChangeDetector.diff(prev: prev, cur: cur, now: now);
    expect(e, hasLength(1));
    expect(e.single.link.kind, NotifKind.group);
    expect(e.single.link.refs, ['1', '2', '3']);
    expect(e.single.title, startsWith('3 مشتركين'));
  });

  test('مشترك جديد لا يُعدّ تغييراً', () {
    final e = ChangeDetector.diff(
        prev: m([s('1')]), cur: [s('1'), s('9', expired: true)], now: now);
    expect(e, isEmpty);
  });

  test('إيقاف/استئناف، انقطاع (غير الموقوف/المنتهي)، إشارة ضعيفة', () {
    final prev = m([s('1'), s('2', susp: true), s('3'), s('4'), s('5')]);
    final cur = [
      s('1', susp: true),
      s('2'),
      s('3', online: false),
      s('4', online: false, susp: true),
      s('5', weak: true),
    ];
    final e = ChangeDetector.diff(prev: prev, cur: cur, now: now);
    final by = {for (final x in e) '${x.type.name}:${x.link.ref}': x};
    // 1 و4 كلاهما انوقف → إشعار مجمّع واحد (ref = النوع:اليوم)، و2 رجع شغّال → إشعار مفرد.
    expect(by.keys, containsAll(['suspended:suspended:2026-12-02', 'suspended:2', 'offline:3', 'weakSignal:5']));
    final grp = by['suspended:suspended:2026-12-02']!;
    expect(grp.link.kind, NotifKind.group);
    expect(grp.link.refs, ['1', '4']);
    expect(grp.link.ref, 'suspended:2026-12-02');
    expect(grp.type, NotifType.suspended);
    expect(grp.title, startsWith('2 مشتركين'));
    final resumed = by['suspended:2']!;
    expect(resumed.link.kind, NotifKind.subscriber);
    expect(resumed.link.refs, isEmpty);
    expect(by.keys.any((k) => k == 'offline:4'), isFalse, reason: 'الموقوف ليس انقطاعاً');
    expect(by.length, 4);
  });

  test('وعود التسديد والديون المتأخرة بعد وجود لقطة، ومفتاح ثابت بنفس اليوم', () {
    final prev = m([s('1')]);
    final a = ChangeDetector.diff(
        prev: prev, cur: [s('1')], now: now, promisesDue: {'1': 'علي'}, overdue: {'7': 'سعد'});
    expect(a.map((e) => e.type), [NotifType.promise, NotifType.overdue]);
    final b = ChangeDetector.diff(
        prev: prev, cur: [s('1')], now: now.add(const Duration(hours: 3)), promisesDue: {'1': 'علي'});
    expect(b.single.key, a.first.key, reason: 'نفس اليوم = نفس المفتاح فلا يتكرر بالسجل');
  });

  test('إعدادات الأنواع: الافتراضي حسب النوع، والمحفوظ يغلب', () {
    expect(NotifType.enabled(null, NotifType.offline), isFalse);
    expect(NotifType.enabled(null, NotifType.expired), isTrue);
    expect(NotifType.enabled({'offline': true, 'expired': false}, NotifType.offline), isTrue);
    expect(NotifType.enabled({'expired': false}, NotifType.expired), isFalse);
  });

  test('أنواع المحفظة والمزامنة: مفعّلة افتراضياً وتُحفظ بالسجل وتُستعاد', () {
    expect(NotifType.enabled(null, NotifType.wallet), isTrue);
    expect(NotifType.enabled(null, NotifType.sync), isTrue);
    List<Map<String, dynamic>>? saved;
    final c = NotificationCenter(persist: (j) async => saved = j);
    c.record(
        link: const NotifLink(NotifKind.issue, 'wallet'),
        title: 'نزل رصيد المحفظة',
        body: 'من 100 إلى 50 د.ع',
        eventKey: '50',
        type: NotifType.wallet);
    final r = NotificationCenter()..load(saved);
    expect(r.items.single.type, NotifType.wallet);
  });

  test('منع التكرار بالسجل: exists بنفس الحدث', () {
    final c = NotificationCenter();
    const link = NotifLink(NotifKind.subscriber, '1');
    expect(c.exists(link, 't', 'k'), isFalse);
    c.record(link: link, title: 't', body: 'b', eventKey: 'k', type: NotifType.expired);
    expect(c.exists(link, 't', 'k'), isTrue);
    expect(c.items.single.type, NotifType.expired);
    final restored = NotificationCenter()..load(c.toJson());
    expect(restored.items.single.type, NotifType.expired);
  });

  test('عودة الاتصال وعودة الإشارة طبيعية أحداث مستقلة بلا تكرار', () {
    final prev = m([s('1', name: 'علي', online: false), s('2', name: 'سعد', weak: true)]);
    final cur = [s('1', name: 'علي'), s('2', name: 'سعد')];
    final e = ChangeDetector.diff(prev: prev, cur: cur, now: now);
    expect(e.map((x) => x.title), containsAll(['علي رجعوا متصلين', 'سعد رجعت إشارتهم طبيعية']));
    expect(ChangeDetector.diff(prev: m(cur), cur: cur, now: now), isEmpty);
  });

  test('مرة لكل مشترك باليوم: المجموعة المتغيرة ما تكرر نفس المشتركين، وتنجو من إعادة التشغيل', () {
    final seen = SeenToday.load(null, '2026-12-03');
    ChangeEvent ev(List<String> ids) => ChangeEvent(
        type: NotifType.overdue,
        link: NotifLink(NotifKind.group, 'overdue:2026-12-03', refs: ids),
        title: '${ids.length} مشتركين مرّ على دينهم',
        body: '',
        key: 'overdue|g|${ids.length}|${ids.first}',
        bucket: 'overdue:x',
        ids: ids);
    expect(seen.filter([ev(['1', '2'])]), hasLength(1));
    expect(seen.filter([ev(['1', '2'])]), isEmpty, reason: 'نفس المشتركين بنفس اليوم');
    expect(seen.filter([ev(['1'])]), isEmpty, reason: 'نقص العدد ما يعني حدث جديد');
    expect(seen.filter([ev(['1', '2', '3'])]), hasLength(1), reason: 'مشترك جديد');
    final again = SeenToday.load(seen.toJson(), '2026-12-03');
    expect(again.filter([ev(['1', '2', '3'])]), isEmpty, reason: 'بعد إعادة التشغيل');
    final tomorrow = SeenToday.load(seen.toJson(), '2026-12-04');
    expect(tomorrow.filter([ev(['1'])]), hasLength(1), reason: 'يوم جديد');
    // حدث بلا مجموعة/معرّفات يمر كما هو
    expect(
        seen.filter([
          const ChangeEvent(
              type: NotifType.sync,
              link: NotifLink(NotifKind.issue, 'x'),
              title: 't',
              body: '',
              key: 'k')
        ]),
        hasLength(1));
  });

  test('الكاشف يعطي كل حدث نوعه ومشتركيه لمنع التكرار', () {
    final now = DateTime(2026, 12, 3, 10);
    const a = SubSnap(id: '1', name: 'علي', nearEnd: false);
    const b = SubSnap(id: '1', name: 'علي', nearEnd: true);
    final e = ChangeDetector.diff(prev: {'1': a}, cur: [b], now: now);
    expect(e.single.ids, ['1']);
    expect(e.single.bucket, contains('nearEnd'));
  });
}
