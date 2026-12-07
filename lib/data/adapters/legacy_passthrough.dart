import 'dart:convert';

import '../schema/field_ownership.dart';

/// القراءة الوحيدة المسموحة من `raw_json` للحقول القديمة غير المطبّعة.
///
/// كل حقل يجب أن يكون مُعلناً في [FieldOwnership] كنوع
/// [OwnerKind.immutablePassthrough] وبمساره الصريح `raw_json#<field>`.
/// `raw_json` نفسه لا يُعدَّل ولا يُكتب، وأي حقل آخر يُرفض.
class LegacyPassthrough {
  const LegacyPassthrough._();

  static Map<String, Object?> readAll(
    String rawJson, {
    required String entity,
    required Iterable<String> fields,
  }) {
    Map<dynamic, dynamic> decoded;
    try {
      final value = jsonDecode(rawJson);
      if (value is! Map) return const {};
      decoded = value;
    } catch (_) {
      return const {};
    }
    final out = <String, Object?>{};
    for (final field in fields) {
      final owner = FieldOwnership.ownerOf(entity, field);
      if (owner == null ||
          owner.kind != OwnerKind.immutablePassthrough ||
          owner.owner != 'raw_json#$field') {
        throw StateError(
            'الحقل $entity.$field ليس ممراً ثابتاً مصرّحاً من raw_json');
      }
      if (decoded.containsKey(field)) out[field] = decoded[field];
    }
    return out;
  }
}
