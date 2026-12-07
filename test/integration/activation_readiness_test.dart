// M4: بوابة الجاهزية قبل التحويل — تمنع عند أي شيء مالي/وظيفي غير محسوم.
@Tags(['integration'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/readiness/activation_readiness_guard.dart';

import '../support/relational_env.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late RelationalEnv env;
  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
  });
  tearDown(() => env.tearDown());

  Future<CutoverReadiness> evaluate() =>
      env.read(const ActivationReadinessGuard().evaluate);

  Future<void> quarantine(String entity) async {
    await env.db.insert('import_quarantine', {
      'import_fingerprint': 'test',
      'entity': entity,
      'reason': 'اختبار',
      'raw_json': '{}',
    });
  }

  Future<void> operation(String opId, String status) async {
    await env.db.insert('operations', {
      'op_id': opId,
      'kind': 'payment',
      'status': status,
      'source': 'test',
      'payload_hash': 'h',
      'created_at': '2026-01-01',
    });
  }

  test('قاعدة مهيأة بلا مشاكل: جاهزة', () async {
    final readiness = await evaluate();
    expect(readiness.ready, isTrue);
    expect(readiness.blockers, isEmpty);
  });

  test('حجر مالي يمنع التحويل', () async {
    await quarantine('transaction');
    final readiness = await evaluate();
    expect(readiness.ready, isFalse);
    expect(readiness.blockers.join(' '), contains('transaction'));
  });

  test('حجر غير جوهري يُحذَّر ولا يمنع', () async {
    await quarantine('topLevel');
    final readiness = await evaluate();
    expect(readiness.ready, isTrue);
    expect(readiness.warnings, isNotEmpty);
  });

  test('حجر بكيان غير معروف يمنع (fail-closed)', () async {
    await quarantine('something-unknown');
    expect((await evaluate()).ready, isFalse);
  });

  test('عملية بانتظار المراجعة تمنع', () async {
    await operation('op-review', 'needs_review');
    expect((await evaluate()).ready, isFalse);
  });

  test('نية معلّقة تمنع', () async {
    await operation('op-pending', 'pending');
    expect((await evaluate()).ready, isFalse);
  });

  test('تعارض مفتوح يمنع', () async {
    await env.db.insert('operation_conflicts', {
      'op_id': 'op-1',
      'kind': 'payment',
      'local_json': '{}',
      'reason': 'test',
      'status': 'open',
      'created_at': '2026-01-01',
    });
    expect((await evaluate()).ready, isFalse);
  });
}
