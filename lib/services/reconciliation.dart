// تقرير المطابقة المالية قبل/بعد ترحيل الديون: صفوف وتصدير CSV. منطق نقي.
class ReconRow {
  final String kind; // customer | matched-merge | overlap
  final String id;
  final String name;
  final double? before; // الرصيد الظاهر قبل التحديث (null = غير معروف)
  final double after; // الرصيد الحالي
  final String reason;
  final String at;
  const ReconRow({
    required this.kind,
    required this.id,
    required this.name,
    required this.before,
    required this.after,
    required this.reason,
    required this.at,
  });

  bool get changed => before != null && (before! - after).abs() > 0.0001;

  Map<String, dynamic> toJson() => {
        'kind': kind,
        'id': id,
        'name': name,
        'before': before,
        'after': after,
        'reason': reason,
        'at': at,
      };

  /// يقبل الصيغة الجديدة، وصيغة 3.12.1 القديمة (adjust فقط).
  static ReconRow fromJson(Map<dynamic, dynamic> j) {
    double? n(Object? v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}');
    final adj = n(j['adjust']);
    final kind = '${j['kind'] ?? ''}';
    return ReconRow(
      kind: kind,
      id: '${j['id'] ?? ''}',
      name: '${j['name'] ?? ''}',
      before: n(j['before']),
      after: n(j['after']) ?? adj ?? 0,
      reason: '${j['reason'] ?? _legacyReason(kind)}',
      at: '${j['at'] ?? ''}',
    );
  }

  static String _legacyReason(String kind) => kind == 'customer'
      ? 'تثبيت الرصيد الظاهر سابقاً (حقل دين قديم)'
      : kind == 'matched-merge'
          ? 'دمج رصيد البوابة مع حركات العميل'
          : '';
}

const reasonFrozenLegacy =
    'تثبيت الرصيد الظاهر سابقاً (حقل دين قديم لم يكن ضمن الحركات)';
const reasonMatchedMerge =
    'اشتراك بوابة صار مطابقاً لعميل محلي: يُجمع رصيد البوابة مع حركات العميل (كان يُعرض رصيد البوابة وحده)';
const reasonOverlap =
    'رصيد موجب في مخزن البوابة وعند العميل معاً: راجعه لتتأكد أنه ليس الدين نفسه مكرراً';

String _csvCell(Object? v) {
  final s = '${v ?? ''}';
  if (s.contains(',') || s.contains('"') || s.contains('\n')) {
    return '"${s.replaceAll('"', '""')}"';
  }
  return s;
}

/// CSV بترميز UTF-8 مع BOM كي يفتحه إكسل بالعربية صحيحاً.
String reconciliationCsv(List<ReconRow> rows) {
  final b = StringBuffer('\u{FEFF}');
  b.writeln(['النوع', 'المعرّف', 'الاسم', 'قبل', 'بعد', 'تغيّر', 'السبب', 'الوقت']
      .map(_csvCell)
      .join(','));
  for (final r in rows) {
    b.writeln([
      r.kind,
      r.id,
      r.name,
      r.before?.toStringAsFixed(0) ?? '',
      r.after.toStringAsFixed(0),
      r.changed ? 'نعم' : 'لا',
      r.reason,
      r.at,
    ].map(_csvCell).join(','));
  }
  return b.toString();
}
