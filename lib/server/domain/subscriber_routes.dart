import '../../data/access/read_session.dart';
import '../../data/db/unit_of_work.dart';
import '../../data/models/ledger_rows.dart';
import '../../data/models/subscriber_rows.dart';
import '../../data/repositories/subscriber_repository.dart';
import '../../data/write/subscriber_write_repository.dart';
import '../api_server.dart';
import '../api_tokens.dart';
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
Map<String, Object?> _operationJson(LedgerEntryRow row) => ledgerEntryJson(row);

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
      ApiRoute(
        method: 'POST',
        path: '/api/v1/subscribers',
        permission: Permission.subscribersWrite,
        idempotent: true,
        handler: (ctx) async {
          final body = ctx.requireObjectBody();
          final key = requireIdempotencyKey(ctx);
          const allowed = {
            'id',
            'portalSubscriptionId',
            'username',
            'name',
            'phone'
          };
          final unknown =
              body.keys.where((name) => !allowed.contains(name)).toList();
          if (unknown.isNotEmpty) {
            throw ApiError.badRequest('حقول غير مدعومة: ${unknown.join(', ')}');
          }
          final explicit = ctx.optionalString(body, 'id');
          if (explicit != null &&
              !RegExp(r'^[A-Za-z0-9._-]{1,64}$').hasMatch(explicit)) {
            throw ApiError.badRequest('الحقل "id" يجب أن يكون 1-64 حرفاً آمناً');
          }
          // معرّف حتمي من الجهاز ومفتاح التكرار: نفس الطلب لا ينشئ مشتركين.
          final id = explicit ??
              'api_sub_${(await ApiTokens.hash('milano-api-subscriber\n${ctx.requireAuth.deviceId}\n$key')).substring(0, 24)}';
          return UnitOfWork(services.db).run((txn) async {
            final exists = await txn.query('subscribers',
                where: 'id = ?', whereArgs: [id], limit: 1);
            if (exists.isNotEmpty) {
              throw ApiError(
                  409, 'subscriber_exists', 'معرّف المشترك مستخدم مسبقاً');
            }
            await SubscriberWriteRepository(txn).insert(
              id: id,
              portalSubscriptionId:
                  ctx.optionalString(body, 'portalSubscriptionId'),
              username: ctx.optionalString(body, 'username'),
              name: ctx.optionalString(body, 'name'),
              phone: ctx.optionalString(body, 'phone'),
              // مشترك جديد لا شيء له ليُرحَّل (كما يعلّمه التطبيق).
              ledgerVersion: 1,
            );
            return ApiResult(201, {'id': id, 'revision': 0});
          });
        },
      ),
      ApiRoute(
        method: 'PATCH',
        path: '/api/v1/subscribers/:id',
        permission: Permission.subscribersWrite,
        idempotent: true,
        handler: (ctx) async {
          final id = (ctx.pathParams['id'] ?? '').trim();
          if (id.isEmpty) throw ApiError.badRequest('معرّف المشترك مطلوب');
          final body = ctx.requireObjectBody();
          final revision = body['expectedRevision'];
          if (revision is! int || revision < 0) {
            throw ApiError.badRequest(
                'الحقل "expectedRevision" مطلوب ويجب أن يكون رقماً غير سالب');
          }
          // حقول الملف فقط: لا مبالغ ولا إصدارات دفتر ولا raw_json عبر هذا المسار.
          const fields = {
            'portalSubscriptionId': 'portal_subscription_id',
            'username': 'username',
            'name': 'name',
            'phone': 'phone',
          };
          final changes = <String, Object?>{};
          for (final entry in fields.entries) {
            if (!body.containsKey(entry.key)) continue;
            final value = body[entry.key];
            if (value != null && value is! String) {
              throw ApiError.badRequest(
                  'الحقل "${entry.key}" يجب أن يكون نصاً أو null');
            }
            changes[entry.value] = value is String ? value.trim() : null;
          }
          final unknown = body.keys
              .where((name) =>
                  name != 'expectedRevision' && !fields.containsKey(name))
              .toList();
          if (unknown.isNotEmpty) {
            throw ApiError.badRequest('حقول غير مدعومة: ${unknown.join(', ')}');
          }
          if (changes.isEmpty) {
            throw ApiError.badRequest('لا يوجد أي حقل للتعديل');
          }
          try {
            final next = await UnitOfWork(services.db).run((txn) =>
                SubscriberWriteRepository(txn)
                    .updateWithRevision(id, revision, changes));
            return ApiResult(200, {'id': id, 'revision': next});
          } catch (error) {
            throw writeErrorToApi(error);
          }
        },
      ),
    ];
