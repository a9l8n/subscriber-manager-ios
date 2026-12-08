import 'package:sqflite/sqflite.dart';

import '../../data/db/unit_of_work.dart';
import '../clock.dart';

/// فئات الإشعارات: عنوان عام ثابت ومسار شاشة داخل التطبيق. لا مبالغ ولا
/// أسماء في الحمولة؛ التفاصيل تُجلب بعد المصادقة.
enum PushCategory {
  externalActivation('external_activation', 'تفعيل خارجي بانتظار المراجعة',
      'finance/external-activations'),
  subscriptionExpiring('subscription_expiring', 'اشتراكات قريبة من الانتهاء',
      'subscribers/expiring'),
  sendFailure('send_failure', 'رسائل واتساب تحتاج مراجعة', 'messaging/outbox'),
  stockAlert('stock_alert', 'تنبيه مخزون', 'inventory/low-stock'),
  warrantyAlert('warranty_alert', 'مطالبة ضمان مفتوحة', 'inventory/warranty'),
  financialAlert('financial_alert', 'عملية عكس أو تصحيح مالي',
      'finance/operations'),
  backupResult('backup_result', 'حالة النسخ الاحتياطي', 'backups'),
  serverStatus('server_status', 'حالة السيرفر', 'server/status');

  const PushCategory(this.wireName, this.title, this.route);

  final String wireName;
  final String title;
  final String route;

  static PushCategory? tryParse(String? value) {
    for (final category in values) {
      if (category.wireName == value) return category;
    }
    return null;
  }
}

class PushMessage {
  const PushMessage(
      {required this.token, required this.category, required this.ref});

  final String token;
  final PushCategory category;

  /// معرّف داخلي لفتح العنصر؛ ليس بيانات.
  final String? ref;

  Map<String, String> get data => {
        'category': category.wireName,
        'route': category.route,
        if (ref != null) 'ref': ref!,
      };
}

enum PushResult { sent, invalidToken, retry }

/// مزوّد الإرسال (FCM على السيرفر فقط). لا يوجد مزوّد حقيقي بعد: بلا بيانات
/// اعتماد Firebase يبقى الطابور محفوظاً ولا يُرسل شيء.
abstract interface class PushSender {
  Future<PushResult> send(PushMessage message);
}

class PushService {
  PushService({required this.db, required this.clock, this.sender});

  final Database db;
  final Clock clock;
  final PushSender? sender;

  static const int maxAttempts = 5;

  String get _stamp => clock().toUtc().toIso8601String();

