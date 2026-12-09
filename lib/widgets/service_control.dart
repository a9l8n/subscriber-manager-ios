import 'package:flutter/material.dart';
import '../core/i18n.dart';

/// تحكم مصغّر بالخدمة: يعرض حالتها ويقطعها أو يرجّعها بضغطة (التأكيد والتحقق من
/// البوابة يتمّان بدالة الإيقاف/الاستئناف نفسها بصفحة المشترك).
class ServiceControl extends StatelessWidget {
  const ServiceControl({
    super.key,
    required this.suspended,
    required this.busy,
    required this.onToggle,
  });

  final bool suspended;
  final bool busy;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final color = suspended ? const Color(0xFFE9A200) : const Color(0xFF22A06B);
    final action = suspended ? const Color(0xFF22A06B) : const Color(0xFFD64545);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withOpacity(.45)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(Tr.t('التحكم بالخدمة'),
            style: TextStyle(
                fontSize: 10.5,
                letterSpacing: 0,
                fontWeight: FontWeight.w800,
                color: cs.onSurfaceVariant)),
        const SizedBox(height: 4),
        LayoutBuilder(builder: (context, c) {
        // سقف عرض الزر 62% من المتاح: بالخط الطبيعي لا يتغيّر شي، وبالخط الكبير/الشاشة الضيقة يتقلّص نصه بدل Overflow
        final maxBtn = (c.maxWidth - 38) * .62;
        return Row(children: [
        Icon(suspended ? Icons.pause_circle_rounded : Icons.check_circle_rounded,
            color: color, size: 22),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            suspended ? 'الخدمة مقطوعة' : 'الخدمة شغّالة',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontWeight: FontWeight.w800, fontSize: 13.5, color: color),
          ),
        ),
        const SizedBox(width: 8),
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxBtn),
          child: SizedBox(
          height: 36,
          child: FilledButton.icon(
            onPressed: busy ? null : onToggle,
            style: FilledButton.styleFrom(
              backgroundColor: action,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              visualDensity: VisualDensity.compact,
            ),
            icon: busy
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white))
                : Icon(
                    suspended
                        ? Icons.play_arrow_rounded
                        : Icons.power_settings_new_rounded,
                    size: 18),
            label: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(suspended ? 'رجّع الخدمة' : 'اقطع الخدمة',
                  maxLines: 1,
                  style: const TextStyle(fontWeight: FontWeight.w800)),
            ),
          ),
          ),
        ),
        ]);
        }),
      ]),
    );
  }
}
