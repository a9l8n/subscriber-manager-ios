import 'package:sqflite/sqflite.dart';

import '../../services/finance/finance_time.dart';
import '../db/unit_of_work.dart';
import '../write/financial_write_session.dart';

/// هل صار التذكير قديماً بعد تجهيزه (تسديد أو تجديد)؟
///
/// القرار مبني على **حدث لاحق** لتاريخ تجهيز الرسالة، لا على الرصيد وحده:
/// - تذكير الدين: عملية مالية معتمدة بعد التجهيز والدين الكلي صار صفراً أو أقل.
/// - تذكير الانتهاء: تفعيل معتمد أو تفعيل خارجي مكتشف بعد التجهيز.
///
/// رسائل العمليات لا تُلغى أبداً. إن تعذّر التحقق (هوية ملتبسة) تُحجز.
class ReminderObsolescence {
  const ReminderObsolescence._();

  static const String paid = 'obsolete_paid';
  static const String renewed = 'obsolete_renewed';
  static const String unverifiable = 'debt_unverifiable';

  static const Set<String> _debtTypes = {'debtReminder', 'promiseDue'};
  static const Set<String> _expiryTypes = {
    'expiry3d',
    'expiry1d',
    'expiryDay',
    'afterExpiry',
  };

  /// null = ما زال صالحاً للإرسال.
  static Future<String?> reasonFor(Database db, String opId) =>
      UnitOfWork(db).run((txn) async {
        final rows = await txn.query('wa_outbox',
            where: 'op_id = ?', whereArgs: [opId], limit: 1);
        if (rows.isEmpty) return null;
        final row = rows.first;
        if ('${row['kind']}' != 'reminder') return null;
        final type = '${row['event_type'] ?? ''}';
        final isDebt = _debtTypes.contains(type);
        if (!isDebt && !_expiryTypes.contains(type)) return null;
        final subscriberId = '${row['subscriber_id'] ?? ''}';
        final since = DateTime.tryParse('${row['created_at'] ?? ''}')?.toUtc();
        if (subscriberId.isEmpty || since == null) return null;

        final matches = await txn.query('subscribers',
            where: 'id = ? OR portal_subscription_id = ?',
            whereArgs: [subscriberId, subscriberId]);
        final portalIds = <String>{
          for (final m in matches)
            if ('${m['portal_subscription_id'] ?? ''}'.isNotEmpty)
              '${m['portal_subscription_id']}',
        };
        final ids = <String>{
          subscriberId,
          for (final m in matches) '${m['id']}',
          ...portalIds,
        }.toList();
        final marks = List.filled(ids.length, '?').join(',');

        // بعد الانتهاء: تاريخ انتهاء مغاير لمرساة الرسالة يعني أنه جدّد.
        if (type == 'afterExpiry' && portalIds.isNotEmpty) {
          final anchor =
              '${row['business_key'] ?? ''}'.split(':').lastOrNull ?? '';
          final portal = await txn.query('portal_subscriptions',
              where:
                  'subscription_id IN (${List.filled(portalIds.length, '?').join(',')})',
              whereArgs: portalIds.toList());
          for (final p in portal) {
            final expires = BaghdadTime.parse(p['expires_at']);
            if (expires != null &&
                anchor.length == 10 &&
                BaghdadTime.dayKey(expires) != anchor) {
              return renewed;
            }
          }
        }

        bool after(Object? value) {
          final at = DateTime.tryParse('${value ?? ''}')?.toUtc();
          return at != null && !at.isBefore(since);
        }

        final operations = await txn.rawQuery(
          "SELECT kind, committed_at, created_at FROM operations "
          "WHERE status = 'committed' AND subject_id IN ($marks)",
          ids,
        );
        final recent = [
          for (final op in operations)
            if (after(op['committed_at'] ?? op['created_at'])) op,
        ];

        if (!isDebt) {
          if (recent.any((op) => op['kind'] == 'activation')) return renewed;
          final external = await txn.rawQuery(
            "SELECT detected_at FROM external_activations "
            "WHERE status <> 'dismissed' AND portal_subscription_id IN ($marks)",
            ids,
          );
          return external.any((e) => after(e['detected_at'])) ? renewed : null;
        }

        if (recent.isEmpty) return null;
        if (portalIds.length > 1) return unverifiable;
        try {
          final debt = await FinancialWriteSession(txn).totalDebtFor(
              portalIds.isEmpty ? subscriberId : portalIds.first);
          return debt <= 0.0001 ? paid : null;
        } catch (_) {
          return unverifiable;
        }
      });
}
