import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../db/unit_of_work.dart';
import '../write/financial_write_session.dart';
import 'financial_operation_service.dart';
import 'financial_workflow_service.dart';

/// قرار مراجعة تفعيل خارجي.
enum ExternalActivationDecision {
  /// تسجيل المبلغ ديناً على المشترك (استحقاق بلا قبض).
  debt,

  /// تسجيل المبلغ مقبوضاً (استحقاق + قبض).
  paid,

  /// الشركة فعّلت الاشتراك بلا أثر مالي: يُغلق التنبيه فقط.
  companyEnabled;

  String get wireName => switch (this) {
        debt => 'debt',
        paid => 'paid',
        companyEnabled => 'company_enabled',
      };

  static ExternalActivationDecision? tryParse(String? value) {
    for (final decision in values) {
      if (decision.wireName == value) return decision;
    }
    return null;
  }
}

/// اكتشاف التفعيل الخارجي ومراجعته على السيرفر (CS4).
///
/// العقد الموثّق من التطبيق الأصلي: يُعتبر التفعيل خارجياً عندما يزيد تاريخ
/// انتهاء الاشتراك من البوابة أكثر من ساعة عن آخر لقطة محفوظة، ويُفتح مرة
/// واحدة لكل (اشتراك، تاريخ جديد). التأكيد يكتب العملية المالية بمعرّف عملية
/// ثابت، وإعادة التأكيد لا تكرر الدين أو القبض.
class ExternalActivationService {
  ExternalActivationService({required this.db, DateTime Function()? now})
      : _now = now ?? DateTime.now;

  final Database db;
  final DateTime Function() _now;

  String get _stamp => _now().toUtc().toIso8601String();

  static const _minimumAdvance = Duration(hours: 1);
  static const _ownActivationWindow = Duration(minutes: 15);

  /// معرّف ثابت وآمن للمسار من (اشتراك البوابة، تاريخ الانتهاء الجديد).
  static String idFor(String portalSubscriptionId, String newExpires) =>
      base64Url
          .encode(utf8.encode('$portalSubscriptionId|$newExpires'))
          .replaceAll('=', '');

