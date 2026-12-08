import '../migration.dart';

/// حفظ علم «هل أثّرت حركة المالك على الصندوق» بدل فقده في المسار العلائقي.
///
/// `OwnerLedger` الأصلي يتعامل مع `cashAffected`: تسديد سابق خرج من الصندوق
/// فعلاً لا يُخصم مرتين. العمود نصي مثل `voided`/`to_card`:
/// null = مؤثرة (السلوك الأصلي)، `'false'` = غير مؤثرة.
/// لا يغيّر أي معادلة ولا أي صف قائم.
final Migration migration0010OwnerCashAffected = Migration(
  version: 10,
  name: 'owner_cash_affected',
  statements: [
    'ALTER TABLE owner_entries ADD COLUMN cash_affected TEXT',
  ],
);
