import 'package:flutter/material.dart';

class AppTheme {
  static const seed = Color(0xFF2E6BE6);
  // ألوان حالة المشترك (كما في الأصل: أخضر/أصفر/أحمر)
  static const active = Color(0xFF2ECC71);
  static const nearEnd = Color(0xFFF5A623);
  static const expired = Color(0xFFE5484D);

  static ThemeData light = ThemeData(
    useMaterial3: true,
    colorSchemeSeed: seed,
    brightness: Brightness.light,
    scaffoldBackgroundColor: const Color(0xFFFAF8FC),
  );
  static ThemeData dark = ThemeData(
    useMaterial3: true,
    colorSchemeSeed: seed,
    brightness: Brightness.dark,
    scaffoldBackgroundColor: const Color(0xFF17181E),
  );
}
