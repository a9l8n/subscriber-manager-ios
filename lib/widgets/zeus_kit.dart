import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show NumberFormat;

import '../core/i18n.dart';
import '../core/semantic_colors.dart';

/// مكونات هوية ZEUS ELITE للشاشات الجديدة (المخزون/المبيعات/الضمان/الماسح).
///
/// مبادئ: ألوان من الثيم الحالي فقط (ست لوحات × فاتح/داكن)، حدود رفيعة بدل
/// الظلال، تدرجات ثابتة بلا Blur ولا شفافية ثقيلة، أرقام كبيرة بخط موحّد العرض.
/// لا يمس هذا الملف أي شاشة قديمة ولا المحرك المالي.
class Z {
  Z._();

  static bool get desktop {
    if (kIsWeb) return false;
    return Platform.isWindows || Platform.isMacOS || Platform.isLinux;
  }

  /// عدد أعمدة البطاقات حسب العرض المتاح.
  static int columns(double width) =>
      width >= 1100 ? 3 : (width >= 720 ? 2 : 1);

  static final _n = NumberFormat('#,###', 'en');
  static String fmt(num v) => _n.format(v.round());
  static String money(num v) => '${fmt(v)} ${Tr.t('د.ع')}';

  static const tabular = [FontFeature.tabularFigures()];
}

/// ألوان مشتقة من الثيم الحالي.
class ZTone {
  ZTone(BuildContext context)
      : scheme = Theme.of(context).colorScheme,
        sem = SemanticColors.of(context),
        dark = Theme.of(context).brightness == Brightness.dark;

  final ColorScheme scheme;
  final SemanticColors sem;
  final bool dark;

  Color get bg => scheme.surface;
  Color get accent => scheme.primary;
  Color get text => scheme.onSurface;
  Color get muted => scheme.onSurface.withValues(alpha: dark ? .62 : .60);
  Color get line => scheme.outline.withValues(alpha: dark ? .55 : .75);
  Color get ok => sem.ok;
  Color get warn => sem.warn;
  Color get bad => sem.bad;
  Color get info => sem.info;

  /// سطح البطاقة: تدرج هادئ من السطح إلى مزيج بسيط من اللون الرئيسي.
  LinearGradient get panel => LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color.alphaBlend(
              accent.withValues(alpha: dark ? .05 : .035), scheme.surface),
          scheme.surface,
        ],
      );

  /// سطح البطل (الرقم الرئيسي): تدرج أقوى قليلاً بهوية الثيم.
  LinearGradient get hero => LinearGradient(
        begin: AlignmentDirectional.topStart,
        end: AlignmentDirectional.bottomEnd,
        colors: [
          Color.alphaBlend(
              accent.withValues(alpha: dark ? .26 : .16), scheme.surface),
          Color.alphaBlend(
              accent.withValues(alpha: dark ? .06 : .04), scheme.surface),
        ],
      );
}

/// خلفية الصفحة: لون الثيم مع توهج لوني خفيف أعلى الصفحة (تدرج ثابت).
class ZBackdrop extends StatelessWidget {
  const ZBackdrop({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final t = ZTone(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: const Alignment(0, -.35),
          colors: [
            t.accent.withValues(alpha: t.dark ? .14 : .09),
            t.accent.withValues(alpha: 0)
          ],
        ),
      ),
      child: child,
    );
  }
}

/// يحدّ عرض المحتوى على الشاشات العريضة (Windows/تابلت) ويوسّطه.
class ZPage extends StatelessWidget {
  const ZPage({super.key, required this.child, this.maxWidth = 1180});
  final Widget child;
  final double maxWidth;
  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth), child: child),
      );
}

/// بطاقة بحد رفيع وتدرج هادئ؛ قابلة للنقر بتأثير لمس مقيّد بالحواف.
class ZCard extends StatelessWidget {
  const ZCard({
    super.key,
    required this.child,
    this.onTap,
    this.padding = const EdgeInsets.all(16),
    this.hero = false,
    this.radius = 22,
    this.accentEdge,
  });
  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;
  final bool hero;
  final double radius;

  /// خط لوني رفيع على الحافة (حالة الصنف مثلاً).
  final Color? accentEdge;

  @override
  Widget build(BuildContext context) {
    final t = ZTone(context);
    final r = BorderRadius.circular(radius);
    Widget body = Padding(padding: padding, child: child);
    if (accentEdge != null) {
      body = Stack(children: [
        PositionedDirectional(
          top: 14,
          bottom: 14,
          start: 0,
          child: Container(
            width: 3.5,
            decoration: BoxDecoration(
              color: accentEdge,
              borderRadius: const BorderRadiusDirectional.horizontal(
                  end: Radius.circular(4)),
            ),
          ),
        ),
        body,
      ]);
    }
    return RepaintBoundary(
        child: Container(
      decoration: BoxDecoration(
        gradient: hero ? t.hero : t.panel,
        borderRadius: r,
        border:
            Border.all(color: hero ? t.accent.withValues(alpha: .35) : t.line),
      ),
      // بلا قصّ مضاد للتعرّج (Clip.antiAlias) عمداً: كان يُنشئ طبقة قصّ لكل بطاقة
      // ويضاعف زمن الـRaster؛ حدود الرسم تبقى ضمن الحواف المستديرة بحكم الحشوة.
      child: Material(
        type: MaterialType.transparency,
        child: onTap == null
            ? body
            : InkWell(borderRadius: r, onTap: onTap, child: body),
      ),
    ));
  }
}

