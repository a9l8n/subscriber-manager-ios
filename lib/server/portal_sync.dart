import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../data/db/unit_of_work.dart';
import '../data/import/secret_scrubber.dart';
import '../services/finance/finance_time.dart';
import '../services/ftth_api.dart';
import 'clock.dart';

/// قراءة فقط من بوابة FTTH بجلسة الوكيل المحفوظة.
abstract interface class PortalReader {
  /// معرّف حساب الجلسة الحالية، أو null إن لم توجد جلسة محفوظة.
  Future<String?> accountId();

  Future<({int total, List<Map<String, dynamic>> items})> subscriptions(
      int page, int pageSize);
}

/// نفس نداءات `FtthApi` المستعملة بالتطبيق؛ لا مسار ولا حقل جديد.
class FtthPortalReader implements PortalReader {
  FtthPortalReader(this._api);

  final FtthApi _api;

  @override
  Future<String?> accountId() async {
    if (await _api.savedUser() == null) return null;
    final self = (await _api.currentUser())['self'];
    final id = self is Map ? '${self['id'] ?? ''}'.trim() : '';
    return id.isEmpty ? null : id;
  }

  @override
  Future<({int total, List<Map<String, dynamic>> items})> subscriptions(
          int page, int pageSize) =>
      _api.subscriptions(page: page, pageSize: pageSize);
}

enum PortalSyncResult {
  synced,
  throttled,
  notBound,
  noSession,
  agentMismatch,
  incomplete,
}

/// يجلب كل اشتراكات الوكيل المرتبط بالسيرفر إلى `portal_subscriptions`.
///
/// - لا يكتب شيئاً إن لم يطابق حساب الجلسة الحساب المرتبط بالقاعدة (قبل الجلب
///   وبعده): محاولة دخول مرفوضة قد تكون استبدلت بيانات الدخول المحفوظة.
/// - الكل أو لا شيء: صفحة ناقصة أو خطأ شبكة لا يترك نصف تحديث.
/// - لا يحذف صفوفاً ولا يلمس أي جدول مالي.
/// - يسجل تقدّم تاريخ الانتهاء (`renewal_seen:<id>` في `wa_state`) داخل المعاملة
///   نفسها؛ منه فقط تُبنى رسائل التجديد والتفعيل.
class PortalSync {
  PortalSync({
    required this.db,
    required this.clock,
    required this.reader,
    this.interval = const Duration(minutes: 15),
    this.pageSize = 100,
    this.maxPages = 1000,
  });

  final Database db;
  final Clock clock;
  final PortalReader reader;
  final Duration interval;
  final int pageSize;
  final int maxPages;

  DateTime? _lastAttempt;

  static const String renewalPrefix = 'renewal_seen:';

  /// `renewal` تاريخ تقدّم فعلاً، `activation` صار له تاريخ بعد أن لم يكن،
  /// `new` اشتراك ظهر بعد أول مزامنة (لا يؤكَّد إلا بعملية تفعيل مسجلة).
  static String? _renewalKind(
      Map<String, Object?>? old, Object? expires, bool firstSync) {
    final next = BaghdadTime.parse(expires);
    if (next == null) return null;
    if (old == null) return firstSync ? null : 'new';
    final previous = BaghdadTime.parse(old['expires_at']);
    if (previous == null) return 'activation';
    return next.isAfter(previous.add(const Duration(hours: 1)))
        ? 'renewal'
        : null;
  }

  Future<String?> _boundAccount(DatabaseExecutor source) async {
    final rows = await source.query('api_identity', where: 'id = 1', limit: 1);
    return rows.isEmpty ? null : '${rows.first['portal_account_id'] ?? ''}';
  }

  Future<PortalSyncResult> run({bool force = false}) async {
    final bound = await _boundAccount(db);
    if (bound == null || bound.isEmpty) return PortalSyncResult.notBound;
    final now = clock().toUtc();
    final last = _lastAttempt;
    if (!force && last != null && now.difference(last) < interval) {
      return PortalSyncResult.throttled;
    }
    // المحاولة الفاشلة تُحتسب أيضاً حتى لا تُطرق البوابة كل دقيقة.
    _lastAttempt = now;

    final before = await reader.accountId();
    if (before == null) return PortalSyncResult.noSession;
    if (before != bound) return PortalSyncResult.agentMismatch;

    final items = <String, Map<String, dynamic>>{};
    var total = 0;
    for (var page = 1; page <= maxPages; page++) {
      final result = await reader.subscriptions(page, pageSize);
      total = result.total;
      for (final item in result.items) {
        final self = item['self'];
        final id = self is Map ? '${self['id'] ?? ''}'.trim() : '';
        if (id.isNotEmpty) items[id] = item;
      }
      if (result.items.isEmpty || items.length >= total) break;
    }
    if (items.length < total) return PortalSyncResult.incomplete;
    if (await reader.accountId() != bound) {
      return PortalSyncResult.agentMismatch;
    }

    final stamp = clock().toUtc().toIso8601String();
    return UnitOfWork(db).run((txn) async {
      if (await _boundAccount(txn.raw) != bound) {
        return PortalSyncResult.agentMismatch;
      }
      final existing = {
        for (final row in await txn.query('portal_subscriptions'))
          '${row['subscription_id']}': row
      };
      for (final entry in items.entries) {
        final item = entry.value;
        final kind = _renewalKind(
            existing[entry.key], item['expires'], existing.isEmpty);
        if (kind != null) {
          await txn.insert(
            'wa_state',
            {
              'key': '$renewalPrefix${entry.key}',
              'value_json': jsonEncode(
                  {'kind': kind, 'expires': '${item['expires']}', 'at': stamp}),
              'updated_at': stamp,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        final customer = item['customer'];
        final bundle = item['bundle'];
        await txn.insert(
          'portal_subscriptions',
          {
            'subscription_id': entry.key,
            'customer_id':
                customer is Map ? customer['id']?.toString() : null,
            'username': item['username']?.toString(),
            'status': item['status']?.toString(),
            'expires_at': item['expires']?.toString(),
            'has_active_session': item['hasActiveSession'] == true ? 1 : 0,
            'plan_name': bundle is Map
                ? (bundle['displayValue'] ?? bundle['name'])?.toString()
                : bundle?.toString(),
            'raw_json': jsonEncode(SecretScrubber.scrub(item)),
            'synced_at': stamp,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      return PortalSyncResult.synced;
    });
  }
}
