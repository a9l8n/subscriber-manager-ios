import '../../data/access/read_session.dart';
import '../../data/models/ledger_rows.dart';
import '../../data/models/subscriber_rows.dart';
import '../../data/repositories/subscriber_repository.dart';
import '../api_server.dart';
import '../permissions.dart';
import 'domain_support.dart';

const SubscriberRepository _subscribers = SubscriberRepository();

Map<String, Object?> _subscriberJson(SubscriberRow row) => {
      'id': row.id,
      'portalSubscriptionId': row.portalSubscriptionId,
      'username': row.username,
      'name': row.name,
      'phone': row.phone,
      'suspended': row.suspended,
      'openingDebt': row.openingDebt,
      'ledgerAdjust': row.ledgerAdjust,
      'ledgerVersion': row.ledgerVersion,
      'legacyDebt': row.legacyDebt,
    };

Map<String, Object?> _portalJson(PortalSubscriptionRow row) => {
      'subscriptionId': row.subscriptionId,
      'customerId': row.customerId,
      'username': row.username,
      'status': row.status,
      'expiresAt': row.expiresAt,
      'hasActiveSession': row.hasActiveSession,
      'planName': row.planName,
      'syncedAt': row.syncedAt,
    };

/// حركة سجل للعرض: القيمة غير الرقمية تبقى كما خزّنها SQLite ولا تصبح صفراً.
Map<String, Object?> _operationJson(LedgerEntryRow row) => {
      'rowUid': row.rowUid,
      'id': row.id,
      'opId': row.opId,
      'kind': row.kind,
      'type': row.rawType,
      'amount': row.amountOrNull,
      if (row.amountOrNull == null) 'storedAmount': row.amountRaw,
      'occurredAt': row.occurredAtUtc ?? row.occurredAtRaw,
      'subscriberId': row.subscriberId,
      'portalSubscriptionId': row.portalSubscriptionId,
      'source': row.source,
      'description': row.description,
      'fundingAccount': row.fundingAccount,
      'archiveCycleId': row.archiveCycleId,
      'priorDebtPayment': row.priorDebtPayment == null
          ? null
          : row.priorDebtPayment != 0,
      'rebateMonth': row.rebateMonth,
      'category': row.category,
      'removed': row.removed,
    };

/// مسارات المشتركين (قراءة فقط في هذه الدفعة): قائمة/بحث، ملف، حركات.
List<ApiRoute> subscriberRoutes(DomainServices services) => [
      ApiRoute(
        method: 'GET',
        path: '/api/v1/subscribers',
        permission: Permission.subscribersRead,
        handler: (ctx) async {
          final limit =
              queryInt(ctx, 'limit', fallback: 50, min: 1, max: 200);
          final offset =
              queryInt(ctx, 'offset', fallback: 0, min: 0, max: 1 << 30);
          final q = ctx.query['q'];
          final page = await ReadSession.run(services.db, (session) async {
            final total = await _subscribers.countMatching(session, query: q);
            final items = await _subscribers.searchPage(session,
                query: q, limit: limit, offset: offset);
            return (total: total, items: items);
          });
          return ApiResult(200, {
            'items': [for (final row in page.items) _subscriberJson(row)],
            'total': page.total,
            'limit': limit,
            'offset': offset,
          });
        },
      ),
      ApiRoute(
        method: 'GET',
        path: '/api/v1/subscribers/:id',
        permission: Permission.subscribersRead,
        handler: (ctx) async {
          final id = (ctx.pathParams['id'] ?? '').trim();
          if (id.isEmpty) throw ApiError.badRequest('معرّف المشترك مطلوب');
          return ReadSession.run(services.db, (session) async {
            final row = await _subscribers.byId(session, id);
            if (row == null) throw ApiError.notFound('المشترك غير موجود');
            final portalId = row.portalSubscriptionId?.trim() ?? '';
            final portal =
                portalId.isEmpty ? null : await _subscribers.portalSubscription(session, portalId);
            final suspended = portalId.isEmpty
                ? null
                : await session.first('suspended_subscriptions',
                    where: 'subscription_id = ?', whereArgs: [portalId]);
            // نعرض صفوف الترحيل كما هي بلا دمج أو جمع مخترع بين المخزنين.
            final mirrors = await session.query(
              'debt_mirror',
              where: 'subscription_id IN (?, ?)',
              whereArgs: [row.id, portalId],
              orderBy: 'subscription_id ASC',
            );
            return ApiResult(200, {
              'subscriber': _subscriberJson(row),
              if (portal != null) 'portal': _portalJson(portal),
              if (suspended != null)
                'suspended': {
                  'subscriptionId': '${suspended['subscription_id']}',
                  'suspendedAt': '${suspended['suspended_at'] ?? ''}',
                  'source': suspended['source'],
                },
              'debtMirror': [
                for (final mirror in mirrors)
                  {
                    'subscriptionId': '${mirror['subscription_id']}',
                    'amount': mirror['amount'],
                  }
              ],
            });
          });
        },
      ),
      ApiRoute(
        method: 'GET',
        path: '/api/v1/subscribers/:id/operations',
        permission: Permission.financeRead,
        handler: (ctx) async {
          final id = (ctx.pathParams['id'] ?? '').trim();
          if (id.isEmpty) throw ApiError.badRequest('معرّف المشترك مطلوب');
          final limit =
              queryInt(ctx, 'limit', fallback: 50, min: 1, max: 200);
          final offset =
              queryInt(ctx, 'offset', fallback: 0, min: 0, max: 1 << 30);
          return ReadSession.run(services.db, (session) async {
            final subscriber = await _subscribers.byId(session, id);
            if (subscriber == null) {
              throw ApiError.notFound('المشترك غير موجود');
            }
            final portalId = subscriber.portalSubscriptionId?.trim() ?? '';
            final (where, args) = portalId.isEmpty
                ? ('subscriber_id = ?', <Object?>[id])
                : (
                    '(subscriber_id IN (?, ?) OR portal_subscription_id = ?)',
                    <Object?>[id, portalId, portalId]
                  );
            final total = await session.count('transactions',
                where: where, whereArgs: args);
            final rows = await session.query(
              'transactions',
              where: where,
              whereArgs: args,
              orderBy: 'legacy_seq DESC, row_uid DESC',
              limit: limit,
              offset: offset,
            );
            return ApiResult(200, {
              'items': [
                for (final row in rows)
                  _operationJson(LedgerEntryRow(row))
              ],
              'total': total,
              'limit': limit,
              'offset': offset,
            });
          });
        },
      ),
    ];
