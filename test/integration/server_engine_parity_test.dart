// تكافؤ محرك السيرفر (`FinancialDashboard` على القاعدة العلائقية) مع محرك
// التطبيق الأصلي (`AppState.finance`) على نفس البيانات الاصطناعية.
@Tags(['integration'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wakeel_app/data/db/unit_of_work.dart';
import 'package:wakeel_app/data/finance/financial_dashboard.dart';
import 'package:wakeel_app/data/import/relational_state_writer.dart';
import 'package:wakeel_app/data/operations/financial_workflow_service.dart';
import 'package:wakeel_app/data/write/financial_write_session.dart';
import 'package:wakeel_app/server/domain/finance_routes.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/finance/finance_engine.dart';
import 'package:wakeel_app/services/finance/finance_time.dart';
import 'package:wakeel_app/services/ftth_api.dart';

import '../support/financial_fingerprint.dart';
import '../support/financial_fixtures.dart';
import '../support/relational_env.dart';

int _seq = 0;

Future<AppState> _app(Map<String, dynamic> state) async {
  final app = AppState.forTest(
    api: FtthApi(client: MockClient((_) async => http.Response('{}', 404))),
    dbName: 'parity_${DateTime.now().microsecondsSinceEpoch}_${_seq++}.db',
  );
  app.notifier = (id, title, body, {String payload = ''}) async {};
  await app.loadLocal();
  await app.importBackup(state, merge: false);
  return app;
}

Map<String, Object?> _view(FinanceEngine engine) => {
      for (final entry in {
        'all': FinRange.all,
        '2026-01': FinRange.monthOf('2026-01'),
        '2026-02': FinRange.monthOf('2026-02'),
      }.entries)
        entry.key: financeSummaryJson(engine.summarize(entry.value)),
      'ambiguous': engine.ambiguous.toList()..sort(),
      'opening': {
        for (final o in engine.opening.entries)
          if (o.value.base != 0 || o.value.cutoff != 0)
            o.key: [o.value.base, o.value.cutoff],
      },
    };

/// حالتان لا تغطيهما الحالات الذهبية.
final Map<String, Map<String, dynamic> Function()> _extra = {
  'two_customers_one_subscription': () => {
        'version': 1,
        'customers': [
          for (final id in ['C1', 'C2'])
            {
              'id': id,
              'portalSubscriptionId': 'S1',
              'name': id,
              'openingDebt': 10000.0,
              'ledgerV': 1,
              'debt': 10000.0,
            },
        ],
        'transactions': [
          {
            'id': '1',
            'type': 'income',
            'amount': 15000.0,
            'customerId': 'C1',
            'createdAt': '2026-01-10T10:00:00+03:00',
          }
        ],
        'closedPeriods': <Map<String, dynamic>>[],
        'settings': <String, dynamic>{},
      },
  'portal_base_then_payment': () => {
        'version': 1,
        'customers': <Map<String, dynamic>>[],
        'transactions': <Map<String, dynamic>>[],
        'closedPeriods': <Map<String, dynamic>>[],
        'settings': {
          'ftthDebtBase': {
            'S9': {'b': 30000, 'c': 100}
          },
          'ftthHistory': [
            {
              'id': '200',
              'subId': 'S9',
              'type': 'income',
              'amount': 12000,
              'createdAt': '2026-02-05T09:30:00+03:00',
            }
          ],
        },
      },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late RelationalEnv env;

  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
  });
  tearDown(() => env.tearDown());

  for (final fixture in {...financialFixtures, ..._extra}.entries) {
    test('محرك السيرفر = محرك التطبيق: ${fixture.key}', () async {
      final app = await _app(fixture.value());
      final expected = _view(app.finance);

      // نفس الحالة التي يحملها التطبيق بعد ترحيلاته الداخلية.
      await env.db.transaction((txn) => const RelationalStateWriter()
          .write(txn, app.exportBackup(), sourceFingerprint: fixture.key));
      final actual = _view(await FinancialDashboard(env.db).engine());

      final diff = financialDiff(expected, actual);
      expect(diff, isEmpty, reason: diff.take(20).join('\n'));
    });
  }

  test('نفس العمليات على اشتراك بوابة: نفس الرصيد ونفس الملخص', () async {
    final app = await _app(financialFixtures['portal_only']!());
    await env.db.transaction((txn) => const RelationalStateWriter()
        .write(txn, app.exportBackup(), sourceFingerprint: 'portal-ops'));
    final workflow = FinancialWorkflowService(db: env.db);
    Future<double> serverDebt(String id) => UnitOfWork(env.db)
        .run((txn) => FinancialWriteSession(txn).totalDebtFor(id));

    for (final id in ['S1', 'S2']) {
      expect(await serverDebt(id), app.debtFor(id), reason: 'قبل $id');
    }
    await app.addPayment('S1', 3000, opId: 'same-pay', note: 'تسديد');
    await workflow.recordPayment(
        opId: 'same-pay', subscriberId: 'S1', amount: 3000, note: 'تسديد');
    await app.addDebtOp('S2', 4000, opId: 'same-chg', note: 'دين');
    await workflow.recordCharge(
        opId: 'same-chg', subscriberId: 'S2', amount: 4000, note: 'دين');

    for (final id in ['S1', 'S2']) {
      expect(await serverDebt(id), app.debtFor(id), reason: 'بعد $id');
    }
    final now = BaghdadTime.monthKey(BaghdadTime.nowWall());
    Map<String, Object?> view(FinanceEngine engine) =>
        financeSummaryJson(engine.summarize(FinRange.monthOf(now)));
    final diff = financialDiff(
        view(app.finance), view(await FinancialDashboard(env.db).engine()));
    // معرّف الصف يختلف بين المخزنين وليس مبلغاً.
    expect(diff.where((line) => !line.contains('.uid:')), isEmpty,
        reason: diff.join(' | '));
  });
}
