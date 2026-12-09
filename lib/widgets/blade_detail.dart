import 'package:flutter/material.dart';
import '../core/i18n.dart';

import '../core/status_palette.dart';
import '../services/smart/smart_engine.dart';

/// مكوّنات تفاصيل المشترك بتصميم ZEUS MONOLITH BLADE: ألواح مسطحة بحدود رفيعة،
/// بلا توهج ولا ظلال ثقيلة، وكل الألوان من Theme.of/ColorScheme (فاتح وداكن).

/// لوح أساسي.
class BladePanel extends StatelessWidget {
  const BladePanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(12),
    this.tint,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  /// لون خفيف للحدّ (مثل لون الحالة)؛ الافتراضي حدّ الثيم.
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
            color: tint?.withOpacity(.55) ?? cs.outlineVariant.withOpacity(.7)),
      ),
      child: child,
    );
  }
}

/// عنوان صغير بأحرف إنجليزية متباعدة (هوية BLADE) + نص عراقي اختياري.
class BladeLabel extends StatelessWidget {
  const BladeLabel(this.code, {super.key, this.note});
  final String code;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(children: [
      Text(code,
          style: TextStyle(
              fontSize: 10.5,
              letterSpacing: 1.4,
              fontWeight: FontWeight.w800,
              color: cs.onSurfaceVariant)),
      if (note != null) ...[
        const SizedBox(width: 8),
        Expanded(
          child: Text(note!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
        ),
      ],
    ]);
  }
}

/// بطاقة الهوية المختصرة: صورة رمزية + الاسم + الهاتف. بدون خلفية ملوّنة كاملة؛
/// الحالة تظهر بشريط جانبي رفيع بلون الحالة فقط.
class BladeIdentityCard extends StatelessWidget {
  const BladeIdentityCard({
    super.key,
    required this.name,
    required this.phone,
    required this.accent,
    this.onCopyPhone,
  });

  final String name;
  final String phone;
  final Color accent;
  final VoidCallback? onCopyPhone;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final initial = name.trim().isEmpty ? '؟' : name.trim().characters.first;
    return BladePanel(
      padding: EdgeInsets.zero,
      child: IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(
            width: 5,
            decoration: BoxDecoration(
              color: accent,
              borderRadius: const BorderRadiusDirectional.horizontal(
                  start: Radius.circular(16)),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(children: [
                CircleAvatar(
                  radius: 22,
                  backgroundColor: accent.withOpacity(.16),
                  child: Text(initial,
                      style: TextStyle(
                          color: cs.onSurface,
                          fontSize: 18,
                          fontWeight: FontWeight.w800)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(name.trim().isEmpty ? 'مشترك بلا اسم' : name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 17, fontWeight: FontWeight.w800)),
                      const SizedBox(height: 2),
                      Text(phone.isEmpty ? 'ماكو رقم هاتف' : phone,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textDirection: TextDirection.ltr,
                          style: TextStyle(
                              fontSize: 13, color: cs.onSurfaceVariant)),
                    ],
                  ),
                ),
                if (onCopyPhone != null && phone.isNotEmpty)
                  IconButton(
                    tooltip: Tr.t('انسخ الرقم'),
                    visualDensity: VisualDensity.compact,
                    onPressed: onCopyPhone,
                    icon: const Icon(Icons.copy_rounded, size: 19),
                  ),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}

/// ثلاث حالات منفصلة: الاشتراك (تاريخ) | اتصال الـONT | القطع الإداري.
class BladeStatusTrio extends StatelessWidget {
  const BladeStatusTrio({
    super.key,
    required this.subscription,
    required this.subscriptionKind,
    required this.ont,
    required this.ontOnline,
    required this.ontKnown,
    required this.adminCut,
  });

  final String subscription;
  final StatusKind subscriptionKind;
  final String ont;
  final bool ontOnline;
  final bool ontKnown;
  final bool adminCut;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final sub = StatusPalette.of(cs, subscriptionKind);
    final ontTone = StatusPalette.of(
        cs,
        !ontKnown
            ? StatusKind.suspended
            : ontOnline
                ? StatusKind.active
                : StatusKind.technical);
    final cut = StatusPalette.of(
        cs, adminCut ? StatusKind.expired : StatusKind.active);
    return Row(children: [
      Expanded(
          child: _Chip(
              code: 'الاشتراك',
              value: subscription,
              tone: sub,
              icon: Icons.event_available_rounded)),
      const SizedBox(width: 8),
      Expanded(
          child: _Chip(
              code: 'اتصال ONT',
              value: ont,
              tone: ontTone,
              icon: Icons.router_rounded)),
      const SizedBox(width: 8),
      Expanded(
          child: _Chip(
              code: 'القطع الإداري',
              value: adminCut ? 'مقطوعة' : 'غير مقطوعة',
              tone: cut,
              icon: adminCut
                  ? Icons.pause_circle_rounded
                  : Icons.check_circle_rounded)),
    ]);
  }
}

class _Chip extends StatelessWidget {
  const _Chip(
      {required this.code,
      required this.value,
      required this.tone,
      required this.icon});
  final String code;
  final String value;
  final StatusTone tone;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 9),
      decoration: BoxDecoration(
        color: tone.bg,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: tone.bar.withOpacity(.4)),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 18, color: tone.fg),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(value,
              maxLines: 1,
              style: TextStyle(
                  fontSize: 13.5, fontWeight: FontWeight.w800, color: tone.fg)),
        ),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(code,
              maxLines: 1,
              style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
        ),
      ]),
    );
  }
}

