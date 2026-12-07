import '../migration.dart';

/// تكامل المجالات غير المالية:
/// - صلاحية القراءة الضوئية (لا تُخزَّن -40 كقياس صالح بلا دليل).
/// - دورة حياة الإشعارات ومنع تكرارها.
/// - علاقات المشترك بشبكة FAT/FDT مع إصدار.
/// - حالة الواتساب الدائمة (إيقاف طارئ، ساعات هدوء، وضع الإرسال).
/// - أعمدة طابور الواتساب القابلة للاستعلام ومفتاح الأعمال الفريد.
final Migration migration0006NonFinancialDomains = Migration(
  version: 6,
  name: 'non_financial_domains',
  statements: [
    'ALTER TABLE ont_readings ADD COLUMN valid INTEGER NOT NULL DEFAULT 1',
    'ALTER TABLE ont_readings ADD COLUMN invalid_reason TEXT',
    'ALTER TABLE notification_log ADD COLUMN state TEXT NOT NULL DEFAULT \'open\'',
    'ALTER TABLE notification_log ADD COLUMN resolved_at TEXT',
    '''
    CREATE UNIQUE INDEX ux_notif_event ON notification_log(kind, ref, event_key)
      WHERE event_key IS NOT NULL AND event_key <> ''
    ''',
    '''
    CREATE TABLE network_fats (
      fat_id TEXT PRIMARY KEY,
      zone TEXT,
      label TEXT,
      raw_json TEXT NOT NULL DEFAULT '{}',
      updated_at TEXT NOT NULL DEFAULT ''
    )
    ''',
    '''
    CREATE TABLE subscriber_network (
      subscriber_id TEXT PRIMARY KEY,
      fat_id TEXT,
      fdt_id TEXT,
      zone TEXT,
      revision INTEGER NOT NULL DEFAULT 0,
      updated_at TEXT NOT NULL DEFAULT ''
    )
    ''',
    'CREATE INDEX ix_subnet_fat ON subscriber_network(fat_id)',
    '''
    CREATE TABLE wa_state (
      key TEXT PRIMARY KEY,
      value_json TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )
    ''',
    'ALTER TABLE wa_outbox ADD COLUMN subscriber_id TEXT',
    'ALTER TABLE wa_outbox ADD COLUMN event_type TEXT',
    'ALTER TABLE wa_outbox ADD COLUMN scheduled_at TEXT',
    'ALTER TABLE wa_outbox ADD COLUMN expires_at TEXT',
    'ALTER TABLE wa_outbox ADD COLUMN attempts INTEGER NOT NULL DEFAULT 0',
    'ALTER TABLE wa_outbox ADD COLUMN updated_at TEXT',
    'ALTER TABLE wa_outbox ADD COLUMN business_key TEXT',
    '''
    CREATE UNIQUE INDEX ux_wa_outbox_business ON wa_outbox(business_key)
      WHERE business_key IS NOT NULL AND business_key <> ''
    ''',
    'CREATE INDEX ix_wa_outbox_sub ON wa_outbox(subscriber_id, event_type)',
  ],
);
