import '../../data/access/read_session.dart';
import '../../data/finance/current_debtors.dart';
import '../../data/finance/financial_dashboard.dart';
import '../../data/operations/financial_workflow_service.dart';
import '../../services/finance/finance_engine.dart';
import '../../services/finance/finance_time.dart';
import '../api_server.dart';
import '../permissions.dart';
import 'domain_support.dart';
import 'finance_routes.dart';

/// حدود الدورات المقفولة كما يقرأها `AppState.finance` (بلا حالة عامة مشتركة).
Future<List<FinRange>> _closedRanges(ReadSession session) async {
  final rows = await session.query('closed_periods');
  return [
    for (final row in rows)
      if (DateTime.tryParse('${row['cycle_from'] ?? ''}') != null &&
          DateTime.tryParse('${row['cycle_to'] ?? ''}') != null)
        FinRange(DateTime.parse('${row['cycle_from']}').toUtc(),
            DateTime.parse('${row['cycle_to']}').toUtc())
  ]..sort((a, b) => a.from.compareTo(b.from));
}

FinRange _openRange(List<FinRange> closed) => FinRange(
    closed.isEmpty ? FinRange.originWall : closed.last.to, DateTime.utc(9999));

/// نفس حقول `AppState.cycleSummary` من المحرك نفسه.
Map<String, double> _cycleSummary(FinanceEngine engine, FinRange range) {
  final u = engine.summarize(range);
  final activations = engine.query(
      range: range,
      kinds: const {FinKind.cashActivation, FinKind.debtActivation});
  return {
    'activations': activations.length.toDouble(),
    'activationsAmount':
        activations.fold<double>(0, (sum, t) => sum + t.amount),
    'collected': u.collected - u.priorDebtCollected,
    'priorDebtCollected': u.priorDebtCollected,
    'currentDebtCollected': u.collectedOnCurrent,
    'expenses': u.expenses,
    'portalFunding': u.portalFunding,
    'activationCosts': u.activationCosts,
    'rebateReceived': u.rebateReceived,
    'archivedDebtCollected': u.archivedDebtCollected,
    'netCashFlow': u.netCashFlow,
    'previousDebtCollected': u.previousDebtCollected,
    'subscriptionNetFlow': u.subscriptionNetFlow,
  };
}

Map<String, Object?> _periodJson(Map<String, Object?> row) => {
      'id': row['id'],
      'month': row['month'],
      'cycleFrom': row['cycle_from'],
      'cycleTo': row['cycle_to'],
      'closedAt': row['closed_at'],
      'collected': row['collected'],
      'priorDebtCollected': row['prior_debt_collected'],
      'expenses': row['expenses'],
      'portalFunding': row['portal_funding'],
      'activationCosts': row['activation_costs'],
      'activations': row['activations'],
      'activationsAmount': row['activations_amount'],
      'netCashFlow': row['net_cash_flow'],
      'subscriptionNetFlow': row['subscription_net_flow'],
      'ownerDue': row['owner_due'],
      'ownerPaid': row['owner_paid'],
      'debtTotal': row['debt_total'],
      'note': row['note'],
    };

