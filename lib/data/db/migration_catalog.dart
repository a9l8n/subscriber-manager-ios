import 'migration.dart';
import 'migrations/0001_initial.dart';
import 'migrations/0002_operation_guards.dart';
import 'migrations/0003_import_support.dart';
import 'migrations/0004_operation_lifecycle.dart';
import 'migrations/0005_business_operation_keys.dart';

/// كل ترحيلات المخطط المعروفة، مرتبة. على التطبيق رفض أي قاعدة تحمل إصداراً
/// غير موجود هنا (`SchemaTooNewException`).
final List<Migration> kMigrations = [
  migration0001Initial,
  migration0002OperationGuards,
  migration0003ImportSupport,
  migration0004OperationLifecycle,
  migration0005BusinessOperationKeys,
];
