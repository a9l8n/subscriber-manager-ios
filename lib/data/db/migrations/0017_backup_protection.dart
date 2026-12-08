import '../migration.dart';

/// CS7 — نسخ يدوية محمية لا تمسها سياسة الاحتفاظ.
final Migration migration0017BackupProtection = Migration(
  version: 17,
  name: 'backup_protection',
  statements: [
    '''
    CREATE TABLE backup_protected (
      backup_id TEXT PRIMARY KEY,
      at TEXT NOT NULL
    )
    ''',
  ],
);
