// توقيت الإشعارات: وقت السيرفر/UTC، عرض بغداد، النسبي بعربية سليمة، التصنيف،
// حفظ التوقيت الأصلي عند المزامنة، وبعد إعادة التشغيل.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/core/i18n.dart';
import 'package:wakeel_app/core/notif_time.dart';
import 'package:wakeel_app/core/theme.dart';
import 'package:wakeel_app/core/trusted_clock.dart';
import 'package:wakeel_app/screens/notification_center_screen.dart';
import 'package:wakeel_app/services/notification_center.dart';

DateTime _u(String s) => DateTime.parse(s).toUtc();

void main() {
  setUp(() {
    Tr.lang = 'ar';
    TrustedClock.reset();
  });
  tearDown(() {
    Tr.lang = 'ar';
    TrustedClock.reset();
  });

  group('الوقت النسبي بعربية سليمة', () {
    final now = _u('2026-12-09T12:00:00Z');
    String ago(Duration d) => NotifTime.relative(now.subtract(d), now);
    test('دقائق', () {
      expect(ago(const Duration(seconds: 30)), 'هسه');
      expect(ago(const Duration(minutes: 1)), 'قبل دقيقة');
      expect(ago(const Duration(minutes: 2)), 'قبل دقيقتين');
      expect(ago(const Duration(minutes: 5)), 'قبل 5 دقائق');
      expect(ago(const Duration(minutes: 10)), 'قبل 10 دقائق');
      expect(ago(const Duration(minutes: 11)), 'قبل 11 دقيقة');
      expect(ago(const Duration(minutes: 59)), 'قبل 59 دقيقة');
    });
    test('ساعات: لا «7 ساعة» ولا «2 ساعة»', () {
      expect(ago(const Duration(hours: 1)), 'قبل ساعة');
      expect(ago(const Duration(hours: 2)), 'قبل ساعتين');
      expect(ago(const Duration(hours: 7)), 'قبل 7 ساعات');
      expect(ago(const Duration(hours: 10)), 'قبل 10 ساعات');
      expect(ago(const Duration(hours: 11)), 'قبل 11 ساعة');
      expect(ago(const Duration(hours: 23)), 'قبل 23 ساعة');
    });
    test('أيام', () {
      expect(ago(const Duration(days: 1)), 'قبل يوم');
      expect(ago(const Duration(days: 2)), 'قبل يومين');
      expect(ago(const Duration(days: 5)), 'قبل 5 أيام');
      expect(ago(const Duration(days: 15)), 'قبل 15 يوماً');
    });
    test('انحراف ساعة صغير (مستقبل) لا يطلع رقماً سالباً', () {
      expect(NotifTime.relative(now.add(const Duration(minutes: 3)), now), 'هسه');
    });
    test('الإنجليزية', () {
      Tr.lang = 'en';
      expect(ago(const Duration(minutes: 1)), '1 minute ago');
      expect(ago(const Duration(hours: 7)), '7 hours ago');
      expect(ago(const Duration(hours: 1)), '1 hour ago');
      expect(ago(const Duration(days: 3)), '3 days ago');
      expect(ago(const Duration(seconds: 5)), 'Just now');
    });
  });

  group('العرض ببغداد من UTC', () {
    test('تاريخ وساعة فعليان', () {
      expect(NotifTime.absolute(_u('2026-12-09T11:19:00Z')), '2026/12/09 2:19 م');
      expect(NotifTime.absolute(_u('2026-12-09T04:05:00Z')), '2026/12/09 7:05 ص');
    });
    test('عبور منتصف الليل ببغداد يبدّل اليوم', () {
      expect(NotifTime.absolute(_u('2026-12-09T21:30:00Z')), '2026/12/10 12:30 ص');
      expect(NotifTime.absolute(_u('2026-12-09T09:00:00Z')), '2026/12/09 12:00 م');
    });
    test('الإنجليزية AM/PM', () {
      Tr.lang = 'en';
      expect(NotifTime.absolute(_u('2026-12-09T11:19:00Z')), '2026/12/09 2:19 PM');
    });
    test('النسبي + المطلق معاً', () {
      final now = _u('2026-12-09T18:19:00Z');
      expect(NotifTime.full(_u('2026-12-09T11:19:00Z'), now),
          'قبل 7 ساعات · 2026/12/09 2:19 م');
    });
  });

  group('تصنيف اليوم/أمس/التواريخ ببغداد لا بالجهاز', () {
    test('23:59 ببغداد ثم 00:01 → أمس', () {
      final at = _u('2026-12-09T20:59:00Z'); // 23:59 بغداد 9/12
      expect(NotifTime.dayLabel(at, _u('2026-12-09T21:01:00Z')), 'أمس');
      expect(NotifTime.dayLabel(at, _u('2026-12-09T20:59:30Z')), 'اليوم');
    });
    test('أقدم من أمس: تاريخ اليوم نفسه', () {
      final now = _u('2026-12-09T12:00:00Z');
      expect(NotifTime.dayLabel(_u('2026-12-07T09:00:00Z'), now), '2026/12/07');
      expect(NotifTime.dayLabel(_u('2026-12-08T22:30:00Z'), now), 'اليوم',
          reason: '01:30 ببغداد يوم 9/12');
    });
  });

  group('نصوص البوابة بلا منطقة تُفسَّر ببغداد', () {
    test('Z وإزاحة وبلا منطقة', () {
      expect(NotifTime.parsePortal('2026-12-09T10:00:00Z'), _u('2026-12-09T10:00:00Z'));
      expect(NotifTime.parsePortal('2026-12-09T10:00:00+03:00'),
          _u('2026-12-09T07:00:00Z'));
      expect(NotifTime.parsePortal('2026-12-09T10:00:00'), _u('2026-12-09T07:00:00Z'));
      expect(NotifTime.parsePortal(''), isNull);
      expect(NotifTime.parsePortal('xx'), isNull);
    });
  });

  group('ساعة السيرفر', () {
    test('الفرق يُطبَّق على الآن، والقيم المجنونة تُتجاهل', () {
      final device = _u('2026-12-09T10:00:00Z');
      TrustedClock.reset(device: () => device);
      expect(TrustedClock.now(), device);
      TrustedClock.observeServer('2026-12-09T10:07:00Z', receivedAt: device);
      expect(TrustedClock.offset, const Duration(minutes: 7));
      expect(TrustedClock.now(), _u('2026-12-09T10:07:00Z'));
      TrustedClock.observeServer('1900-01-01T00:00:00Z', receivedAt: device);
      expect(TrustedClock.offset, const Duration(minutes: 7));
      TrustedClock.observeServer('garbage', receivedAt: device);
      expect(TrustedClock.offset, const Duration(minutes: 7));
    });
    test('جهاز متأخر ساعة: الإشعار يأخذ وقت السيرفر', () {
      final device = _u('2026-12-09T09:00:00Z');
      TrustedClock.reset(device: () => device);
      TrustedClock.observeServer('2026-12-09T10:00:00Z', receivedAt: device);
      final c = NotificationCenter();
      final r = c.record(
          link: const NotifLink(NotifKind.subscriber, 'S1'), title: 't', body: 'b');
      expect(r.at, _u('2026-12-09T10:00:00Z'));
    });
  });

  group('سجل الإشعارات: التوقيت الأصلي', () {
    test('المزامنة المتكررة لا تغيّر التوقيت ولا ترجع الإشعار للأعلى', () {
      var t = _u('2026-12-09T08:00:00Z');
      TrustedClock.reset(device: () => t);
      final c = NotificationCenter();
      const a = NotifLink(NotifKind.group, 'fat:A', refs: ['1', '2']);
      const b = NotifLink(NotifKind.subscriber, 'S2');
      final first = c.record(link: a, title: 'عطل', body: 'x', eventKey: 'k');
      t = t.add(const Duration(hours: 1));
      c.record(link: b, title: 'آخر', body: 'y');
      t = t.add(const Duration(hours: 5));
      c.markRead(first.id);
      // مزامنة جديدة تكتشف نفس الحدث بنفس النص
      c.record(link: a, title: 'عطل', body: 'x', eventKey: 'k');
      final again = c.byId(first.id)!;
      expect(again.at, _u('2026-12-09T08:00:00Z'), reason: 'التوقيت الأصلي');
      expect(again.read, isTrue, reason: 'نص لم يتغير: يبقى مقروءاً');
      expect(c.items.first.title, 'آخر', reason: 'لم يقفز للأعلى');
      // نص تغيّر فعلاً: غير مقروء لكن بوقته الأصلي
      c.record(link: a, title: 'عطل', body: 'x+', eventKey: 'k');
      expect(c.byId(first.id)!.read, isFalse);
      expect(c.byId(first.id)!.at, _u('2026-12-09T08:00:00Z'));
    });

    test('وقت وقوع الحدث (تذكرة) يُعرض بدل وقت الاكتشاف', () {
      TrustedClock.reset(device: () => _u('2026-12-09T12:00:00Z'));
      final c = NotificationCenter();
      final r = c.record(
          link: const NotifLink(NotifKind.ticket, 'T1'),
          title: 'تذكرة',
          body: 'b',
          occurredAt: _u('2026-12-08T06:00:00Z'));
      expect(r.at, _u('2026-12-09T12:00:00Z'));
      expect(r.eventTime, _u('2026-12-08T06:00:00Z'));
      // لا يُستبدل وقت الوقوع بعد معرفته
      c.record(
          link: const NotifLink(NotifKind.ticket, 'T1'),
          title: 'تذكرة',
          body: 'b',
          occurredAt: _u('2026-12-09T01:00:00Z'));
      expect(c.byId(r.id)!.eventTime, _u('2026-12-08T06:00:00Z'));
    });

    test('إعادة التشغيل: الحفظ والتحميل يبقيان الاكتشاف والوقوع والتصنيف', () {
      TrustedClock.reset(device: () => _u('2026-12-09T12:00:00Z'));
      List<Map<String, dynamic>>? saved;
      final c = NotificationCenter(persist: (j) async => saved = j);
      c.record(
          link: const NotifLink(NotifKind.ticket, 'T1'),
          title: 'تذكرة',
          body: 'b',
          occurredAt: _u('2026-12-08T06:00:00Z'));
      c.record(link: const NotifLink(NotifKind.subscriber, 'S1'), title: 'ت', body: 'ب');
      // «إغلاق التطبيق»: الساعة تمضي 3 ساعات ثم يُحمَّل السجل من التخزين
      TrustedClock.reset(device: () => _u('2026-12-09T15:00:00Z'));
      final reopened = NotificationCenter()..load(saved);
      expect(reopened.items, hasLength(2));
      final tk = reopened.items.firstWhere((e) => e.link.ref == 'T1');
      expect(tk.at, _u('2026-12-09T12:00:00Z'));
      expect(tk.occurredAt, _u('2026-12-08T06:00:00Z'));
      expect(tk.at.isUtc, isTrue);
      final now = TrustedClock.now();
      expect(NotifTime.relative(reopened.items.first.eventTime, now), 'قبل 3 ساعات');
      expect(NotifTime.dayLabel(tk.eventTime, now), 'أمس');
      // أول عنصر الأحدث وقتاً
      expect(reopened.items.first.link.ref, 'S1');
    });

    test('سجل قديم بلا حقل وقوع يُحمَّل بوقته كما كان', () {
      final c = NotificationCenter()
        ..load([
          {
            'id': 'n1',
            'l': {'k': 'subscriber', 'r': 'S1'},
            't': 'x',
            'b': 'y',
            'at': '2026-12-01T10:00:00Z',
            'rd': true,
            'ty': 'finance'
          }
        ]);
      expect(c.items.single.at, _u('2026-12-01T10:00:00Z'));
      expect(c.items.single.occurredAt, isNull);
    });
  });

  group('تباين لون الوقت', () {
    double contrast(Color a, Color b) {
      final x = a.computeLuminance(), y = b.computeLuminance();
      final hi = x > y ? x : y, lo = x > y ? y : x;
      return (hi + .05) / (lo + .05);
    }

    for (final p in AppTheme.palettes) {
      test('داكن + فاتح: ${p.name}', () {
        final dark = AppTheme.darkScheme(p.id, null);
        final light = AppTheme.lightScheme(null, id: p.id);
        for (final cs in [dark, light]) {
          expect(
              contrast(NotificationCenterScreen.timeColor(cs), cs.surface),
              greaterThanOrEqualTo(4.5),
              reason: '${p.id} ${cs.brightness}');
        }
      });
    }
  });

  group('الشاشة', () {
    Widget host(NotificationCenter c) => MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: NotificationCenterScreen(
              center: c,
              showReminders: false,
              onOpen: (ctx, r) async {},
            ),
          ),
        );

    testWidgets('يعرض النسبي والمطلق ويجدّد النسبي تلقائياً، ويصنّف اليوم/أمس/تاريخ',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 2000);
      addTearDown(tester.view.reset);
      var now = _u('2026-12-09T12:00:00Z'); // 3:00 م بغداد
      TrustedClock.reset(device: () => now);
      final c = NotificationCenter();
      c.record(
          link: const NotifLink(NotifKind.subscriber, 'S1'),
          title: 'اليوم',
          body: '',
          at: _u('2026-12-09T11:55:00Z'));
      c.record(
          link: const NotifLink(NotifKind.subscriber, 'S2'),
          title: 'أمس',
          body: '',
          at: _u('2026-12-08T09:00:00Z'));
      c.record(
          link: const NotifLink(NotifKind.subscriber, 'S3'),
          title: 'قديم',
          body: '',
          at: _u('2026-12-03T09:00:00Z'));
      await tester.pumpWidget(host(c));
      await tester.pump();
      expect(find.text('اليوم'), findsWidgets);
      expect(find.text('أمس'), findsWidgets);
      expect(find.text('2026/12/03'), findsOneWidget);
      expect(find.text('قبل 5 دقائق · 2026/12/09 2:55 م'), findsOneWidget);
      // الوقت يمضي: بعد 5 دقائق + نبضة المؤقت يتحدّث النسبي دون أي تفاعل
      now = now.add(const Duration(minutes: 5));
      await tester.pump(const Duration(seconds: 31));
      expect(find.text('قبل 10 دقائق · 2026/12/09 2:55 م'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
