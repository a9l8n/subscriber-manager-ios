import '../migration.dart';

/// اعتماد دائم لجهاز الشريك: بصمة سر فقط، به يجدد الجهاز جلسته بنفس هويته.
final Migration migration0018DeviceCredentials = Migration(
  version: 18,
  name: 'device_credentials',
  statements: [
    '''
    CREATE TABLE api_device_credentials (
      device_id TEXT PRIMARY KEY REFERENCES api_devices(device_id),
      secret_hash TEXT NOT NULL,
      created_at TEXT NOT NULL,
      last_used_at TEXT NOT NULL
    )
    ''',
  ],
);
