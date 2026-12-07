// M11: بوابة الجاهزية fail-closed — لا تحويل إنتاجي ما دام أي مانع إلزامي مفتوحاً.
@Tags(['integration'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/integration/experimental_relational_mode.dart';
import 'package:wakeel_app/data/integration/release_readiness_guard.dart';

import '../support/relational_env.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late RelationalEnv env;
  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
  });
  tearDown(() => env.tearDown());

  Future<ReleaseReadiness> evaluate({required bool modeEnabled}) =>
      env.read((session) => ReleaseReadinessGuard(
            mode: ExperimentalRelationalMode(enabled: modeEnabled),
          ).evaluate(session));

  test('التحويل ممنوع دائماً ما دامت المانعات العشرة مفتوحة', () async {
    final readiness = await evaluate(modeEnabled: false);
    expect(readiness.canCutOver, isFalse);
    expect(readiness.operationalBlockers, isEmpty);
    expect(readiness.mandatoryBlockers, hasLength(10));
    expect(readiness.mandatoryBlockers.every((b) => !b.resolved), isTrue);
  });

  test('تفعيل العلم التجريبي لا يتجاوز بوابة الجاهزية', () async {
    final readiness = await evaluate(modeEnabled: true);
    expect(readiness.experimentalModeActive, isTrue);
    expect(readiness.canCutOver, isFalse);
    expect(readiness.warnings.join(' '), contains('ممنوع'));
  });

  test('حجر مالي يضيف مانعاً تشغيلياً فوق المانعات الثابتة', () async {
    await env.db.insert('import_quarantine', {
      'import_fingerprint': 'test',
      'entity': 'transaction',
      'reason': 'اختبار',
      'raw_json': '{}',
    });
    final readiness = await evaluate(modeEnabled: false);
    expect(readiness.canCutOver, isFalse);
    expect(readiness.operationalBlockers, isNotEmpty);
  });

  test('معرّفات المانعات الإلزامية موثقة وثابتة', () async {
    final readiness = await evaluate(modeEnabled: false);
    expect(
      readiness.mandatoryBlockers.map((b) => b.id),
      containsAll([
        'sqlcipher',
        'native-engines',
        'archived-debt',
        'milano-json',
        'signal-cache',
        'optical-sentinel',
        'plaintext-leftovers',
        'drive-integration',
        'backup-freshness',
        'restore-coordination',
      ]),
    );
  });
}
