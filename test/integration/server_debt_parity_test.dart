// تكافؤ الديون بعد الكتابة: ما يفعله التطبيق على مخزنيه يجب أن يعطي نفس الرصيد
// عندما ينفذه السيرفر على القاعدة العلائقية (بيانات اصطناعية).
@Tags(['integration'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/db/unit_of_work.dart';
import 'package:wakeel_app/data/operations/financial_workflow_service.dart';
import 'package:wakeel_app/data/write/financial_write_session.dart';
import 'package:wakeel_app/data/write/subscriber_write_repository.dart';

import '../support/relational_env.dart';

void main() {
  late RelationalEnv env;
  late FinancialWorkflowService workflow;

  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
    workflow = FinancialWorkflowService(db: env.db);
  });
  tearDown(() => env.tearDown());

  Future<double> debt(String subject) => UnitOfWork(env.db).run(
      (txn) => FinancialWriteSession(txn).totalDebtFor(subject));

  test('مشترك أُنشئ على السيرفر: الدين يزيد وينقص', () async {
    await UnitOfWork(env.db).run((txn) =>
        SubscriberWriteRepository(txn).insert(id: 'N1', name: 'جديد'));

    await workflow.recordCharge(opId: 'c1', subscriberId: 'N1', amount: 10000);
    expect(await debt('N1'), 10000);
    await workflow.recordPayment(opId: 'p1', subscriberId: 'N1', amount: 4000);
    expect(await debt('N1'), 6000);
  });

  test('اشتراك بوابة بلا عميل محلي: التسديد ينقص رصيده', () async {
    await env.db.insert('debt_basis',
        {'subscription_id': 'S9', 'base_amount': 30000, 'cutoff_id': 100});

    await workflow.recordPayment(opId: 'p2', subscriberId: 'S9', amount: 12000);
    expect(await debt('S9'), 18000);
    await workflow.recordCharge(opId: 'c2', subscriberId: 'S9', amount: 5000);
    expect(await debt('S9'), 23000);
  });

  Future<void> customer(String id,
          {String? portal, String? username, double opening = 0}) =>
      UnitOfWork(env.db).run((txn) => SubscriberWriteRepository(txn).insert(
          id: id,
          portalSubscriptionId: portal,
          username: username,
          openingDebt: opening,
          ledgerVersion: 1));

  Future<void> portalRow(String id, String username) => env.db.insert(
      'portal_subscriptions',
      {'subscription_id': id, 'username': username, 'raw_json': '{}'});

  test('عميل مربوط باسم المستخدم فقط: القبض ينزل من دينه', () async {
    await customer('C1', username: 'User.One', opening: 20000);
    await portalRow('S1', 'user.one');

    expect(await debt('S1'), 20000);
    await workflow.recordPayment(opId: 'p3', subscriberId: 'S1', amount: 5000);
    expect(await debt('S1'), 15000);
    expect(await debt('C1'), 15000);
    final row = (await env.db.query('transactions')).single;
    expect([row['source'], row['subscriber_id']], ['local', 'C1']);
  });

  test('اسم مستخدم مكرر لا يربط أحداً: القيد في سجل البوابة', () async {
    await customer('C1', username: 'twin', opening: 100);
    await customer('C2', username: 'twin', opening: 100);
    await portalRow('S1', 'twin');

    await workflow.recordCharge(opId: 'c3', subscriberId: 'S1', amount: 700);
    expect(await debt('S1'), 700);
    expect(await debt('C1'), 100);
  });

  test('صيغة local: تصل إلى العميل المحلي', () async {
    await customer('C1', opening: 9000);

    await workflow.recordPayment(
        opId: 'p4', subscriberId: 'local:C1', amount: 4000);
    expect(await debt('local:C1'), 5000);
    await expectLater(
        workflow.recordPayment(
            opId: 'p5', subscriberId: 'local:NOPE', amount: 1),
        throwsA(anything));
  });

  test('الرصيد بمعرّف العميل يشمل مخزن اشتراكه', () async {
    await customer('C1', portal: 'S1', opening: 1000);
    await env.db.insert('debt_basis',
        {'subscription_id': 'S1', 'base_amount': 500, 'cutoff_id': 0});

    expect(await debt('C1'), 1500);
    expect(await debt('S1'), 1500);
  });

  test('عكس قبض في سجل البوابة يعيد الرصيد', () async {
    await env.db.insert('debt_basis',
        {'subscription_id': 'S9', 'base_amount': 30000, 'cutoff_id': 100});
    await workflow.recordPayment(opId: 'p6', subscriberId: 'S9', amount: 12000);

    await workflow.reverseOperation(
        opId: 'r1', targetRowUid: 'p6:tx', reason: 'خطأ إدخال');

    expect(await debt('S9'), 30000);
  });

  test('تفعيل بدين ثم مدفوع لاشتراك بوابة', () async {
    await workflow.recordActivation(
        opId: 'a1', subscriptionId: 'S5', amount: 35000, paid: false);
    expect(await debt('S5'), 35000);
    await workflow.recordActivation(
        opId: 'a2',
        subscriptionId: 'S5',
        amount: 35000,
        paid: true,
        portalCost: 28000);
    expect(await debt('S5'), 35000);
  });
}
