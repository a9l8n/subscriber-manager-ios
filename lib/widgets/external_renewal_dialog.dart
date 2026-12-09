import 'package:flutter/material.dart';
import '../core/i18n.dart';
import '../core/semantic_colors.dart';

enum RenewalChoice { debt, paid, ignore }

/// تظهر عند اكتشاف تجديد تم من خارج التطبيق (مثلاً من Safari)
Future<RenewalChoice> showExternalRenewalDialog(
  BuildContext context,
  String name,
) async {
  final r = await showDialog<RenewalChoice>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      title: Text(Tr.t('تفعيل من تطبيق خارجي')),
      content: Text(
        Tr.p('تم تجديد اشتراك «{0}» من خارج التطبيق.\nتضيف دين لو واصل؟', [name]),
      ),
      actionsAlignment: MainAxisAlignment.center,
      actions: [
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFFF2A62C),
          ),
          onPressed: () => Navigator.pop(ctx, RenewalChoice.debt),
          child: Text(Tr.t('إضافة دين')),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: SemanticColors.of(context).ok,
          ),
          onPressed: () => Navigator.pop(ctx, RenewalChoice.paid),
          child: Text(Tr.t('واصل')),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, RenewalChoice.ignore),
          child: Text(Tr.t('تجاهل')),
        ),
      ],
    ),
  );
  return r ?? RenewalChoice.ignore;
}
