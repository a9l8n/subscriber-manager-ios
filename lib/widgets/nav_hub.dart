import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';

/// عنصر في صفحة تجميعية (المالية / الشبكة): أيقونة + عنوان + وصف + شارة اختيارية.
class HubTile {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final int badge;
  final bool primary;
  const HubTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.badge = 0,
    this.primary = false,
  });
}

/// رقم موجز في أعلى الصفحة التجميعية.
class HubStat {
  final String label;
  final String value;
  final IconData icon;
  final Color? color;
  const HubStat(this.label, this.value, this.icon, {this.color});
}

/// صفحة تجميعية خفيفة: شريط أرقام + بطاقات إجراءات. بلا عمل ثقيل عند البناء،
/// والمحتوى يُعرض كاملاً (لا اقتطاع للنصوص المهمة: تلتف على سطرين).
class NavHubPage extends StatelessWidget {
  final List<HubStat> stats;
  final List<HubTile> tiles;
  final Widget? footer;
  const NavHubPage({
    super.key,
    required this.stats,
    required this.tiles,
    this.footer,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final windows = defaultTargetPlatform == TargetPlatform.windows;
    if (windows && MediaQuery.sizeOf(context).width >= 920) {
      return LayoutBuilder(builder: (context, constraints) {
        final columns = constraints.maxWidth >= 1150 ? 3 : 2;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (stats.isNotEmpty) ...[
              SizedBox(
                width: 245,
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Text('الملخص', style: Theme.of(context).textTheme.titleMedium),
                    for (final stat in stats)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: _stat(cs, stat),
                      ),
                  ],
                ),
              ),
              const VerticalDivider(width: 1),
            ],
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Text('الأدوات', style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 12),
                  LayoutBuilder(builder: (context, area) {
                    final width = (area.maxWidth - (columns - 1) * 12) / columns;
                    return Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        for (final tile in tiles)
                          SizedBox(width: width, child: _tile(context, cs, tile)),
                      ],
                    );
                  }),
                  if (footer != null) ...[const SizedBox(height: 12), footer!],
                ],
              ),
            ),
          ],
        );
      });
    }
    return ListView(
      padding: EdgeInsets.fromLTRB(14, 12, 14, windows ? 24 : 120),
      children: [
        if (stats.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Row(children: [
              for (var i = 0; i < stats.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                Expanded(child: _stat(cs, stats[i])),
              ],
            ]),
          ),
        LayoutBuilder(builder: (context, c) {
          final cols = c.maxWidth >= 560 ? 3 : 2;
          final w = (c.maxWidth - (cols - 1) * 10) / cols;
          return Wrap(spacing: 10, runSpacing: 10, children: [
            for (final t in tiles)
              SizedBox(width: w, child: _tile(context, cs, t)),
          ]);
        }),
        if (footer != null) ...[const SizedBox(height: 12), footer!],
      ],
    );
  }

  Widget _stat(ColorScheme cs, HubStat s) {
    final c = s.color ?? cs.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      decoration: BoxDecoration(
        color: Color.alphaBlend(c.withOpacity(.10), cs.surface),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.withOpacity(.30)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(s.icon, size: 16, color: c),
          const SizedBox(width: 6),
          Flexible(
            child: Text(s.label,
                style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
          ),
        ]),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: Text(s.value,
              style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w900,
                  color: cs.onSurface)),
        ),
      ]),
    );
  }

  Widget _tile(BuildContext context, ColorScheme cs, HubTile t) {
    final bg = t.primary ? cs.primary : cs.surface;
    final fg = t.primary ? cs.onPrimary : cs.onSurface;
    final sub = t.primary ? cs.onPrimary.withOpacity(.85) : cs.onSurfaceVariant;
    return Material(
      color: bg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: t.primary
            ? BorderSide.none
            : BorderSide(color: cs.outlineVariant.withOpacity(.6)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: t.onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: (t.primary ? cs.onPrimary : cs.primary)
                      .withOpacity(.14),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(t.icon,
                    size: 21, color: t.primary ? cs.onPrimary : cs.primary),
              ),
              const Spacer(),
              if (t.badge > 0)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: cs.error,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text('${t.badge}',
                      style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          color: cs.onError)),
                ),
            ]),
            const SizedBox(height: 8),
            Text(t.title,
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: fg)),
            const SizedBox(height: 2),
            Text(t.subtitle,
                style: TextStyle(fontSize: 11.5, height: 1.35, color: sub)),
          ]),
        ),
      ),
    );
  }
}
