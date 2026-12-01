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
}
