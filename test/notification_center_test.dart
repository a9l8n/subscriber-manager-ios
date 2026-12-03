import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/screens/notification_center_screen.dart';
import 'package:wakeel_app/services/notification_center.dart';

class _Lookup implements NotifLookup {
  _Lookup({
    this.subs = const {},
    this.ops = const {},
    this.tickets = const {},
    this.issues = const {},
  });
  final Set<String> subs, ops, issues;
  final Map<String, String> tickets;
  @override
  bool subscriberExists(String ref) => subs.contains(ref);
  @override
  bool operationExists(String ref) => ops.contains(ref);
  @override
  String? ticketStatus(String ref) => tickets[ref];
  @override
  bool issueActive(String ref) => issues.contains(ref);
}

void main() {
  group('سجل الإشعارات', () {
    test('تسجيل، عدم تكرار الحدث نفسه، ومعرّف ثابت', () {
      final c = NotificationCenter();
      const link = NotifLink(NotifKind.ticket, 'T1');
      final a = c.record(link: link, title: 'تذكرة', body: 'أ', eventKey: 'u1');
      final b = c.record(link: link, title: 'تذكرة', body: 'ب', eventKey: 'u1');
      expect(b.id, a.id);
      expect(c.items, hasLength(1));
      expect(c.items.first.body, 'ب');
      final d = c.record(link: link, title: 'تذكرة', body: 'ج', eventKey: 'u2');
      expect(d.id, isNot(a.id));
      expect(c.items, hasLength(2));
    });

    test('مقروء عند الفتح والعدّاد، والتحديث يرجّعه غير مقروء', () {
      final c = NotificationCenter();
      final r = c.record(
          link: const NotifLink(NotifKind.subscriber, 'S1'), title: 't', body: 'b');
      expect(c.unreadCount, 1);
      c.markRead(r.id);
      expect(c.unreadCount, 0);
      c.record(
          link: const NotifLink(NotifKind.subscriber, 'S1'), title: 't', body: 'جديد');
      expect(c.unreadCount, 1);
      c.markAllRead();
      expect(c.unreadCount, 0);
    });

    test('الحفظ والتحميل يحفظان الرابط والمجمّع والمقروء، والتالف يُتجاهل', () {
      List<Map<String, dynamic>>? saved;
      final c = NotificationCenter(persist: (j) async => saved = j);
      final r = c.record(
          link: const NotifLink(NotifKind.group, 'fat:FAT1', refs: ['a', 'b']),
          title: 'عطل فات',
          body: 'انقطع 2');
      c.markRead(r.id);
      expect(saved, isNotNull);
      final c2 = NotificationCenter()..load([...saved!, 'تالف', {'id': ''}]);
      expect(c2.items, hasLength(1));
      expect(c2.items.first.link.kind, NotifKind.group);
      expect(c2.items.first.link.refs, ['a', 'b']);
      expect(c2.items.first.read, isTrue);
    });

    test('سقف السجل لا يتجاوز الحد وأحدثها أولاً', () {
      final c = NotificationCenter(maxItems: 3);
      for (var i = 0; i < 5; i++) {
        c.record(
            link: NotifLink(NotifKind.ticket, 'T$i'),
            title: 't',
            body: '$i',
            at: DateTime(2026, 1, 1 + i));
      }
      expect(c.items, hasLength(3));
      expect(c.items.first.link.ref, 'T4');
    });

    test('طلب الفتح المعلّق يُؤخذ مرة واحدة', () {
      final c = NotificationCenter();
      var pings = 0;
      c.addListener(() => pings++);
      c.requestOpen('n1');
      expect(pings, 1);
      expect(c.takePending(), 'n1');
      expect(c.takePending(), isNull);
    });
  });

  group('حمولة إشعار النظام', () {
    test('تحتفظ بمجال المزامنة وتضيف معرّف السجل', () {
      final p = NotifPayload.build('sync:tickets', 'n1a2');
      expect(p, 'sync:tickets|nc:n1a2');
      expect(NotifPayload.syncPart(p), 'sync:tickets');
      expect(NotifPayload.recordId(p), 'n1a2');
      expect(NotifPayload.recordId('sync:portal'), isNull);
      expect(NotifPayload.recordId(null), isNull);
      expect(NotifPayload.build('sync:portal', null), 'sync:portal');
    });
  });

  group('حل الهدف عند الفتح', () {
    final l = _Lookup(
      subs: {'s1', 'g1'},
      ops: {'op1'},
      tickets: {'t-open': 'Open', 't-closed': 'Closed'},
      issues: {'fat:FAT1'},
    );
    test('مشترك/عملية موجودة، مفقودة → gone', () {
      expect(NotifResolver.resolve(const NotifLink(NotifKind.subscriber, 's1'), l),
          TargetState.open);
      expect(NotifResolver.resolve(const NotifLink(NotifKind.subscriber, 'x'), l),
          TargetState.gone);
      expect(NotifResolver.resolve(const NotifLink(NotifKind.operation, 'op1'), l),
          TargetState.open);
      expect(NotifResolver.resolve(const NotifLink(NotifKind.operation, 'zz'), l),
          TargetState.gone);
    });
    test('تذكرة مفتوحة / مغلقة (تُعرض بحالتها) / غير معروفة', () {
      expect(NotifResolver.resolve(const NotifLink(NotifKind.ticket, 't-open'), l),
          TargetState.open);
      expect(NotifResolver.resolve(const NotifLink(NotifKind.ticket, 't-closed'), l),
          TargetState.resolved);
      expect(NotifResolver.resolve(const NotifLink(NotifKind.ticket, 'none'), l),
          TargetState.gone);
    });
    test('مشكلة انحلّت تبقى بحالتها، لا تُعدّ مفقودة', () {
      expect(NotifResolver.resolve(const NotifLink(NotifKind.issue, 'fat:FAT1'), l),
          TargetState.open);
      expect(NotifResolver.resolve(const NotifLink(NotifKind.issue, 'fat:FAT9'), l),
          TargetState.resolved);
    });
    test('مجمّع: يعرض الأحياء فقط، وإذا ماكو أحد → gone', () {
      const g = NotifLink(NotifKind.group, 'fat:FAT1', refs: ['g1', 'dead', 's1']);
      expect(NotifResolver.resolve(g, l), TargetState.open);
      expect(NotifResolver.liveRefs(g, l), ['g1', 's1']);
      const none = NotifLink(NotifKind.group, 'fat:FAT2', refs: ['dead']);
      expect(NotifResolver.resolve(none, l), TargetState.gone);
      expect(NotificationNavigator.goneText, 'هذا الحدث ما عاد متوفر');
    });
  });

  group('شاشة مركز الإشعارات', () {
    Widget host(NotificationCenter c, List<String> opened) => MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: NotificationCenterScreen(
              center: c,
              showReminders: false,
              onOpen: (ctx, r) async => opened.add(r.id),
            ),
          ),
        );

    testWidgets('الضغط على أي مكان بالبطاقة يفتح الحدث ويعلّمه مقروء', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 780);
      addTearDown(tester.view.reset);
      final c = NotificationCenter();
      final r = c.record(
          link: const NotifLink(NotifKind.ticket, 'T1'),
          title: 'تذكرة صيانة جديدة',
          body: 'خلل بالنت · علي');
      final opened = <String>[];
      await tester.pumpWidget(host(c, opened));
      expect(find.text('تذكرة صيانة جديدة'), findsOneWidget);
      expect(c.unreadCount, 1);
      // الضغط على النص الفرعي (مو العنوان) يفتح برضو: البطاقة كاملها قابلة للضغط
      await tester.tap(find.text('خلل بالنت · علي'));
      await tester.pump();
      expect(opened, [r.id]);
      expect(c.unreadCount, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('الفلترة بالنوع وغير المقروء وتحديد الكل مقروء', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 900);
      addTearDown(tester.view.reset);
      final c = NotificationCenter();
      c.record(
          link: const NotifLink(NotifKind.ticket, 'T1'),
          title: 'تذكرة ١',
          body: 'ب١',
          type: NotifType.ticket);
      final e = c.record(
          link: const NotifLink(NotifKind.subscriber, 'S1'),
          title: 'انتهى اشتراك علي',
          body: 'ب٢',
          type: NotifType.expired);
      c.markRead(e.id);
      await tester.pumpWidget(host(c, []));
      expect(find.text('تذكرة ١'), findsOneWidget);
      expect(find.text('انتهى اشتراك علي'), findsOneWidget);
      await tester.tap(find.text('غير المقروء (1)'));
      await tester.pump();
      expect(find.text('تذكرة ١'), findsOneWidget);
      expect(find.text('انتهى اشتراك علي'), findsNothing);
      await tester.tap(find.text('الكل'));
      await tester.pump();
      // التصنيفات التفصيلية داخل زر «التصنيفات» (الفلاتر الأساسية بسطر أفقي واحد)
      await tester.tap(find.byKey(const ValueKey('inbox-categories')));
      await tester.pump();
      await tester.tap(find.text(NotifType.expired.label));
      await tester.pump();
      expect(find.text('تذكرة ١'), findsNothing);
      expect(find.text('انتهى اشتراك علي'), findsOneWidget);
      await tester.tap(find.text('الكل'));
      await tester.pump();
      c.markAllRead();
      await tester.pump();
      expect(c.unreadCount, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('فارغ: ماكو إشعارات', (tester) async {
      await tester.pumpWidget(host(NotificationCenter(), []));
      expect(find.text('ماكو إشعارات'), findsOneWidget);
    });
  });
}
