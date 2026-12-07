import '../migration.dart';

/// جداول دعم استيراد البيانات القديمة بأمان:
/// - `legacy_unknown_fields`: الحقول القديمة غير المملوكة لأعمدة (قيم JSON ثابتة).
/// - `import_runs`: سجل الاستيراد لمنع التكرار وكشف تعارض النسخ.
/// - `import_quarantine`: أي سجل قديم لا يمكن إدراجه (يحفظ حرفياً لا يُهمل).
/// - اسم مدين الدورة المقفلة (كان في raw_json فقط).
final Migration migration0003ImportSupport = Migration(
  version: 3,
  name: 'legacy_import_support',
  statements: [
    'ALTER TABLE closed_period_debtors ADD COLUMN name TEXT',
    '''
    CREATE TABLE legacy_unknown_fields (
      entity TEXT NOT NULL,
      row_key TEXT NOT NULL,
      field TEXT NOT NULL,
      value_json TEXT NOT NULL,
      PRIMARY KEY (entity, row_key, field)
    )
    ''',
    'CREATE INDEX ix_unknown_entity ON legacy_unknown_fields(entity, row_key)',
    '''
    CREATE TABLE import_runs (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      source_fingerprint TEXT NOT NULL UNIQUE,
      source_version TEXT,
      started_at TEXT NOT NULL,
      completed_at TEXT,
      status TEXT NOT NULL CHECK (status IN ('running', 'completed', 'failed')),
      report_json TEXT
    )
    ''',
    'CREATE INDEX ix_import_runs_status ON import_runs(status, started_at)',
    '''
    CREATE TABLE import_quarantine (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      import_fingerprint TEXT NOT NULL,
      entity TEXT NOT NULL,
      legacy_index INTEGER,
      reason TEXT NOT NULL,
      raw_json TEXT NOT NULL
    )
    ''',
    'CREATE INDEX ix_quarantine_import ON import_quarantine(import_fingerprint, entity)',
  ],
);
