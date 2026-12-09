import 'package:flutter/material.dart';
import '../core/i18n.dart';

import '../services/cloud_backup_envelope.dart';
import '../services/cloud_backup_service.dart';
import 'transition_dialog.dart';

Future<String?> askBackupPassphrase(BuildContext context,
    {required bool create}) async {
  final field = TextEditingController();
  final repeated = TextEditingController();
  try {
    return await showDialogThroughTransition<String>(
      context: context,
      builder: (_) => StatefulBuilder(builder: (ctx, update) {
        final valid =
            field.text.length >= 12 && (!create || field.text == repeated.text);
        return AlertDialog(
          title: Text(
              create ? 'عبارة تشفير النسخ الاحتياطية' : 'فتح النسخة المشفرة'),
          scrollable: true,
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text(
                'احتفظ بهذه العبارة لاستخدامها على الأجهزة الأخرى. تحتاج 12 حرفاً على الأقل.'),
            TextField(
              controller: field,
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              onChanged: (_) => update(() {}),
              decoration: InputDecoration(labelText: Tr.t('عبارة التشفير')),
            ),
            if (create)
              TextField(
                controller: repeated,
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                onChanged: (_) => update(() {}),
                decoration: InputDecoration(labelText: Tr.t('تأكيد العبارة')),
              ),
          ]),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(Tr.t('إلغاء'))),
            FilledButton(
                onPressed: valid ? () => Navigator.pop(ctx, field.text) : null,
                child: Text(Tr.t('متابعة'))),
          ],
        );
      }),
    );
  } finally {
    field.dispose();
    repeated.dispose();
  }
}

Future<String?> unlockCloudBackup(BuildContext context, String json) async {
  final service = CloudBackupService.instance;
  if (!CloudBackupEnvelope.isEncrypted(json)) return service.decodeBackup(json);
  final current = await service.backupPassphrase();
  if (current != null) {
    try {
      return await service.decodeBackup(json, passphrase: current);
    } on FormatException {
      // A different device may have used another passphrase for this snapshot.
    }
  }
  if (!context.mounted) return null;
  final entered = await askBackupPassphrase(context, create: false);
  if (entered == null) return null;
  final decoded = await service.decodeBackup(json, passphrase: entered);
  if (current == null) await service.saveBackupPassphrase(entered);
  return decoded;
}