  /// يقارن انتهاءات `portal_subscriptions` باللقطة ويُنشئ التنبيهات الجديدة.
  /// أول ظهور لاشتراك = خط أساس فقط بلا تنبيه.
  Future<List<Map<String, Object?>>> detectFromPortal() =>
      UnitOfWork(db).run((txn) async {
        final current = await txn.rawQuery('''
          SELECT subscription_id, expires_at FROM portal_subscriptions
          WHERE expires_at IS NOT NULL AND expires_at <> ''
          ORDER BY subscription_id
        ''');
        final created = <Map<String, Object?>>[];
        final stamp = _stamp;
        for (final row in current) {
          final portalId = '${row['subscription_id']}';
          final raw = '${row['expires_at']}';
          final expires = DateTime.tryParse(raw)?.toUtc();
          if (portalId.isEmpty || expires == null) continue;
          final oldRows = await txn.query('external_activation_snapshot',
              where: 'portal_subscription_id = ?',
              whereArgs: [portalId],
              limit: 1);
          final oldRaw = oldRows.isEmpty ? null : '${oldRows.first['expires_at']}';
          final old = oldRaw == null ? null : DateTime.tryParse(oldRaw)?.toUtc();
          if (old != null &&
              expires.isAfter(old.add(_minimumAdvance)) &&
              !await _activatedByUs(
                  txn, portalId, '${oldRows.first['updated_at']}')) {
            final id = idFor(portalId, raw);
            final subscribers = await txn.query('subscribers',
                where: 'portal_subscription_id = ?',
                whereArgs: [portalId],
                limit: 2);
            final subscriberId =
                subscribers.length == 1 ? '${subscribers.first['id']}' : null;
            final inserted = await txn.insert(
              'external_activations',
              {
                'id': id,
                'portal_subscription_id': portalId,
                'subscriber_id': subscriberId,
                'old_expires': oldRaw,
                'new_expires': raw,
                'detected_at': stamp,
                'status': 'pending',
                'revision': 0,
              },
              conflictAlgorithm: ConflictAlgorithm.ignore,
            );
            if (inserted > 0) {
              await txn.insert(
                'notification_log',
                {
                  'id': 'ext_notif_$id',
                  'kind': 'external',
                  'ref': portalId,
                  'title': 'تفعيل جديد من الشركة',
                  'body': 'افتح «تفعيل خارجي» لتسجيله ديناً أو مقبوضاً',
                  'event_key': raw,
                  'type': 'external',
                  'at': stamp,
                  'raw_json': jsonEncode({
                    'activationId': id,
                    'portalSubscriptionId': portalId,
                    'subscriberId': subscriberId,
                    'expires': raw,
                  }),
                },
                conflictAlgorithm: ConflictAlgorithm.ignore,
              );
              created.add((await txn.query('external_activations',
                      where: 'id = ?', whereArgs: [id], limit: 1))
                  .first);
            }
          }
          await txn.insert(
            'external_activation_snapshot',
            {
              'portal_subscription_id': portalId,
              'expires_at': raw,
              'updated_at': stamp,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        return created;
      });

  /// مطابق لعلامة التطبيق الأصلي (15 دقيقة): تفعيل سجّله MILANO نفسه لا يُعرض
  /// خارجياً حتى لا يُضاف دينه مرتين. تأكيدات التفعيل الخارجي لا تُحسب.
  Future<bool> _activatedByUs(
      UnitOfWorkTxn txn, String portalId, String snapshotAt) async {
    final previous = DateTime.tryParse(snapshotAt)?.toUtc() ?? _now().toUtc();
    final since = previous.subtract(_ownActivationWindow).toIso8601String();
    final rows = await txn.rawQuery(
      "SELECT 1 FROM operations WHERE kind = 'activation' "
      "AND status = 'committed' AND subject_id = ? AND created_at >= ? "
      'AND op_id NOT IN (SELECT op_id FROM external_activations '
      'WHERE op_id IS NOT NULL) LIMIT 1',
      [portalId, since],
    );
    return rows.isNotEmpty;
  }

  Future<({int total, List<Map<String, Object?>> items})> activations({
    String? status,
    int limit = 100,
    int offset = 0,
  }) async {
    final where = status == null ? null : 'status = ?';
    final args = status == null ? null : <Object?>[status];
    final count = await db.rawQuery(
        'SELECT COUNT(*) AS n FROM external_activations${where == null ? '' : ' WHERE $where'}',
        args);
    final items = await db.query('external_activations',
        where: where,
        whereArgs: args,
        orderBy: 'detected_at DESC, id DESC',
        limit: limit,
        offset: offset);
    return (total: ((count.first['n'] as num?) ?? 0).toInt(), items: items);
  }

  Future<Map<String, Object?>> byId(String id) async {
    final rows = await db.query('external_activations',
        where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) throw StateError('التفعيل الخارجي غير موجود');
    return rows.first;
  }

  /// تأكيد المراجعة. debt/paid يمرّان بمسار التفعيل المالي القائم نفسه،
  /// وتحديث حالة التنبيه داخل نفس المعاملة (ذرّي). companyEnabled بلا أثر مالي.
  Future<({OperationOutcome outcome, Map<String, Object?> row})> confirm({
    required String id,
    required String opId,
    required ExternalActivationDecision decision,
    required int expectedRevision,
    double amount = 0,
    String note = '',
  }) async {
    final row = await byId(id);
    final status = '${row['status']}';
    final resolvedOpId = '${row['op_id'] ?? ''}';
    if (status != 'pending' && resolvedOpId != opId) {
      throw StateError('التفعيل الخارجي محسوم مسبقاً');
    }
    if (status == 'pending' &&
        ((row['revision'] as num?)?.toInt() ?? 0) != expectedRevision) {
      throw StateError('stale_revision');
    }
    final portalId = '${row['portal_subscription_id']}';
    if (!amount.isFinite || amount < 0) {
      throw ArgumentError('المبلغ غير صالح');
    }
    final stamp = _stamp;
    if (decision == ExternalActivationDecision.companyEnabled) {
      if (status != 'pending') {
        // إعادة نفس الطلب: لا كتابة جديدة.
        return (
          outcome: OperationOutcome(
              opId: opId, state: OperationState.committed, result: {'id': id}),
          row: row,
        );
      }
      await UnitOfWork(db).run((txn) async {
        final changed = await txn.update(
          'external_activations',
          {
            'status': 'company_enabled',
            'op_id': opId,
            'resolved_at': stamp,
            'note': note.trim().isEmpty ? null : note.trim(),
            'revision': expectedRevision + 1,
          },
          where: "id = ? AND status = 'pending' AND revision = ?",
          whereArgs: [id, expectedRevision],
        );
        if (changed != 1) throw StateError('تغيّر التفعيل الخارجي أثناء المراجعة');
      });
      return (
        outcome: OperationOutcome(
            opId: opId, state: OperationState.committed, result: {'id': id}),
        row: await byId(id),
      );
    }
    if (amount <= 0) {
      throw ArgumentError('تسجيل الدين أو القبض يحتاج مبلغاً أكبر من صفر');
    }
    final paid = decision == ExternalActivationDecision.paid;
    final outcome = await FinancialWorkflowService(db: db, now: _now)
        .recordActivation(
      opId: opId,
      subscriptionId: portalId,
      amount: amount,
      paid: paid,
      chargeNote: note.trim().isEmpty
          ? (paid ? 'تفعيل خارجي مقبوض' : 'تفعيل خارجي على الدين')
          : note.trim(),
      payNote: paid ? note.trim() : null,
      businessKey: 'ext-activation:$id',
      afterEffects: (FinancialWriteSession session) async {
        final changed = await session.operation.update(
          'external_activations',
          {
            'status': paid ? 'recorded_paid' : 'recorded_debt',
            'amount': amount,
            'op_id': opId,
            'resolved_at': stamp,
            'note': note.trim().isEmpty ? null : note.trim(),
            'revision': expectedRevision + 1,
          },
          where: "id = ? AND status = 'pending' AND revision = ?",
          whereArgs: [id, expectedRevision],
        );
        if (changed != 1) {
          throw StateError('تغيّر التفعيل الخارجي أثناء المراجعة');
        }
      },
    );
    return (outcome: outcome, row: await byId(id));
  }

  /// تجاهل التنبيه بلا أثر مالي (بقفل إصدار).
  Future<Map<String, Object?>> dismiss(String id,
      {required int expectedRevision, String note = ''}) async {
    final changed = await db.update(
      'external_activations',
      {
        'status': 'dismissed',
        'resolved_at': _stamp,
        'note': note.trim().isEmpty ? null : note.trim(),
        'revision': expectedRevision + 1,
      },
      where: "id = ? AND status = 'pending' AND revision = ?",
      whereArgs: [id, expectedRevision],
    );
    if (changed != 1) throw StateError('تغيّر التفعيل الخارجي أو حُسم مسبقاً');
    return byId(id);
  }
}