/// رأس الشاشة: عنوان كبير وسطر ثانوي وإجراءات.
class ZHeader extends StatelessWidget {
  const ZHeader(
      {super.key,
      required this.title,
      this.subtitle,
      this.leading,
      this.actions = const []});
  final String title;
  final String? subtitle;
  final Widget? leading;
  final List<Widget> actions;
  @override
  Widget build(BuildContext context) {
    final t = ZTone(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
      child: Row(children: [
        if (leading != null) ...[leading!, const SizedBox(width: 10)],
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title,
                style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: t.text,
                    height: 1.15)),
            if (subtitle != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(subtitle!,
                    style: TextStyle(
                        fontSize: 12.5,
                        color: t.muted,
                        fontWeight: FontWeight.w500)),
              ),
          ]),
        ),
        ...actions,
      ]),
    );
  }
}

/// عنوان قسم صغير بخط علوي.
class ZSection extends StatelessWidget {
  const ZSection(this.title, {super.key, this.trailing});
  final String title;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) {
    final t = ZTone(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
      child: Row(children: [
        Container(
            width: 4,
            height: 14,
            decoration: BoxDecoration(
                color: t.accent, borderRadius: BorderRadius.circular(2))),
        const SizedBox(width: 8),
        Expanded(
            child: Text(title,
                style: TextStyle(
                    fontSize: 14, fontWeight: FontWeight.w800, color: t.text))),
        if (trailing != null) trailing!,
      ]),
    );
  }
}

/// رقم كبير موحّد العرض مع عنوان صغير.
class ZStat extends StatelessWidget {
  const ZStat(
      {super.key,
      required this.label,
      required this.value,
      this.unit,
      this.color,
      this.icon,
      this.big = false});
  final String label;
  final String value;
  final String? unit;
  final Color? color;
  final IconData? icon;
  final bool big;
  @override
  Widget build(BuildContext context) {
    final t = ZTone(context);
    final c = color ?? t.text;
    return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            if (icon != null) ...[
              Icon(icon, size: 15, color: color ?? t.muted),
              const SizedBox(width: 5)
            ],
            Flexible(
                child: Text(label,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12,
                        color: t.muted,
                        fontWeight: FontWeight.w600))),
          ]),
          const SizedBox(height: 4),
          Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(value,
                        style: TextStyle(
                            fontSize: big ? 34 : 22,
                            fontWeight: FontWeight.w800,
                            color: c,
                            fontFeatures: Z.tabular,
                            height: 1.05)),
                  ),
                ),
                if (unit != null) ...[
                  const SizedBox(width: 5),
                  Text(unit!,
                      style: TextStyle(
                          fontSize: big ? 14 : 11.5,
                          color: t.muted,
                          fontWeight: FontWeight.w600)),
                ],
              ]),
        ]);
  }
}

/// حبة حالة صغيرة.
class ZPill extends StatelessWidget {
  const ZPill(this.text, {super.key, required this.color, this.icon});
  final String text;
  final Color color;
  final IconData? icon;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
        decoration: BoxDecoration(
          color: color.withValues(alpha: .14),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withValues(alpha: .35)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 4)
          ],
          Text(text,
              style: TextStyle(
                  fontSize: 11.5, fontWeight: FontWeight.w700, color: color)),
        ]),
      );
}

/// شريط تقدّم رفيع.
class ZBar extends StatelessWidget {
  const ZBar(
      {super.key, required this.value, required this.color, this.height = 6});
  final double value;
  final Color color;
  final double height;
  @override
  Widget build(BuildContext context) {
    final t = ZTone(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(height),
      child: Stack(children: [
        Container(height: height, color: t.line.withValues(alpha: .45)),
        FractionallySizedBox(
          widthFactor: value.clamp(0.0, 1.0),
          child: Container(height: height, color: color),
        ),
      ]),
    );
  }
}

/// أيقونة داخل رقاقة ملوّنة.
class ZIconChip extends StatelessWidget {
  const ZIconChip(this.icon, {super.key, this.color, this.size = 40});
  final IconData icon;
  final Color? color;
  final double size;
  @override
  Widget build(BuildContext context) {
    final c = color ?? ZTone(context).accent;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: c.withValues(alpha: .14),
        borderRadius: BorderRadius.circular(size * .32),
      ),
      child: Icon(icon, size: size * .5, color: c),
    );
  }
}

