import 'migration.dart';
import 'migrations/0001_initial.dart';
import 'migrations/0002_operation_guards.dart';
import 'migrations/0003_import_support.dart';
import 'migrations/0004_operation_lifecycle.dart';
import 'migrations/0005_business_operation_keys.dart';
import 'migrations/0006_non_financial_domains.dart';
import 'migrations/0007_backup_restore.dart';
import 'migrations/0008_performance_indexes.dart';
import 'migrations/0009_central_api.dart';
import 'migrations/0010_owner_cash_affected.dart';
import 'migrations/0011_inventory_sales.dart';
import 'migrations/0012_inventory_invoices.dart';
import 'migrations/0013_external_activations.dart';
import 'migrations/0014_landed_costs.dart';
import 'migrations/0015_consent_types.dart';
import 'migrations/0016_push_notifications.dart';
import 'migrations/0017_backup_protection.dart';
import 'migrations/0018_device_credentials.dart';
import 'migrations/0019_count_proposals.dart';

/// كل ترحيلات المخطط المعروفة، مرتبة. على التطبيق رفض أي قاعدة تحمل إصداراً
/// غير موجود هنا (`SchemaTooNewException`).
final List<Migration> kMigrations = [
  migration0001Initial,
  migration0002OperationGuards,
  migration0003ImportSupport,
  migration0004OperationLifecycle,
  migration0005BusinessOperationKeys,
  migration0006NonFinancialDomains,
  migration0007BackupRestore,
  migration0008PerformanceIndexes,
  migration0009CentralApi,
  migration0010OwnerCashAffected,
  migration0011InventorySales,
  migration0012InventoryInvoices,
  migration0013ExternalActivations,
  migration0014LandedCosts,
  migration0015ConsentTypes,
  migration0016PushNotifications,
  migration0017BackupProtection,
  migration0018DeviceCredentials,
  migration0019CountProposals,
];
