import '../migration.dart';

/// CS5 — موافقة الواتساب لكل نوع رسالة.
///
/// `types_json = NULL` يعني موافقة على كل الأنواع (سلوك السجلات السابقة)،
/// وقائمة (ولو فارغة) تعني الأنواع المذكورة فيها فقط.
final Migration migration0015ConsentTypes = Migration(
  version: 15,
  name: 'consent_types',
  statements: [
    'ALTER TABLE wa_consents ADD COLUMN types_json TEXT',
  ],
);
