import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/server/api_tokens.dart';
import 'package:wakeel_app/server/audit_log.dart';
import 'package:wakeel_app/server/permissions.dart';
import 'package:wakeel_app/server/rate_limiter.dart';

void main() {
  group('الأدوار والصلاحيات', () {
    test('المالك يملك كل الصلاحيات', () {
      expect(ApiRole.owner.permissions, Permission.all);
    });

    test('المدير لا يملك إدارة السيرفر ولا استعادة النسخ', () {
      expect(ApiRole.manager.permissions, isNot(contains(Permission.serverAdmin)));
      expect(ApiRole.manager.permissions,
          isNot(contains(Permission.backupRestore)));
      expect(ApiRole.manager.permissions, contains(Permission.financeWrite));
    });

    test('الموظف يكتب المالية والمشتركين ولا يدير السيرفر أو المخزون', () {
      expect(ApiRole.employee.permissions, contains(Permission.financeWrite));
      expect(ApiRole.employee.permissions,
          contains(Permission.subscribersWrite));
      expect(ApiRole.employee.permissions,
          isNot(contains(Permission.serverAdmin)));
      expect(ApiRole.employee.permissions,
          isNot(contains(Permission.inventoryWrite)));
    });

    test('المشاهد للقراءة فقط', () {
      for (final p in ApiRole.viewer.permissions) {
        expect(p.endsWith('.read') || p == Permission.settingsRead, isTrue,
            reason: p);
      }
    });

    test('تحليل الدور يرفض القيم غير المعروفة', () {
      expect(ApiRole.tryParse('owner'), ApiRole.owner);
      expect(ApiRole.tryParse('root'), isNull);
      expect(ApiRole.tryParse(null), isNull);
    });
  });

  group('الرموز', () {
    test('الرمز عشوائي طويل وبادئته معروفة', () {
      final rng = Random(1);
      final tokens = {for (var i = 0; i < 100; i++) ApiTokens.newToken(rng)};
      expect(tokens.length, 100);
      for (final t in tokens) {
        expect(t.startsWith(ApiTokens.tokenPrefix), isTrue);
        expect(t.length, greaterThan(40));
      }
    });

    test('التجزئة ثابتة ولا تعيد الرمز', () async {
      const token = 'mil_example-token-value';
      final a = await ApiTokens.hash(token);
      final b = await ApiTokens.hash(token);
      final c = await ApiTokens.hash('${token}x');
      expect(a, b);
      expect(a, isNot(c));
      expect(a, isNot(contains(token)));
      expect(a.length, 64);
    });

    test('رمز الاقتران بصيغة مجموعات قابلة للقراءة', () {
      final code = ApiTokens.newPairingCode(Random(2));
      expect(code, matches(RegExp(r'^[A-Z2-9]{4}(-[A-Z2-9]{4}){3}$')));
    });

    test('كشف شكل الرمز', () {
      expect(ApiTokens.looksLikeToken('mil_abc'), isTrue);
      expect(ApiTokens.looksLikeToken('password123'), isFalse);
    });
  });

  group('محدّد المعدل', () {
    test('يسمح بالحد ثم يرفض مع مهلة', () {
      var now = DateTime.utc(2026, 1, 1);
      final limiter = RateLimiter(
          capacity: 5,
          perWindow: const Duration(minutes: 1),
          clock: () => now);
      for (var i = 0; i < 5; i++) {
        expect(limiter.tryAcquire('ip'), isNull);
      }
      expect(limiter.tryAcquire('ip'), isNotNull);
      expect(limiter.retryAfter('ip'), greaterThan(Duration.zero));
      // مفتاح آخر مستقل.
      expect(limiter.tryAcquire('other'), isNull);
    });

    test('يتجدد مع الوقت', () {
      var now = DateTime.utc(2026, 1, 1);
      final limiter = RateLimiter(
          capacity: 2,
          perWindow: const Duration(seconds: 2),
          clock: () => now);
      expect(limiter.tryAcquire('k'), isNull);
      expect(limiter.tryAcquire('k'), isNull);
      expect(limiter.tryAcquire('k'), isNotNull);
      now = now.add(const Duration(seconds: 2));
      expect(limiter.tryAcquire('k'), isNull);
    });

    test('التقليم يزيل الدلاء الخاملة الممتلئة فقط', () {
      var now = DateTime.utc(2026, 1, 1);
      final limiter = RateLimiter(
          capacity: 1,
          perWindow: const Duration(seconds: 1),
          clock: () => now);
      limiter.tryAcquire('full-soon');
      now = now.add(const Duration(hours: 2));
      limiter.tryAcquire('active');
      limiter.prune();
      expect(limiter.trackedKeys, 1);
    });
  });

  group('تنقية سجل التدقيق', () {
    test('يحجب المفاتيح الحساسة والرموز المكتشفة', () {
      final cleaned = AuditLog.sanitize({
        'password': 'hunter2',
        'nested': {
          'access_token': 'abc',
          'pairingCode': 'ABCD-EFGH',
          'safe': 'value',
        },
        'tokenValue': 'mil_secret-token',
        'list': [
          {'secret': 'x'},
          'mil_another',
          'plain',
        ],
      }) as Map<String, Object?>;

      expect(cleaned['password'], '[redacted]');
      expect((cleaned['nested'] as Map)['access_token'], '[redacted]');
      expect((cleaned['nested'] as Map)['pairingCode'], '[redacted]');
      expect((cleaned['nested'] as Map)['safe'], 'value');
      expect(cleaned['tokenValue'], '[redacted]');
      final list = cleaned['list'] as List;
      expect((list[0] as Map)['secret'], '[redacted]');
      expect(list[1], '[redacted]');
      expect(list[2], 'plain');
    });
  });
}