/// تبويب مقسّم (Segmented) بكبسولة محددة؛ بديل TabBar الافتراضي.
class ZTabs extends StatelessWidget {
  const ZTabs(
      {super.key,
      required this.labels,
      required this.index,
      required this.onChanged,
      this.icons});
  final List<String> labels;
  final List<IconData>? icons;
  final int index;
  final ValueChanged<int> onChanged;
  @override
  Widget build(BuildContext context) {
    final t = ZTone(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 4),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: t.scheme.onSurface.withValues(alpha: t.dark ? .05 : .045),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: t.line.withValues(alpha: .6)),
      ),
      child: Row(children: [
        for (var i = 0; i < labels.length; i++)
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => onChanged(i),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOut,
                padding: EdgeInsets.symmetric(vertical: Z.desktop ? 9 : 11),
                decoration: BoxDecoration(
                  color: i == index
                      ? t.accent.withValues(alpha: t.dark ? .20 : .14)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(14),
                  border: i == index
                      ? Border.all(color: t.accent.withValues(alpha: .45))
                      : null,
                ),
                child:
                    Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  if (icons != null) ...[
                    Icon(icons![i],
                        size: 16, color: i == index ? t.accent : t.muted),
                    const SizedBox(width: 6),
                  ],
                  Flexible(
                    child: Text(labels[i],
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight:
                                i == index ? FontWeight.w800 : FontWeight.w600,
                            color: i == index ? t.accent : t.muted)),
                  ),
                ]),
              ),
            ),
          ),
      ]),
    );
  }
}

/// رقاقة فلتر.
class ZFilter extends StatelessWidget {
  const ZFilter(
      {super.key,
      required this.label,
      required this.selected,
      required this.onTap,
      this.count});
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final int? count;
  @override
  Widget build(BuildContext context) {
    final t = ZTone(context);
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
        decoration: BoxDecoration(
          color:
              selected ? t.accent.withValues(alpha: .16) : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
              color: selected ? t.accent.withValues(alpha: .55) : t.line),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(label,
              style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: selected ? t.accent : t.muted)),
          if (count != null) ...[
            const SizedBox(width: 6),
            Text('$count',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: selected ? t.accent : t.muted,
                    fontFeatures: Z.tabular)),
          ],
        ]),
      ),
    );
  }
}

/// زر رئيسي بتدرج الهوية وآخر ثانوي بحد.
class ZButton extends StatelessWidget {
  const ZButton(this.label,
      {super.key,
      required this.onPressed,
      this.icon,
      this.primary = true,
      this.compact = false});
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool primary;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final t = ZTone(context);
    final enabled = onPressed != null;
    final fg = primary ? t.scheme.onPrimary : t.accent;
    final child = Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (icon != null) ...[
            Icon(icon, size: compact ? 16 : 19, color: enabled ? fg : t.muted),
            const SizedBox(width: 7)
          ],
          Flexible(
              child: Text(label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: compact ? 12.5 : 14.5,
                      fontWeight: FontWeight.w800,
                      color: enabled ? fg : t.muted))),
        ]);
    final button = Container(
      decoration: BoxDecoration(
        gradient: primary && enabled
            ? LinearGradient(colors: [
                t.accent,
                Color.lerp(t.accent, t.scheme.tertiary, .35)!
              ])
            : null,
        color: primary && !enabled ? t.line : null,
        borderRadius: BorderRadius.circular(compact ? 12 : 16),
        border:
            primary ? null : Border.all(color: t.accent.withValues(alpha: .5)),
      ),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPressed,
        child: Padding(
          padding: EdgeInsets.symmetric(
              horizontal: compact ? 12 : 18,
              vertical: compact ? 8 : (Z.desktop ? 12 : 14)),
          child: child,
        ),
      ),
    );
    return enabled ? button : Opacity(opacity: .55, child: button);
  }
}

/// حالة فارغة مصمَّمة.
class ZEmpty extends StatelessWidget {
  const ZEmpty({super.key, required this.icon, required this.text, this.hint, this.action});
  final IconData icon;
  final String text;
  final String? hint;
  final Widget? action;
  @override
  Widget build(BuildContext context) {
    final t = ZTone(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ZIconChip(icon, size: 64, color: t.muted),
          const SizedBox(height: 14),
          Text(text,
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w700, color: t.text)),
          if (hint != null)
            Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(hint!,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12.5, color: t.muted))),
          if (action != null) Padding(padding: const EdgeInsets.only(top: 16), child: action!),
        ]),
      ),
    );
  }
}

/// حقل إدخال بهوية ZEUS: عنوان علوي صغير وخلفية هادئة وحد عند التركيز.
ThemeData zForm(BuildContext context) {
  final t = ZTone(context);
  final theme = Theme.of(context);
  OutlineInputBorder b(Color c, [double w = 1]) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: c, width: w));
  return theme.copyWith(
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: t.scheme.onSurface.withValues(alpha: t.dark ? .05 : .035),
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
      labelStyle: TextStyle(color: t.muted, fontSize: 13),
      border: b(t.line),
      enabledBorder: b(t.line.withValues(alpha: .7)),
      focusedBorder: b(t.accent, 1.5),
      errorBorder: b(t.bad),
      focusedErrorBorder: b(t.bad, 1.5),
    ),
  );
}
