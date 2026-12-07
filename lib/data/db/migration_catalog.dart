import 'migration.dart';
import 'migrations/0001_initial.dart';
import 'migrations/0002_operation_guards.dart';

/// كل ترحيلات المخطط المعروفة، مرتبة. على التطبيق رفض أي قاعدة تحمل إصداراً
/// غير موجود هنا (`SchemaTooNewException`).
final List<Migration> kMigrations = [
  migration0001Initial,
  migration0002OperationGuards,
];
