import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/core/theme.dart';

double _contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  final hi = x > y ? x : y, lo = x > y ? y : x;
  return (hi + .05) / (lo + .05);
}

void main() {
  const semantic = [AppTheme.active, AppTheme.nearEnd, AppTheme.expired];

  group('ألوان الحالات الدلالية مقروءة فوق أسطح كل الثيمات', () {
    for (final p in AppTheme.palettes) {
      test('داكن: ${p.name}', () {
        for (final c in semantic) {
          final t = AppTheme.legible(c, p.surface);
          expect(_contrast(t, p.surface), greaterThanOrEqualTo(4.5),
              reason: '${p.id} $c');
        }
        expect(_contrast(p.text, p.surface), greaterThanOrEqualTo(4.5));
      });
    }

    test('فاتح: سطح أبيض', () {
      for (final c in semantic) {
        final t = AppTheme.legible(c, Colors.white);
        expect(_contrast(t, Colors.white), greaterThanOrEqualTo(4.5),
            reason: '$c');
      }
    });

    test('لا يغيّر لوناً مقروءاً أصلاً', () {
      expect(AppTheme.legible(Colors.white, const Color(0xFF0B1220)),
          Colors.white);
    });
  });

  group('اللوحات الفاتحة الست: تباين مقروء وهوية مميزة', () {
    test('ست لوحات تقابل الداكنة بنفس المعرّفات', () {
      expect(AppTheme.lightPalettes.keys.toSet(),
          {for (final p in AppTheme.palettes) p.id});
    });

    for (final p in AppTheme.lightPalettes.values) {
      test('فاتح: ${p.name}', () {
        expect(_contrast(p.text, p.surface), greaterThanOrEqualTo(7));
        expect(_contrast(p.text, p.bg), greaterThanOrEqualTo(7));
        expect(_contrast(p.muted, p.surface), greaterThanOrEqualTo(4.5));
        expect(_contrast(p.primary, p.surface), greaterThanOrEqualTo(4.5));
        expect(_contrast(p.onPrimary, p.primary), greaterThanOrEqualTo(4.5));
        for (final c in semantic) {
          expect(_contrast(AppTheme.legible(c, p.surface), p.surface),
              greaterThanOrEqualTo(4.5));
        }
        final scheme = AppTheme.lightScheme(null, id: p.id);
        expect(scheme.brightness, Brightness.light);
        expect(_contrast(scheme.onPrimary, scheme.primary),
            greaterThanOrEqualTo(4.5));
      });
    }

    test('كل ثيم فاتح له هوية لونية مختلفة', () {
      final primaries = {for (final p in AppTheme.lightPalettes.values) p.primary};
      final backgrounds = {for (final p in AppTheme.lightPalettes.values) p.bg};
      expect(primaries, hasLength(6));
      expect(backgrounds, hasLength(6));
    });
  });
}
