import 'package:flutter/material.dart';
import '../core/i18n.dart';
import '../core/semantic_colors.dart';

/// عنوان «شغلك اليوم»: الأيقونة يمين والعدد يسار بعمودين جانبيين متساويين،
/// فيبقى النص بمنتصف الصف فعلياً مهما اختلف عرض الأيقونة أو العدد.
class TasksHeader extends StatelessWidget {
  const TasksHeader({super.key, required this.count});

  final int count;

  static const double sideWidth = 40;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Row(children: [
        SizedBox(
          width: sideWidth,
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: Icon(
                count == 0 ? Icons.check_circle_rounded : Icons.task_alt_rounded,
                size: 22,
                color: count == 0 ? SemanticColors.of(context).ok : cs.primary),
          ),
        ),
        Expanded(
          child: Text(Tr.t('شغلك اليوم'),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w900)),
        ),
        SizedBox(
          width: sideWidth,
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: count == 0
                ? null
                : Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 2),
                    decoration: BoxDecoration(
                      color: cs.primary.withOpacity(.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text('$count',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w900,
                            color: cs.primary)),
                  ),
          ),
        ),
      ]),
    );
  }
}