  /// يربط رمز FCM بالجهاز المصادَق. نفس الرمز لا يبقى على جهازين.
  Future<void> register(String deviceId, String token) =>
      UnitOfWork(db).run((txn) async {
        await txn.delete('push_tokens', where: 'token = ?', whereArgs: [token]);
        await txn.insert(
          'push_tokens',
          {'device_id': deviceId, 'token': token, 'updated_at': _stamp},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      });

  Future<void> unregister(String deviceId) =>
      UnitOfWork(db).run((txn) => txn.delete('push_tokens',
          where: 'device_id = ?', whereArgs: [deviceId]));

  Future<Set<String>> disabledCategories() async => {
        for (final row in await db.query('push_disabled'))
          '${row['category']}'
      };

  Future<void> setCategoryEnabled(PushCategory category, bool enabled) =>
      UnitOfWork(db).run((txn) async {
        if (enabled) {
          await txn.delete('push_disabled',
              where: 'category = ?', whereArgs: [category.wireName]);
        } else {
          await txn.insert(
              'push_disabled', {'category': category.wireName},
              conflictAlgorithm: ConflictAlgorithm.replace);
        }
      });

  /// يضيف الحدث لكل جهاز فعّال مسجَّل. [eventKey] ثابت لنفس الحدث فلا يتكرر.
  /// يرجع عدد الصفوف الجديدة.
  Future<int> raise(PushCategory category, String eventKey, {String? ref}) =>
      UnitOfWork(db).run((txn) async {
        final off = await txn.query('push_disabled',
            where: 'category = ?', whereArgs: [category.wireName], limit: 1);
        if (off.isNotEmpty) return 0;
        final devices = await txn.rawQuery('''
          SELECT t.device_id FROM push_tokens t
          JOIN api_devices d ON d.device_id = t.device_id
          WHERE d.status = 'active'
        ''');
        var created = 0;
        for (final device in devices) {
          final seen = await txn.query('push_queue',
              where: 'event_key = ? AND device_id = ?',
              whereArgs: [eventKey, device['device_id']],
              limit: 1);
          if (seen.isNotEmpty) continue;
          await txn.insert('push_queue', {
            'event_key': eventKey,
            'device_id': device['device_id'],
            'category': category.wireName,
            'ref': ref,
            'status': 'queued',
            'attempts': 0,
            'created_at': _stamp,
            'updated_at': _stamp,
          });
          created++;
        }
        return created;
      });

  /// يرسل دفعة من الطابور. بلا مزوّد لا يحدث شيء.
  Future<({int sent, int failed})> deliver({int batch = 50}) async {
    final sender = this.sender;
    if (sender == null) return (sent: 0, failed: 0);
    final rows = await db.rawQuery('''
      SELECT q.id, q.category, q.ref, q.attempts, q.device_id,
             t.token, d.status AS device_status
      FROM push_queue q
      LEFT JOIN push_tokens t ON t.device_id = q.device_id
      LEFT JOIN api_devices d ON d.device_id = q.device_id
      WHERE q.status = 'queued'
      ORDER BY q.id
      LIMIT ?
    ''', [batch]);
    var sent = 0;
    var failed = 0;
    for (final row in rows) {
      final category = PushCategory.tryParse('${row['category']}');
      final token = row['token'] as String?;
      if (category == null ||
          token == null ||
          row['device_status'] != 'active') {
        await _mark(row['id'], 'dropped');
        continue;
      }
      PushResult result;
      try {
        result = await sender.send(PushMessage(
            token: token, category: category, ref: row['ref'] as String?));
      } catch (_) {
        result = PushResult.retry;
      }
      switch (result) {
        case PushResult.sent:
          await _mark(row['id'], 'sent');
          sent++;
        case PushResult.invalidToken:
          await unregister('${row['device_id']}');
          await _mark(row['id'], 'dropped');
          failed++;
        case PushResult.retry:
          final attempts = ((row['attempts'] as num?) ?? 0).toInt() + 1;
          await _mark(row['id'],
              attempts >= maxAttempts ? 'failed' : 'queued', attempts);
          failed++;
      }
    }
    return (sent: sent, failed: failed);
  }

  Future<void> _mark(Object? id, String status, [int? attempts]) =>
      db.update(
        'push_queue',
        {
          'status': status,
          'updated_at': _stamp,
          if (attempts != null) 'attempts': attempts,
        },
        where: 'id = ?',
        whereArgs: [id],
      );

  // ───────── مصادر الأحداث ─────────

  /// يقرأ حالة القاعدة ويرفع الأحداث المستحقة. السحب من الحالة (لا خطافات
  /// داخل المعاملات المالية) ومفتاح ثابت لكل حدث فلا تتكرر.
  Future<int> collect() async {
    var created = 0;
    final now = clock().toUtc();
    final day = _stamp.substring(0, 10);
    final since = now.subtract(const Duration(hours: 24)).toIso8601String();

    for (final row in await db.query('external_activations',
        columns: ['id'], where: "status = 'pending'")) {
      created += await raise(
          PushCategory.externalActivation, 'ext:${row['id']}',
          ref: '${row['id']}');
    }
    for (final row in await db.query('wa_outbox',
        columns: ['op_id', 'status'],
        where: "status IN ('failed', 'needs_review') AND updated_at >= ?",
        whereArgs: [since])) {
      created += await raise(
          PushCategory.sendFailure, 'wa:${row['op_id']}:${row['status']}',
          ref: '${row['op_id']}');
    }
    // عكس أو تصحيح: يعلم به الشخص الآخر. المعرّف فقط، بلا مبلغ أو اسم.
    for (final row in await db.query('operations',
        columns: ['op_id'],
        where: "status = 'committed' "
            "AND kind IN ('reversal', 'audit_correction') "
            'AND committed_at >= ?',
        whereArgs: [since])) {
      created += await raise(
          PushCategory.financialAlert, 'fin:${row['op_id']}',
          ref: '${row['op_id']}');
    }
    for (final row in await db.query('backup_queue',
        columns: ['backup_id', 'status'],
        where: "status IN ('verified', 'failed') AND updated_at >= ?",
        whereArgs: [since])) {
      created += await raise(PushCategory.backupResult,
          'backup:${row['backup_id']}:${row['status']}',
          ref: '${row['backup_id']}');
    }
    // تنبيه واحد لكل منتج باليوم.
    for (final row in await db.rawQuery('''
      SELECT p.id FROM inv_products p
      LEFT JOIN inv_stock s ON s.product_id = p.id
      WHERE p.active = 1 AND p.min_stock > 0
        AND COALESCE(s.quantity, 0) <= p.min_stock
    ''')) {
      created += await raise(PushCategory.stockAlert, 'stock:${row['id']}:$day',
          ref: '${row['id']}');
    }
    for (final row in await db.query('inv_warranty_claims',
        columns: ['id'], where: "status = 'open'")) {
      created += await raise(
          PushCategory.warrantyAlert, 'warranty:${row['id']}',
          ref: '${row['id']}');
    }
    // تنبيه يومي واحد إن وُجدت اشتراكات تنتهي خلال ثلاثة أيام.
    final expiring = await db.rawQuery('''
      SELECT 1 FROM portal_subscriptions
      WHERE datetime(expires_at) > datetime(?)
        AND datetime(expires_at) <= datetime(?)
      LIMIT 1
    ''', [now.toIso8601String(), now.add(const Duration(days: 3)).toIso8601String()]);
    if (expiring.isNotEmpty) {
      created +=
          await raise(PushCategory.subscriptionExpiring, 'expiring:$day');
    }
    return created;
  }
}
