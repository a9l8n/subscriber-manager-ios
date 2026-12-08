/// وصف شكل استجابة بوابة FTTH بلا كشف أي قيمة.
///
/// الغرض: توثيق عقد `/api/current-user` من استجابة حقيقية يلتقطها المالك،
/// بأسماء الحقول وأنواعها فقط. لا تُطبع قيم النصوص أو الأرقام أبداً، ولا
/// يُرسل شيء عبر الشبكة. بعد التوثيق يمكن كتابة محلّل اسم الوكيل الحقيقي.
library;

/// وصف مُنقّى: أسماء المفاتيح تبقى (هي العقد)، والقيم تُستبدل بأنواعها.
Map<String, Object?> describePortalResponse(Object? value, {int maxDepth = 6}) {
  Object? describe(Object? node, int depth) {
    if (depth > maxDepth) return {'type': 'truncated'};
    if (node == null) return 'null';
    if (node is bool) return 'bool';
    if (node is num) return 'number';
    if (node is String) return {'type': 'string', 'empty': node.isEmpty};
    if (node is List) {
      return {
        'type': 'list',
        'length': node.length,
        if (node.isNotEmpty) 'first': describe(node.first, depth + 1),
      };
    }
    if (node is Map) {
      final keys = node.keys.map((key) => '$key').toList()..sort();
      return {
        'type': 'object',
        'keys': {
          for (final key in keys) key: describe(node[key], depth + 1),
        },
      };
    }
    return {'type': node.runtimeType.toString()};
  }

  final described = describe(value, 0);
  return described is Map<String, Object?>
      ? described
      : {'type': '$described'};
}

/// المسارات الصالحة لـ`MILANO_AGENT_NAME_FIELD`: الحقول النصية غير الفارغة تحت
/// `model` (ما يستلمه محلّل الهوية)، بأسمائها فقط. لا يمر عبر القوائم.
List<String> agentNameFieldCandidates(Object? response) {
  final root = response is Map && response['model'] is Map
      ? response['model'] as Map
      : response;
  final out = <String>[];
  void walk(Object? node, List<String> path) {
    if (node is String) {
      if (node.trim().isNotEmpty && path.isNotEmpty) out.add(path.join('.'));
    } else if (node is Map && path.length < 6) {
      for (final entry in node.entries) {
        final key = '${entry.key}';
        if (RegExp(r'^[A-Za-z0-9_]+$').hasMatch(key)) {
          walk(entry.value, [...path, key]);
        }
      }
    }
  }

  walk(root, const []);
  return out..sort();
}
