import '../migration.dart';

/// فهارس أداء مقاسة (لا تغيّر أي دلالة مالية أو ترتيباً منطقياً):
/// - تصفية المشتركين حسب حالة الإيقاف.
/// - ترقيم صفحات keyset بالترتيب الأصلي.
/// - إشعارات مفتوحة مرتبة بالوقت.
/// - طابور واتساب حسب الحالة والوقت.
/// - قراءة السجل حسب المخزن والترتيب الأصلي.
final Migration migration0008PerformanceIndexes = Migration(
  version: 8,
  name: 'performance_indexes',
  statements: [
    'CREATE INDEX ix_sub_suspended ON subscribers(suspended)',
    'CREATE INDEX ix_sub_legacy_seq ON subscribers(legacy_seq)',
    'CREATE INDEX ix_notif_state_at ON notification_log(state, at DESC)',
    'CREATE INDEX ix_wa_outbox_status_time ON wa_outbox(status, created_at)',
    'CREATE INDEX ix_tx_source_seq ON transactions(source, legacy_seq)',
  ],
);
