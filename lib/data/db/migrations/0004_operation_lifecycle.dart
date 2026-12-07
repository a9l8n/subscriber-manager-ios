import '../migration.dart';

/// دورة حياة العمليات المالية والكتابة الآمنة:
/// - حقول النية (payload مُنقّى) على صف العملية قبل أي طلب خارجي.
/// - سجل أحداث غير قابل للتراجع (يبقى حتى لو تراجعت المعاملة الأصلية).
/// - عمود `revision` للجداول القابلة للتعديل لمنع الكتابة من لقطة قديمة.
final Migration migration0004OperationLifecycle = Migration(
  version: 4,
  name: 'operation_lifecycle',
  statements: [
    'ALTER TABLE operations ADD COLUMN intent_json TEXT',
    'ALTER TABLE operations ADD COLUMN intent_hash TEXT',
    'ALTER TABLE operations ADD COLUMN attempts INTEGER NOT NULL DEFAULT 0',
    'ALTER TABLE operations ADD COLUMN last_attempt_at TEXT',
    'ALTER TABLE operations ADD COLUMN needs_review_reason TEXT',
    'ALTER TABLE operations ADD COLUMN updated_at TEXT',
    '''
    CREATE TABLE operation_events (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      op_id TEXT NOT NULL,
      event TEXT NOT NULL CHECK (event IN (
        'claimed', 'committed', 'failed', 'conflict',
        'needs_review', 'replayed', 'manual_resolution'
      )),
      detail_json TEXT,
      at TEXT NOT NULL
    )
    ''',
    'CREATE INDEX ix_op_events ON operation_events(op_id, id)',
    'ALTER TABLE subscribers ADD COLUMN revision INTEGER NOT NULL DEFAULT 0',
    'ALTER TABLE settings ADD COLUMN revision INTEGER NOT NULL DEFAULT 0',
    'ALTER TABLE owner_entries ADD COLUMN revision INTEGER NOT NULL DEFAULT 0',
    'ALTER TABLE closed_periods ADD COLUMN revision INTEGER NOT NULL DEFAULT 0',
    'ALTER TABLE debt_intents ADD COLUMN revision INTEGER NOT NULL DEFAULT 0',
  ],
);
