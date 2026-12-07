import '../access/read_session.dart';
import '../readiness/activation_readiness_guard.dart';
import 'experimental_relational_mode.dart';

class ReleaseBlockerItem {
  const ReleaseBlockerItem({
    required this.id,
    required this.description,
    required this.resolved,
    this.evidence,
  });
  final String id;
  final String description;
  final bool resolved;
  final String? evidence;
}

class ReleaseReadiness {
  const ReleaseReadiness({
    required this.canCutOver,
    required this.experimentalModeActive,
    required this.operationalBlockers,
    required this.mandatoryBlockers,
    required this.warnings,
  });
  final bool canCutOver;
  final bool experimentalModeActive;
  final List<String> operationalBlockers;
  final List<ReleaseBlockerItem> mandatoryBlockers;
  final List<String> warnings;
}

/// بوابة إصدار fail-closed: تمنع أي تحويل إنتاجي إلى البنية العلائقية
/// ما دام أي مانع إلزامي غير مغلق. لا توجد أي طريقة لتجاوزها من الإعدادات.
class ReleaseReadinessGuard {
  const ReleaseReadinessGuard({
    this.mode = const ExperimentalRelationalMode(),
  });

  final ExperimentalRelationalMode mode;

  /// مانعات الإصدار الموثقة في ROADMAP/DATA_SAFETY. لا يُحذف منها بند
  /// إلا بدليل مرفق وموافقة مستقلة.
  static const List<ReleaseBlockerItem> mandatoryBlockers = [
    ReleaseBlockerItem(
        id: 'sqlcipher',
        description: 'تشفير SQLCipher الفعلي على Windows وAndroid وiOS',
        resolved: false),
    ReleaseBlockerItem(
        id: 'native-engines',
        description: 'التزامن بمحركي Flutter أصليين مستقلين',
        resolved: false),
    ReleaseBlockerItem(
        id: 'archived-debt',
        description: 'تكافؤ تخصيص دين الأرشيف مع التنفيذ القديم',
        resolved: false),
    ReleaseBlockerItem(
        id: 'milano-json',
        description: 'الترحيل الكامل لملف milano_connect.json القديم',
        resolved: false),
    ReleaseBlockerItem(
        id: 'signal-cache',
        description: 'الترحيل الكامل لـsignalCache وكاش FAT/FDT',
        resolved: false),
    ReleaseBlockerItem(
        id: 'optical-sentinel',
        description: 'التحقق من دلالات Sentinel للقراءة الضوئية',
        resolved: false),
    ReleaseBlockerItem(
        id: 'plaintext-leftovers',
        description: 'إزالة ملفات staging النصية المتبقية بعد الانهيار',
        resolved: false),
    ReleaseBlockerItem(
        id: 'drive-integration',
        description: 'تكامل Google Drive الحقيقي والتحقق منه',
        resolved: false),
    ReleaseBlockerItem(
        id: 'backup-freshness',
        description: 'حداثة النسخة عبر سجل عمليات دائم لا أعداد/طوابع فقط',
        resolved: false),
    ReleaseBlockerItem(
        id: 'restore-coordination',
        description: 'تنسيق الاستعادة مع كل اتصالات قاعدة البيانات النشطة',
        resolved: false),
  ];

  Future<ReleaseReadiness> evaluate(ReadSession session) async {
    final operational =
        await const ActivationReadinessGuard().evaluate(session);
    final unresolved = mandatoryBlockers.where((b) => !b.resolved).toList();
    final canCutOver = operational.ready && unresolved.isEmpty;
    return ReleaseReadiness(
      canCutOver: canCutOver,
      experimentalModeActive: mode.enabled,
      operationalBlockers: operational.blockers,
      mandatoryBlockers: mandatoryBlockers,
      warnings: [
        ...operational.warnings,
        if (mode.enabled && !canCutOver)
          'الوضع التجريبي مفعّل لكن التحويل الإنتاجي ممنوع لوجود مانعات.',
      ],
    );
  }
}
