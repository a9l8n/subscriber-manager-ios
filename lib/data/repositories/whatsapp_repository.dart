import '../access/read_session.dart';
import '../models/whatsapp_rows.dart';

/// قراءة كل بيانات مركز الواتساب (بديل ملف milano_connect.json تدريجياً).
class WhatsappRepository {
  const WhatsappRepository();

  Future<List<WaServerRow>> servers(ReadSession s) async =>
      (await s.query('wa_servers', orderBy: 'id ASC')).map(WaServerRow.new).toList();

  Future<List<WaRuleRow>> rules(ReadSession s) async =>
      (await s.query('wa_rules', orderBy: 'event_type ASC')).map(WaRuleRow.new).toList();

  Future<List<WaTemplateRow>> templates(ReadSession s) async =>
      (await s.query('wa_templates', orderBy: 'event_type ASC, variant_id ASC'))
          .map(WaTemplateRow.new)
          .toList();

  Future<List<WaActiveTemplateRow>> activeTemplates(ReadSession s) async =>
      (await s.query('wa_active_templates', orderBy: 'event_type ASC'))
          .map(WaActiveTemplateRow.new)
          .toList();

  Future<List<WaConsentRow>> consents(ReadSession s) async =>
      (await s.query('wa_consents', orderBy: 'subscriber_id ASC'))
          .map(WaConsentRow.new)
          .toList();

  Future<List<WaConsentHistoryRow>> consentHistory(ReadSession s,
          {String? subscriberId}) async =>
      (await s.query('wa_consent_history',
              where: subscriberId == null ? null : 'subscriber_id = ?',
              whereArgs: subscriberId == null ? null : [subscriberId],
              orderBy: 'id DESC'))
          .map(WaConsentHistoryRow.new)
          .toList();

  Future<List<WaStoppedRow>> stopped(ReadSession s) async =>
      (await s.query('wa_stopped', orderBy: 'subscriber_id ASC'))
          .map(WaStoppedRow.new)
          .toList();

  Future<List<WaHandledEventRow>> handledEvents(ReadSession s) async =>
      (await s.query('wa_handled_events', orderBy: 'handled_at ASC'))
          .map(WaHandledEventRow.new)
          .toList();

  Future<List<WaCommLogRow>> commLog(ReadSession s, {String? subscriberId}) async =>
      (await s.query('wa_comm_log',
              where: subscriberId == null ? null : 'subscriber_id = ?',
              whereArgs: subscriberId == null ? null : [subscriberId],
              orderBy: 'id DESC'))
          .map(WaCommLogRow.new)
          .toList();

  Future<List<WaOutboxRow>> outbox(ReadSession s, {bool onlyPending = false}) async =>
      (await s.query('wa_outbox',
              where: onlyPending ? 'rejected = 0' : null,
              orderBy: 'created_at ASC, op_id ASC'))
          .map(WaOutboxRow.new)
          .toList();

  Future<List<WaRevisionRow>> revisions(ReadSession s) async =>
      (await s.query('wa_revisions', orderBy: 'subscriber_id ASC'))
          .map(WaRevisionRow.new)
          .toList();

  Future<List<WaOpReviewRow>> opReview(ReadSession s) async =>
      (await s.query('wa_op_review', orderBy: 'id DESC'))
          .map(WaOpReviewRow.new)
          .toList();
}
