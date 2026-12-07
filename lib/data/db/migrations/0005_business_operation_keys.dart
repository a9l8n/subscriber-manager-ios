import '../migration.dart';

/// مفتاح العملية التجارية: يمنع نفس العملية (نفس الحدث/المرجع الخارجي) من أن
/// تُسجَّل مرتين بمعرّفين مختلفين، دون منع دفعتين مشروعتين منفصلتين.
final Migration migration0005BusinessOperationKeys = Migration(
  version: 5,
  name: 'business_operation_keys',
  statements: [
    'ALTER TABLE operations ADD COLUMN business_key TEXT',
    '''
    CREATE UNIQUE INDEX ux_ops_business ON operations(business_key)
      WHERE business_key IS NOT NULL AND business_key <> ''
    ''',
  ],
);
