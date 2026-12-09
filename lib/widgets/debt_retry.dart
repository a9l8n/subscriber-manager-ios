import 'package:flutter/material.dart';
import '../core/i18n.dart';

import '../services/debt_ops.dart';

/// Reuses the caller's operation ID when only the local save failed.
Future<bool> saveConfirmedFinanceOperation(
  BuildContext context,
  Future<void> Function() save,
) async {
  while (context.mounted) {
    try {
      await save();
      return true;
    } on DebtSaveException {
      if (!context.mounted) return false;
      final retry = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(Tr.t('تعذّر الحفظ')),
          content: Text(Tr.t('يمكنك إعادة حفظ العملية نفسها.')),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(Tr.t('إغلاق')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(Tr.t('إعادة الحفظ')),
            ),
          ],
        ),
      );
      if (retry != true) return false;
    } on StateError catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message)),
        );
      }
      return false;
    }
  }
  return false;
}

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
          title: Text(Tr.t('ما نجح حفظ الدين')),
          content: const Text(
              'انفعّل الاشتراك وما يتكرر ولا ينخصم مرة ثانية، بس الدين ما انحفظ على الجهاز. أعد المحاولة هسه، أو أجّلها وسجّل الدين يدوياً من صفحة المشترك.',
              textAlign: TextAlign.right),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(d, false),
                child: Text(Tr.t('تأجيل'))),
            FilledButton(
                onPressed: () => Navigator.pop(d, true),
                child: Text(Tr.t('إعادة محاولة حفظ الدين'))),
          ],
        ),
      );
      if (retry != true) return null;
    }
  }
}
