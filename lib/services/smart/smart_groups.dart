import 'smart_engine.dart';
import 'smart_query.dart';
import '../../models/subscriber.dart';

/// مجموعة ذكية: شرط يُقيَّم محلياً فتتحدّث عضويتها تلقائياً مع تغيّر البيانات.
class SmartGroup {
  final String id;
  final String name;
  final bool builtIn;
  final bool Function(Subscriber s, SmartVerdict v, bool favorite) test;
  const SmartGroup(this.id, this.name, this.test, {this.builtIn = true});
}

class SmartGroups {
  SmartGroups._();

  static final builtIn = <SmartGroup>[
    SmartGroup('renew', 'يحتاجون تجديداً',
        (s, v, f) => s.status == SubStatus.expired || s.status == SubStatus.nearEnd),
    SmartGroup('remind', 'يحتاجون تذكيراً', (s, v, f) => v.needsReminder),
    SmartGroup('overdue', 'ديون متأخرة', (s, v, f) => v.overdueDebt),
    SmartGroup('promise', 'وعود تسديد اليوم', (s, v, f) => v.promiseDue),
    SmartGroup('network', 'مشاكل الشبكة', (s, v, f) => v.offline || v.weakSignal),
    SmartGroup('weak', 'إشارة ضعيفة', (s, v, f) => v.weakSignal),
    SmartGroup('offline', 'غير متصلين', (s, v, f) => v.offline),
    SmartGroup('suspended', 'خدمة مقطوعة', (s, v, f) => s.suspended),
    SmartGroup('fav', 'المفضلة', (s, v, f) => f),
  ];

  /// مجموعة مخصصة محفوظة = استعلام منظّم (نصه الأصلي يُحفظ ويُعاد تحليله عند كل استخدام).
  static SmartGroup custom(String id, String name, String queryText) {
    final q = SmartQuery.parse(queryText);
    return SmartGroup(id, name, (s, v, f) => q.accepts(s, v), builtIn: false);
  }

  /// قراءة المجموعات المخصصة من الإعدادات: [{id,name,q}]
  static List<SmartGroup> customFrom(Object? raw) {
    if (raw is! List) return const [];
    return [
      for (final e in raw)
        if (e is Map && '${e['id'] ?? ''}'.isNotEmpty && '${e['q'] ?? ''}'.trim().isNotEmpty)
          custom('${e['id']}', '${e['name'] ?? e['q']}', '${e['q']}')
    ];
  }
}
