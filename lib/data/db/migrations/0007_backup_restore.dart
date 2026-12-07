import '../migration.dart';

/// النسخ والاستعادة:
/// - `backup_queue`: طابور نسخ دائم (لا يُحذف منه شيء في هذه المرحلة).
/// - `backup_history`: أحداث النسخ.
/// - `restore_history`: أثر كل استعادة (بعد نجاحها أو فشلها).
final Migration migration0007BackupRestore = Migration(
  version: 7,
  name: 'backup_restore',
  statements: [
    '''
    CREATE TABLE backup_queue (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      backup_id TEXT NOT NULL UNIQUE,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      status TEXT NOT NULL CHECK (
        status IN ('queued', 'uploading', 'verified', 'failed', 'interrupted')
      ),
      encrypted_path TEXT,
      encrypted_sha256 TEXT,
      manifest_json TEXT NOT NULL,
      provider TEXT,
      provider_ref TEXT,
      attempts INTEGER NOT NULL DEFAULT 0,
      error TEXT
    )
    ''',
    'CREATE INDEX ix_backup_queue_status ON backup_queue(status, id)',
    '''
    CREATE TABLE backup_history (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      backup_id TEXT NOT NULL,
      event TEXT NOT NULL,
      detail_json TEXT,
      at TEXT NOT NULL
    )
    ''',
    'CREATE INDEX ix_backup_history_id ON backup_history(backup_id, id)',
    '''
    CREATE TABLE restore_history (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      backup_id TEXT,
      target_path TEXT NOT NULL,
      before_path TEXT,
      result TEXT NOT NULL,
      detail_json TEXT,
      at TEXT NOT NULL
    )
    ''',
  ],
);