/// الدورة المالية على الـAPI: المدينون، ملخص دورة، الأرشيف، وإقفال الحساب
/// بنفس خطوات `AppState.closeCycle` (لا تعديل أرصدة ولا حذف عمليات).
List<ApiRoute> cycleRoutes(DomainServices services) {
  final dashboard = FinancialDashboard(services.db);

  return [
    ApiRoute(
      method: 'GET',
      path: '/api/v1/finance/debtors',
      permission: Permission.financeRead,
      handler: (ctx) => ReadSession.run(services.db, (session) async {
        final debtors = await const CurrentDebtors().of(session);
        return ApiResult(200, {
          'items': [
            for (final d in debtors)
              {'id': d.id, 'name': d.name, 'phone': d.phone, 'debt': d.debt}
          ],
          'total': debtors.fold<double>(0, (sum, d) => sum + d.debt),
        });
      }),
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/finance/cycle',
      permission: Permission.financeRead,
      handler: (ctx) async {
        final engine = await dashboard.engine();
        final closed = await ReadSession.run(services.db, _closedRanges);
        final cycles = [...closed, _openRange(closed)];
        final id = (ctx.query['from'] ?? '').trim();
        final range = id.isEmpty
            ? cycles.last
            : cycles.where((c) => FinRange.cycleId(c) == id).firstOrNull;
        if (range == null) throw ApiError.notFound('الدورة غير موجودة');
        return ApiResult(200, {
          'from': FinRange.cycleId(range),
          'open': FinRange.isOpenCycle(range),
          'summary': financeSummaryJson(engine.summarize(range)),
          'closing': _cycleSummary(engine, range),
        });
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/finance/cycles',
      permission: Permission.financeRead,
      handler: (ctx) => ReadSession.run(services.db, (session) async {
        final rows = await session.query('closed_periods',
            orderBy: 'cycle_from DESC, month DESC, id DESC');
        return ApiResult(200, {
          'openFrom': FinRange.cycleId(
              _openRange(await _closedRanges(session))),
          'items': [for (final row in rows) _periodJson(row)],
        });
      }),
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/finance/cycles/:id',
      permission: Permission.financeRead,
      handler: (ctx) => ReadSession.run(services.db, (session) async {
        final id = ctx.pathParams['id'] ?? '';
        final row = await session
            .first('closed_periods', where: 'id = ?', whereArgs: [id]);
        if (row == null) throw ApiError.notFound('الدورة غير موجودة');
        final from = '${row['cycle_from'] ?? ''}'.trim();
        final key = from.isNotEmpty ? from : id;
        final paid = {
          for (final p in await session.rawQuery(
              'SELECT archive_subject AS s, SUM(amount) AS n FROM transactions '
              "WHERE archive_cycle_id = ? AND typeof(amount) IN ('integer','real') "
              'GROUP BY archive_subject',
              [key]))
            '${p['s']}': (p['n'] as num?)?.toDouble() ?? 0
        };
        final debtors = await session.query('closed_period_debtors',
            where: 'period_id = ?', whereArgs: [id], orderBy: 'debt DESC');
        return ApiResult(200, {
          'period': _periodJson(row),
          'archiveCycleId': key,
          'debtors': [
            for (final d in debtors)
              {
                'id': d['subscriber_id'],
                'name': d['name'],
                'debt': d['debt'],
                'collected': paid['${d['subscriber_id']}'] ?? 0,
              }
          ],
        });
      }),
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/finance/cycles/close',
      permission: Permission.financeWrite,
      idempotent: true,
      handler: (ctx) async {
        final body = ctx.requireObjectBody();
        final key = requireIdempotencyKey(ctx);
        final expectedFrom = ctx.requireString(body, 'expectedFrom');
        final ownerDue = requireAmount(body, 'ownerDue', allowZero: true);
        final ownerPaid = requireAmount(body, 'ownerPaid', allowZero: true);
        final note = (ctx.optionalString(body, 'note') ?? '').trim();
        final opId = await ApiOperationId.derive(
            deviceId: ctx.requireAuth.deviceId, idempotencyKey: key);

        // إعادة الطلب نفسه بعد نجاحه: الدورة المفتوحة تغيّرت، فيُحسم بسجله.
        final done = await services.db.query('closed_periods',
            where: 'op_id = ?', whereArgs: [opId], limit: 1);
        if (done.isNotEmpty) {
          final row = done.first;
          if ((row['owner_due'] as num?)?.toDouble() != ownerDue ||
              (row['owner_paid'] as num?)?.toDouble() != ownerPaid ||
              '${row['note'] ?? ''}' != note) {
            throw ApiError(409, 'operation_conflict',
                'معرّف الإقفال مسجّل ببيانات مختلفة');
          }
          return ApiResult(200, {'periodId': row['id'], 'replayed': true});
        }

        final snapshot = await dashboard.snapshot();
        final read = await ReadSession.run(
            services.db,
            (session) async => (
                  closed: await _closedRanges(session),
                  debtors: await const CurrentDebtors().of(session),
                  portalRows: await session.count('portal_subscriptions'),
                  portalStore: await session.count('debt_basis') +
                      await session.count('transactions',
                          where: "source = 'portal'"),
                ));
        final open = _openRange(read.closed);
        if (FinRange.cycleId(open) != expectedFrom) {
          throw ApiError(409, 'cycle_changed',
              'تغيّرت الدورة. افتح معاينة الإقفال مجدداً');
        }
        // بلا قائمة اشتراكات تسقط ديون سجل البوابة من الأرشيف.
        if (read.portalRows == 0 && read.portalStore > 0) {
          throw ApiError(409, 'portal_not_synced',
              'زامن مشتركي البوابة قبل إقفال الحساب');
        }
        final to = BaghdadTime.nowWall(services.clock());
        if (!to.isAfter(open.from)) {
          throw ApiError(409, 'cycle_not_started', 'الدورة بعدها ما بدت');
        }
        final range = FinRange(open.from, to);
        final inCycle = snapshot.engine.query(range: range);
        if (inCycle.isEmpty) {
          throw ApiError(409, 'cycle_empty', 'ماكو عمليات من آخر إقفال');
        }
        try {
          final outcome = await FinancialWorkflowService(
                  db: services.db, now: services.clock)
              .recordClosedPeriod(
            ClosedPeriodInput(
              id: 'cycle-${open.from.toIso8601String()}',
              opId: opId,
              month: BaghdadTime.monthKey(open.from),
              cycleFrom: open.from,
              cycleTo: to,
              summary: _cycleSummary(snapshot.engine, range),
              debtors: [
                for (final d in read.debtors)
                  (id: d.id, name: d.name, debt: d.debt, phone: d.phone)
              ],
              uids: {for (final t in inCycle) t.uid},
              ownerDue: ownerDue,
              ownerPaid: ownerPaid,
              note: note,
            ),
            expectedRevision: snapshot.revision,
          );
          return operationResult(outcome);
        } on ApiError {
          rethrow;
        } catch (error) {
          throw writeErrorToApi(error);
        }
      },
    ),
  ];
}