/// بطاقة نوع الاشتراك (مثل FTTH BASIC).
class BladePlanCard extends StatelessWidget {
  const BladePlanCard({super.key, required this.plan});
  final String plan;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final text = plan.trim().isEmpty ? 'FTTH' : plan.trim();
    return BladePanel(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(children: [
        Icon(Icons.speed_rounded, color: cs.primary, size: 22),
        const SizedBox(width: 10),
        Flexible(
          child: Text(Tr.t('نوع الاشتراك'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.end,
              textDirection: TextDirection.ltr,
              style: const TextStyle(
                  fontSize: 16,
                  letterSpacing: .6,
                  fontWeight: FontWeight.w900)),
        ),
      ]),
    );
  }
}

/// خانة رقم مختصرة (دين / مبلغ التجديد / المدة).
class BladeStat extends StatelessWidget {
  const BladeStat(
      {super.key, required this.label, required this.value, this.color});
  final String label;
  final String value;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Expanded(
      child: BladePanel(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(value,
                maxLines: 1,
                style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w900,
                    color: color ?? cs.onSurface)),
          ),
          const SizedBox(height: 3),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(label,
                maxLines: 1,
                style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
          ),
        ]),
      ),
    );
  }
}

/// زر أيقونة بعنوان صغير (تذكير / مشاركة / واتساب / اتصال).
class BladeIconAction extends StatelessWidget {
  const BladeIconAction(
      {super.key,
      required this.icon,
      required this.label,
      required this.onTap,
      this.color});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final c = color ?? cs.primary;
    return Expanded(
      child: Material(
        color: c.withOpacity(.10),
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 22, color: c),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(label,
                    maxLines: 1,
                    style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface)),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// عنصر شبكة الإجراءات الإدارية.
class BladeAdminTile extends StatelessWidget {
  const BladeAdminTile(
      {super.key, required this.icon, required this.label, required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 23, color: cs.primary),
            const SizedBox(height: 6),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(label,
                  maxLines: 1,
                  style: const TextStyle(
                      fontSize: 12.5, fontWeight: FontWeight.w700)),
            ),
          ]),
        ),
      ),
    );
  }
}

/// شبكة 3 أعمدة للإجراءات الإدارية (تتكيف مع عرض الشاشة).
class BladeAdminGrid extends StatelessWidget {
  const BladeAdminGrid({super.key, required this.tiles});
  final List<BladeAdminTile> tiles;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        const gap = 8.0;
        final w = (c.maxWidth - gap * 2) / 3;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [for (final t in tiles) SizedBox(width: w, child: t)],
        );
      });
}

/// لوح قابل للتوسيع للمعلومات الإضافية (مغلق افتراضياً).
class BladeExpandable extends StatelessWidget {
  const BladeExpandable(
      {super.key,
      required this.title,
      required this.icon,
      required this.children,
      this.initiallyExpanded = false});
  final String title;
  final IconData icon;
  final List<Widget> children;
  final bool initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return BladePanel(
      padding: EdgeInsets.zero,
      // ListTile داخل ExpansionTile يرسم الخلفية والتأثير على أقرب Material؛ لوحة بخلفية ملوّنة
      // (DecoratedBox) فوقه تخفي ذلك وتُطلق تحذيراً. نضع Material شفاف مقصوص بنفس الحدّ.
      child: Material(
        type: MaterialType.transparency,
        clipBehavior: Clip.antiAlias,
        borderRadius: BorderRadius.circular(16),
        child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: initiallyExpanded,
          tilePadding: const EdgeInsets.symmetric(horizontal: 12),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          leading: Icon(icon, color: cs.primary, size: 22),
          title: Text(title,
              style:
                  const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800)),
          children: children,
        ),
        ),
      ),
    );
  }
}

/// سطر معلومة (عنوان يمين وقيمة يسار) — يتحمّل القيم الطويلة.
class BladeInfoRow extends StatelessWidget {
  const BladeInfoRow(this.label, this.value,
      {super.key, this.valueColor, this.onCopy, this.onLink});
  final String label;
  final String value;
  final Color? valueColor;
  final VoidCallback? onCopy;
  final VoidCallback? onLink;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final shown = value.trim().isEmpty ? '—' : value;
    final valueText = Text(shown,
        textAlign: TextAlign.end,
        style: TextStyle(
            fontWeight: FontWeight.w700,
            color: onLink != null ? cs.primary : valueColor,
            decoration: onLink != null ? TextDecoration.underline : null));
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // العنوان مرن (حد أعلى 40% من السطر) حتى لا يدفع القيمة خارج الشاشة بالخط الكبير
        Flexible(
          flex: 2,
          child: Text(label,
              style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
        ),
        const SizedBox(width: 12),
        Expanded(
          flex: 3,
          child: onLink != null
              ? InkWell(
                  onTap: onLink,
                  child: Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: valueText))
              : valueText,
        ),
        if (onCopy != null)
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: onCopy,
            child: const Padding(
              padding: EdgeInsets.all(4),
              child: Icon(Icons.copy_rounded, size: 18),
            ),
          ),
      ]),
    );
  }
}

/// خانة معلومة فنية مختصرة (FAT / FDT / الشركة / الرقم التسلسلي).
class BladeTechCell extends StatelessWidget {
  const BladeTechCell({super.key, required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label,
                style: TextStyle(
                    fontSize: 10.5,
                    letterSpacing: .8,
                    color: cs.onSurfaceVariant)),
            const SizedBox(height: 2),
            Text(value.trim().isEmpty ? '—' : value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 13.5, fontWeight: FontWeight.w800)),
          ]),
    );
  }
}

/// شبكة خلايا فنية بعمودين.
class BladeTechGrid extends StatelessWidget {
  const BladeTechGrid({super.key, required this.cells});
  final List<BladeTechCell> cells;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        const gap = 8.0;
        final w = (c.maxWidth - gap) / 2;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [for (final t in cells) SizedBox(width: w, child: t)],
        );
      });
}
