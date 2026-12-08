import 'dart:convert';
import 'dart:io';

import 'package:wakeel_app/server/portal_contract_probe.dart';

/// يطبع شكل استجابة بوابة محفوظة في ملف JSON بلا كشف أي قيمة.
///
/// الاستخدام:
///   dart run tool/portal_contract_probe.dart response.json
///
/// الملف لا يُرفع للمستودع: يحتوي استجابة حقيقية. لا يُرسل شيء عبر الشبكة.
void main(List<String> args) {
  if (args.length != 1) {
    stderr.writeln('الاستخدام: dart run tool/portal_contract_probe.dart <file.json>');
    exitCode = 64;
    return;
  }
  final file = File(args.single);
  if (!file.existsSync()) {
    stderr.writeln('الملف غير موجود: ${args.single}');
    exitCode = 66;
    return;
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(file.readAsStringSync());
  } catch (_) {
    stderr.writeln('الملف ليس JSON صالحاً');
    exitCode = 65;
    return;
  }
  stdout.writeln(const JsonEncoder.withIndent('  ')
      .convert(describePortalResponse(decoded)));
  stdout.writeln('\nالقيم الممكنة لـ MILANO_AGENT_NAME_FIELD (أسماء حقول فقط):');
  for (final path in agentNameFieldCandidates(decoded)) {
    stdout.writeln('  $path');
  }
}
