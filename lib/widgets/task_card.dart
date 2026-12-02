import 'package:flutter/material.dart';

/// بطاقة مهمة بـ«شغلك اليوم»: الأيقونة يمين، النص بالمنتصف فعلياً، والعدد الكبير يسار.
/// عمودان جانبيان بعرض متساوٍ حتى يبقى النص ممركزاً مهما اختلف عرض الأيقونة أو العدد.
/// الاتجاه ثابت RTL داخل البطاقة حتى لا ينعكس الترتيب مع لغة الجهاز.
class TaskCard extends StatelessWidget {
  const TaskCard({
    super.key,
    required this.icon,
    required this.tint,
    required this.title,
    this.sub = '',
    this.count,
    this.onTap,
    this.badge,
    this.extra,
  });

  final IconData icon;
  final Color tint;
  final String title;
  final String sub;

  /// العدد الكبير على اليسار؛ null يعرض سهماً بدلاً منه.
  final int? count;
  final VoidCallback? onTap;

  /// عنصر صغير فوق الأيقونة (نقطة تنبيه).
  final Widget? badge;

  /// عنصر إضافي تحت النص (مثل اختيار عدد الأيام).
  final Widget? extra;

  static const double sideWidth = 58;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: cs.outlineVariant.withOpacity(.6)),
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              child: Row(children: [
                // يمين: الأيقونة
                SizedBox(
                  width: sideWidth,
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Stack(clipBehavior: Clip.none, children: [
                      Container(
                        width: 42,
                        height: 42,
                        decoration: BoxDecoration(
                            color: tint.withOpacity(.14),
                            borderRadius: BorderRadius.circular(12)),
                        child: Icon(icon, color: tint, size: 23),
                      ),
                      if (badge != null)
                        PositionedDirectional(top: -3, end: -3, child: badge!),
                    ]),
                  ),
                ),
                // الوسط: النص
                Expanded(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(title,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 14.5, fontWeight: FontWeight.w800)),
                    if (sub.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(sub,
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 12, color: cs.onSurfaceVariant)),
                      ),
                    if (extra != null)
                      Padding(
                          padding: const EdgeInsets.only(top: 6), child: extra),
                  ]),
                ),
                // يسار: العدد الكبير
                SizedBox(
                  width: sideWidth,
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: count == null
                        ? Icon(Icons.chevron_left_rounded,
                            color: cs.onSurfaceVariant)
                        : FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text('$count',
                                maxLines: 1,
                                style: TextStyle(
                                    fontSize: 26,
                                    height: 1,
                                    fontWeight: FontWeight.w900,
                                    color: tint)),
                          ),
                  ),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
