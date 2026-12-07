# M11 — خطة دمج التطبيق (وضع تجريبي معزول)

> **ليست إذناً للتحويل الإنتاجي.** العلم التجريبي معطّل افتراضياً، وبوابة الجاهزية
> fail-closed تمنع أي تحويل ما دامت المانعات قائمة. لم يُعدَّل أي مسار إنتاجي في هذه المرحلة.

## المبادئ

1. **كاتب واحد لكل بنية نشطة:** في أي مرحلة، الكتابة إما إلى القاعدة القديمة أو العلائقية — لا كتابة مزدوجة غير محكومة.
2. **العلم معطّل افتراضياً:** `--dart-define=EXPERIMENTAL_RELATIONAL=true` فقط، بلا مفتاح إعدادات.
3. **التطبيق القديم يعمل كما هو:** لا تغيير في `AppState` أو الواجهة حين يكون العلم مطفأً.
4. **القراءة المزدوجة للتشخيص فقط:** مقارنة الانحراف مسموحة في الاختبارات، لا في الإنتاج.
5. **كل مرحلة لها بوابة اختبار وcheckpoint محلي.**

## خريطة مسارات AppState

| المسار | الموضع الحالي | البديل العلائقي | المرحلة |
|---|---|---|---|
| التحميل والحفظ | `app_state.dart:477-661` | `WakeelDatabase` + `MigrationRunner` + `UnitOfWork` | S1 |
| مزامنة البوابة | `3456-3526` | `FtthApi` كما هو + `portal_subscriptions` | S2 |
| مطابقة الهوية | `1147-1240` | استعلامات المستودعات + نفس منطق المطابقة | S2 |
| عرض الدين | `769-776`, `4327-4387` | `FinancialWriteSession` + `DebtLedger` | S2 |
| التسديد | `addPayment 2130` | `FinancialWorkflowService.recordPayment` | S3 |
| إضافة الدين | `addDebtOp 1600` | `recordCharge` | S3 |
| التفعيل | `recordActivationCharge 1653` | `recordActivation` + نوايا | S3 |
| المصاريف | `addExpense 3124` | `recordExpense` | S3 |
| الراجع | `addRebate 5330` | `recordRebate` | S3 |
| المالك | `5152-5229` | `recordOwnerEntry` / `settleOwner` | S4 |
| الأرشيف | `payArchivedDebt 5676` | `collectArchivedDebt` (تخصيص مبسّط) | S4 |
| إقفال الدورة | `closeCycle 5527` | `recordClosedPeriod` (الملخص من المحرك) | S4 |
| التصحيح/العكس | `applyAuditCorrections 4602` · `deleteOperation 2938` | `applyAuditCorrection` · `reverseOperation` | S4 |
| الإعدادات | `setSetting 2714` | `SettingsWriteRepository` | S5 |
| الواتساب | `milano_connect.dart` + `milano_connect.json` | `WhatsappService` + جداول `wa_*` | S5 |
| ONT | `ontStatus` + `SignalCache` | `OntService` + `ont_readings/latest` | S5 |
| الإشعارات | `notification_center.dart` | `NotificationLedger` | S5 |
| النسخ/الاستعادة | `cloud_backup_service.dart` + `settings_screen.dart` | `DatabaseBackupService` + `BackupQueueService` + `RestoreService` | S6 |

## المراحل الفرعية وبواباتها

| المرحلة | المخرج | البوابة |
|---|---|---|
| **S0 (الآن)** | العلم، بوابة الجاهزية، خطة الدمج، مصفوفة التكافؤ، توثيق المنصات | تحليل + اختبارات وحدة/تكامل خضراء، لا تغيير سلوكي |
| S1 | فتح القاعدة العلائقية للقراءة فقط بجانب القديم (بلا كتابة) | انحراف قراءة صفري على fixtures |
| S2 | القراءة العلائقية للمشتركين والبوابة خلف العلم | تكافؤ بصمة كل fixture |
| S3 | كتابة العمليات المالية الأساسية (كاتب واحد: العلائقي في وضع التجربة) | تكافؤ قديم/علائقي بعد كل عملية + rollback |
| S4 | المالك/الأرشيف/الإقفال/التصحيح | كل المسارات المالية بتكافؤ كامل |
| S5 | الواتساب/ONT/الإشعارات/الإعدادات | اختبارات M7 ضمن التطبيق |
| S6 | النسخ/الاستعادة مع تنسيق الاتصالات وتأكيد صريح | تمرين استعادة كامل |

## قاعدة التحول (Cutover)

`ReleaseReadinessGuard.canCutOver` يجب أن تكون `true`، وهذا يتطلب:
- بوابة العمليات الحالية (`ActivationReadinessGuard`) خضراء: لا حجر مالي، لا تعارض مفتوح، لا عملية معلّقة/بمراجعة، لا استيراد غير مكتمل.
- **كل** المانعات الإلزامية العشرة مغلقة بدليل وموافقة مستقلة.

حتى ذلك الحين: `canCutOver = false` دائماً، والوضع التجريبي لا يتجاوزها.
