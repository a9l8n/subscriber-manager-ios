import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../services/app_state.dart';

/// الشريط السفلي العائم الزجاجي — مشترك بين الشاشة الرئيسية وتفاصيل المشترك.
class GlassNavBar extends StatelessWidget {
  final List<int> order;
  final int selected;
  final ValueChanged<int> onSelect;
  final VoidCallback? onAdd;
  const GlassNavBar({
    this.onAdd,
    super.key,
    required this.order,
    required this.selected,
    required this.onSelect,
  });

  /// الترتيب المحفوظ للتبويبات الأربعة (الرئيسية والمشتركون ثابتان بالأول). زر الإضافة المركزي يبقى بالوسط.
  static List<int> savedOrder() {
    final value = AppState.i.settings['bottomNavOrder'];
    const fallback = [0, 1, 2, 3];
    if (value is! List) return fallback;
    // قيم قديمة بخمس عناصر: يُحذف الفهرس 4 (المزيد سابقاً) ويبقى الترتيب المحفوظ للباقي.
    final order = value
        .whereType<num>()
        .map((item) => item.toInt())
        .where((item) => item != 4)
        .toList();
    if (order.length != 4 ||
        order.toSet().length != 4 ||
        order.any((item) => item < 0 || item > 3) ||
        order[0] != 0 ||
        order[1] != 1) {
      return fallback;
    }
    return order;
  }

  @override
  Widget build(BuildContext context) {
    const items = <(IconData, IconData, String)>[
      (Icons.home_outlined, Icons.home_rounded, 'الرئيسية'),
      (Icons.people_outline_rounded, Icons.people_rounded, 'المشتركون'),
      (Icons.account_balance_wallet_outlined,
          Icons.account_balance_wallet_rounded, 'المالية'),
      (Icons.network_check_rounded, Icons.network_check_rounded, 'الشبكة'),
    ];
    final entries = <int>[...order];
    if (onAdd != null) entries.insert(entries.length >= 2 ? 2 : entries.length, -1);
    final cs = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    // الشريط يتبع ثيم التطبيق: اللون الرئيسي للتمييز وسطح الثيم للزجاج
    final accent = cs.primary;
    final glass = dark
        ? Color.alphaBlend(
            cs.primary.withOpacity(.07), cs.surface.withOpacity(.78))
        : Colors.white.withOpacity(.72);
    final border = dark
        ? cs.primary.withOpacity(.28)
        : Colors.black.withOpacity(.08);
    final idle = dark ? cs.onSurface.withOpacity(.72) : cs.onSurfaceVariant;
    final inset = MediaQuery.of(context).padding.bottom;
    // أنزل الشريط: نقلل المسافة السفلية (الآيفون ≈34) إلى ≈14
    final lift = inset > 18 ? inset - 20 : inset;
    return SafeArea(
      top: false,
      bottom: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(14, 0, 14, lift + 2),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(34),
          child: BackdropFilter(
            filter: ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24),
            child: Container(
              height: 74,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              decoration: BoxDecoration(
                color: glass,
                borderRadius: BorderRadius.circular(34),
                border: Border.all(color: border),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(dark ? .35 : .10),
                    blurRadius: 24,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: Row(
                children: [
                  for (final index in entries)
                    if (index == -1)
                      Expanded(
                        child: Center(
                          child: GestureDetector(
                            onTap: onAdd,
                            child: Container(
                              width: 46,
                              height: 46,
                              decoration: BoxDecoration(
                                color: accent,
                                shape: BoxShape.circle,
                                boxShadow: [
                                  BoxShadow(
                                    color: accent.withOpacity(.45),
                                    blurRadius: 14,
                                    offset: const Offset(0, 4),
                                  ),
                                ],
                              ),
                              child: Icon(Icons.add_rounded,
                                  color: cs.onPrimary, size: 27),
                            ),
                          ),
                        ),
                      )
                    else
                    Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => onSelect(index),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOutCubic,
                          margin: const EdgeInsets.symmetric(
                              horizontal: 2, vertical: 7),
                          decoration: BoxDecoration(
                            color: selected == index
                                ? accent.withOpacity(dark ? .20 : .16)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(26),
                            border: Border.all(
                              color: selected == index
                                  ? accent.withOpacity(.35)
                                  : Colors.transparent,
                            ),
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                selected == index
                                    ? items[index].$2
                                    : items[index].$1,
                                size: 25,
                                color: selected == index ? accent : idle,
                              ),
                              const SizedBox(height: 3),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  items[index].$3,
                                  maxLines: 1,
                                  softWrap: false,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: selected == index
                                        ? FontWeight.w800
                                        : FontWeight.w600,
                                    color: selected == index ? accent : idle,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
