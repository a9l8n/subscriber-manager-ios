import 'dart:convert';
import 'dart:math';

import '../../services/finance/finance_engine.dart' show fnv1a;

/// هوية العملية المالية ومنع تكرارها بين السجلات المستوردة والجديدة.
///
/// - السجلات المستوردة تحتفظ بمعرّفاتها الأصلية حرفياً (لا يُعاد توليدها أبداً).
/// - العمليات الجديدة تأخذ بادئة `op1_` + وقت + عشوائية آمنة، فلا تتطابق مع
///   المعرّفات الرقمية القديمة إلا باحتمال مهمَل.
/// - الهوية الموحّدة: opId ثم id ثم بصمة المحتوى (نفس ترتيب المحرك المالي).
class OperationId {
  const OperationId._();

  static const String newPrefix = 'op1_';

  static String generate({DateTime? now, Random? random}) {
    final millis = (now ?? DateTime.now()).toUtc().millisecondsSinceEpoch;
    final rng = random ?? Random.secure();
    final randomHex = List.generate(
      16,
      (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    return '$newPrefix${millis}_$randomHex';
  }

  static bool isNewStyle(String id) => id.startsWith(newPrefix);

  /// مفتاح هوية ثابت لأي صف مالي (قديم أو جديد).
  static String identityOf(Map<String, dynamic> row) {
    final op = '${row['opId'] ?? ''}'.trim();
    if (op.isNotEmpty) return 'op:$op';
    final id = '${row['id'] ?? ''}'.trim();
    if (id.isNotEmpty) return 'id:$id';
    return 'content:${payloadFingerprint(row)}';
  }

  /// الحقول التي تُحدّد «نفس العملية» عند غياب المعرّف.
  static const List<String> payloadFields = [
    'type',
    'amount',
    'customerId',
    'subId',
    'createdAt',
    'date',
    'description',
    'note',
    'archiveCycleId',
    'rebateMonth',
    'fundingAccount',
    'priorDebtPayment',
    'workKind',
    'workRef',
    'workMonth',
    'salePrice',
    'capitalPart',
    'workExpenseCategory',
    'workSubscriber',
    'itemName',
  ];

  /// بصمة محتوى حتمية (كشف تغيّر، ليست ضماناً أمنياً).
  static String payloadFingerprint(Map<String, dynamic> row) {
    final selected = <String, Object?>{
      for (final key in payloadFields)
        if (row.containsKey(key)) key: row[key],
    };
    final text = jsonEncode(_canonical(selected));
    final a = fnv1a(text);
    final b = fnv1a('${text.length}:$text');
    return '${a.toRadixString(16).padLeft(8, '0')}${b.toRadixString(16).padLeft(8, '0')}';
  }

  static Object? _canonical(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((k) => '$k').toList()..sort();
      return {for (final k in keys) k: _canonical(value[k])};
    }
    if (value is List) return [for (final v in value) _canonical(v)];
    return value;
  }
}
