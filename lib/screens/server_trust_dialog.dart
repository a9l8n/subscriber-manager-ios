import 'package:flutter/material.dart';

import '../core/i18n.dart';
import '../services/central/central_bootstrap.dart';

/// يضمن تثبيت هوية السيرفر قبل أي إرسال: لكل عنوان HTTPS غير مثبّت تُعرض
/// بصمة SHA-256 ليطابقها المستخدم بالمعروضة على جهاز السيرفر (ملف
/// server-fingerprint.txt أو نافذة التنصيب). الرفض = لا اتصال.
Future<bool> confirmServerIdentity(
    BuildContext context, CentralBootstrap boot, List<Uri> urls) async {
  while (true) {
    final pending = await boot.pendingTrust(urls);
    if (pending == null) return true;
    if (!context.mounted) return false;
    final (url, probe) = pending;
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: Text(Tr.t('تأكيد هوية السيرفر')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(Tr.t(
                'قارن هذه البصمة بالبصمة المعروضة على جهاز السيرفر في المكتب. إن اختلفت فلا تتابع.')),
            const SizedBox(height: 10),
            Text('${url.host}:${url.hasPort ? url.port : 443}',
                textDirection: TextDirection.ltr),
            const SizedBox(height: 8),
            SelectableText(probe.fingerprint,
                textDirection: TextDirection.ltr,
                style: const TextStyle(
                    fontFamily: 'monospace', fontWeight: FontWeight.w700)),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: Text(Tr.t('لا تطابق'))),
          FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(Tr.t('تطابق، ثبّت'))),
        ],
      ),
    );
    if (ok != true) return false;
    await boot.trustServer(url, probe);
  }
}
