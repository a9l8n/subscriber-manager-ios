import 'package:flutter/material.dart';

import '../services/debt_ops.dart';

/// ينفّذ عملية دين؛ إن فشل الحفظ بعد نجاح التفعيل يعرض إعادة المحاولة
/// (بنفس معرّف العملية: لا تفعيل ولا خصم ولا دين مكرر). null = أجّلها المستخدم.
Future<DebtOpResult?> runDebtWithRetry(
  BuildContext context,
  Future<DebtOpResult> Function() op,
) async {
  while (true) {
    try {
      return await op();
    } on DebtSaveException {
      if (!context.mounted) return null;
      final retry = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (d) => AlertDialog(
          title: const Text('ما نجح حفظ الدين'),
          content: const Text(
              'تمّ التفعيل بنجاح ولن يُعاد أو يُخصم مرة ثانية، لكن لم يُحفظ الدين على الجهاز. أعد المحاولة الآن، أو أجّلها وسجّل الدين يدوياً من صفحة المشترك.',
              textAlign: TextAlign.right),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(d, false),
                child: const Text('تأجيل')),
            FilledButton(
                onPressed: () => Navigator.pop(d, true),
                child: const Text('إعادة محاولة حفظ الدين')),
          ],
        ),
      );
      if (retry != true) return null;
    }
  }
}
