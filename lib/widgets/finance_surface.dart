import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;

String financeDateTime(DateTime? time) {
  if (time == null) return 'غير مسجّل';
  final digits = DateFormat('dd/MM/yyyy - hh:mm', 'en').format(time);
  return '\u2066$digits\u2069 ${time.hour < 12 ? 'ص' : 'م'}';
}

/// Local styling for the finance workspace and its forms.
class FinanceSurface extends StatelessWidget {
  const FinanceSurface({
    super.key,
    required this.child,
    this.onTap,
    this.color,
    this.padding = const EdgeInsets.all(16),
  });

  final Widget child;
  final VoidCallback? onTap;
  final Color? color;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final content = Padding(padding: padding, child: child);
    return Material(
      color: color ?? scheme.surface,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: onTap == null ? content : InkWell(onTap: onTap, child: content),
    );
  }
}

ThemeData financeFormTheme(BuildContext context) {
  final theme = Theme.of(context);
  final scheme = theme.colorScheme;
  final border = UnderlineInputBorder(
    borderRadius: BorderRadius.circular(12),
    borderSide: BorderSide.none,
  );
  return theme.copyWith(
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: Color.alphaBlend(
        scheme.onSurface.withValues(alpha: .045),
        theme.scaffoldBackgroundColor,
      ),
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(vertical: 9, horizontal: 12),
      border: border,
      enabledBorder: border,
      focusedBorder:
          border.copyWith(borderSide: BorderSide(color: scheme.primary)),
      errorBorder: border.copyWith(borderSide: BorderSide(color: scheme.error)),
      focusedErrorBorder:
          border.copyWith(borderSide: BorderSide(color: scheme.error)),
    ),
  );
}
