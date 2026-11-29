import '../widgets/fx.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// ثيمان مريحان للعين: «ورق دافئ» (فاتح) و«زمردي زجاجي» (داكن).
/// بدون أسود حاد أو أبيض ساطع، وتباين معتدل.
class AppTheme {
  static const seed = Color(0xFF2F7D6B);
  // ألوان حالة المشترك
  static const active = Color(0xFF2E9E6B);
  static const nearEnd = Color(0xFFD9922B);
  static const expired = Color(0xFFCB4F46);

  static ThemeData light = _build(
    brightness: Brightness.light,
    primary: const Color(0xFF2F6BE8),
    onPrimary: const Color(0xFFFFFFFF),
    background: const Color(0xFFF6F0FB),
    surface: const Color(0xFFFFFFFF),
    outline: const Color(0xFFE6DCF2),
    text: const Color(0xFF1F2340),
  );

  // «منتصف الليل»: خلفية كحلية عميقة وأسطح زرقاء رمادية، بلون أساسي أزرق
  // يطابق أزرار التطبيق، والأخضر محفوظ لحالة «فعّال» والواصل فقط.
  static ThemeData dark = _build(
    brightness: Brightness.dark,
    primary: const Color(0xFF5B8CFF),
    onPrimary: const Color(0xFF07122B),
    background: const Color(0xFF0B1220),
    surface: const Color(0xFF141D31),
    outline: const Color(0xFF223049),
    text: const Color(0xFFE8EEFB),
  );

  static ThemeData _build({
    required Brightness brightness,
    required Color primary,
    required Color onPrimary,
    required Color background,
    required Color surface,
    required Color outline,
    required Color text,
  }) {
    final base = ColorScheme.fromSeed(seedColor: primary, brightness: brightness);
    final scheme = base.copyWith(
      primary: primary,
      onPrimary: onPrimary,
      surface: surface,
      onSurface: text,
      outline: outline,
      outlineVariant: outline,
    );
    final themed = ThemeData(
      useMaterial3: true,
      pageTransitionsTheme: const PageTransitionsTheme(builders: {
        TargetPlatform.android: SoftPageTransitions(),
        TargetPlatform.iOS: SoftPageTransitions(),
        TargetPlatform.windows: SoftPageTransitions(),
        TargetPlatform.macOS: SoftPageTransitions(),
      }),
      colorScheme: scheme,
      scaffoldBackgroundColor: background,
      canvasColor: background,
      dividerColor: outline,
      appBarTheme: AppBarTheme(
        backgroundColor: background,
        foregroundColor: text,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: outline),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: surface,
        indicatorColor: primary.withOpacity(0.18),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        ),
      ),
    );
    return themed.copyWith(
      textTheme: GoogleFonts.cairoTextTheme(themed.textTheme),
      primaryTextTheme: GoogleFonts.cairoTextTheme(themed.primaryTextTheme),
    );
  }
}
