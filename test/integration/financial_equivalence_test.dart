// أداة التحقق من التكافؤ المالي (M0): تُشغَّل على مسار الاستيراد الحقيقي
// (AppState.importBackup → FinanceEngine/DebtLedger) وتقارن بصمات ذهبية.
//
// التشغيل (يتطلب إضافة sqflite_common_ffi مؤقتاً كما في quality gate):
//   flutter test --tags integration test/integration/financial_equivalence_test.dart
// لتحديث البصمات الذهبية بعد مراجعة يدوية مقصودة:
//   $env:UPDATE_GOLDENS='1'; flutter test --tags integration test/integration/financial_equivalence_test.dart
//
// البيانات اصطناعية بالكامل: لا مشتركين حقيقيين ولا شبكة ولا بوابة.
@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/ftth_api.dart';

import '../support/financial_fingerprint.dart';
import '../support/financial_fixtures.dart';

const _goldenPath = 'test/fixtures/financial_fingerprints.golden.json';

int _dbSeq = 0;

Future<AppState> _openFresh() async {
  final s = AppState.forTest(
    api: FtthApi(client: MockClient((_) async => http.Response('{}', 404))),
    dbName: 'm0_fp_${DateTime.now().microsecondsSinceEpoch}_${_dbSeq++}.db',
  );
  s.notifier = (id, title, body, {String payload = ''}) async {};
  await s.loadLocal();
  return s;
}

/// البصمة بلا حقول التشخيص التي تتغير عندما تُزال الصفوف المحذوفة معتمداً
/// (لا تؤثر في أي مبلغ أو رصيد).
Map<String, dynamic> _monetary(Map<String, dynamic> fp) {
  final copy = Map<String, dynamic>.from(fp);
  copy.remove('excludedCount');
  copy.remove('issues');
  return copy;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  final goldenFile = File(_goldenPath);
  final update = Platform.environment['UPDATE_GOLDENS'] == '1';
  Map<String, dynamic> golden = goldenFile.existsSync()
      ? Map<String, dynamic>.from(
          jsonDecode(goldenFile.readAsStringSync()) as Map)
      : <String, dynamic>{};

  for (final fixture in financialFixtures.entries) {
    test('تكافؤ مالي: ${fixture.key}', () async {
      final source = await _openFresh();
      await source.importBackup(fixture.value(), merge: false);
      final fingerprint = captureFinancialFingerprint(source);

      if (update) {
        golden[fixture.key] = canonicalize(fingerprint);
        goldenFile.parent.createSync(recursive: true);
        goldenFile.writeAsStringSync(
            const JsonEncoder.withIndent('  ').convert(golden));
      } else {
        expect(golden.containsKey(fixture.key), isTrue,
            reason: 'لا بصمة ذهبية لـ ${fixture.key}; شغّل بـ UPDATE_GOLDENS=1 بعد المراجعة');
        final diff = financialDiff(golden[fixture.key], fingerprint);
        expect(diff, isEmpty,
            reason: 'اختلاف مالي في ${fixture.key}:\n${diff.take(30).join('\n')}');
      }

      // ذهاب وعودة عبر التصدير/الاستيراد: لا تتغير أي نتيجة مالية.
      final exported = source.exportBackup();
      final restored = await _openFresh();
      await restored.importBackup(exported, merge: false);
      final diffRoundTrip =
          financialDiff(fingerprint, captureFinancialFingerprint(restored));
      expect(diffRoundTrip, isEmpty,
          reason: 'التصدير/الاستيراد غيّر البصمة المالية:\n${diffRoundTrip.take(30).join('\n')}');

      // استيراد نفس الحالة مرة ثانية بوضع الدمج.
      // ملاحظة سلوكية مسجّلة من خط الأساس: دمج الحركات المحذوفة معتمداً (tombstone)
      // يزيل صفوفها من القائمة نهائياً، فلا تظهر لاحقاً كـ«مستبعدة». المال لا يتغير،
      // لذلك نقارن البصمة النقدية/المالية كاملةً، ونتحقق أن الدمج الثاني مطابق تماماً.
      await restored.importBackup(exported, merge: true);
      final afterMerge = captureFinancialFingerprint(restored);
      final diffMerge = financialDiff(_monetary(fingerprint), _monetary(afterMerge));
      expect(diffMerge, isEmpty,
          reason: 'الدمج غيّر النتائج المالية:\n${diffMerge.take(30).join('\n')}');
      await restored.importBackup(exported, merge: true);
      final diffMerge2 =
          financialDiff(afterMerge, captureFinancialFingerprint(restored));
      expect(diffMerge2, isEmpty,
          reason: 'الدمج الثاني ليس idempotent:\n${diffMerge2.take(30).join('\n')}');
    });
  }

  test('التصدير ينزع الأسرار الاصطناعية', () async {
    const fakeSecret = 'SYNTHETIC-SECRET-DO-NOT-USE';
    final s = await _openFresh();
    await s.importBackup({
      'version': 1,
      'customers': [
        {'id': 'C1', 'name': 'مشترك تجريبي', 'portalSubscriptionId': 'S1'}
      ],
      'transactions': [
        {'id': 'T1', 'type': 'income', 'amount': 1000, 'customerId': 'C1'}
      ],
      'closedPeriods': <Object>[],
      'settings': {
        'portalPassword': fakeSecret,
        'googleRefreshToken': fakeSecret,
        'accessToken': fakeSecret,
        'safeSetting': 'value-kept',
      },
    }, merge: false);
    final exported = jsonEncode(s.exportBackup());
    expect(exported, isNot(contains(fakeSecret)));
    expect(exported, contains('value-kept'));
  });
}
