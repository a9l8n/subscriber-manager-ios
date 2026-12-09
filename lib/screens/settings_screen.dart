import '../widgets/cloud_backup_passphrase.dart';
import 'package:url_launcher/url_launcher.dart';
import '../widgets/transition_dialog.dart';
import '../core/app_version.dart';
import 'milano/whatsapp_center_screen.dart' show adoptOfficialTemplates, restorePreviousTemplates;
import '../services/messaging/operation_delivery.dart';
import '../widgets/smart_amount_field.dart';
import '../core/i18n.dart';
import '../core/theme.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'office_identity_screen.dart';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:intl/intl.dart';

import '../services/app_state.dart';
import '../services/cloud_backup_service.dart';
import '../services/local_auth.dart';
import '../services/notification_service.dart';
import 'link_panel_screen.dart';
import 'financial_center_screen.dart';
import 'month_archive_screen.dart';
import 'prices_screen.dart';
import '../services/messaging/milano_connect.dart';
import '../services/message_templates.dart';
import '../services/desktop_drive_auth.dart';

/// رقم النسخة المعروض (يُحدَّث مع pubspec.yaml: version).

enum _ImportAction { merge, replace }


class _Sec {
  final String title;
  final IconData icon;
  final List<Widget> children;
  const _Sec(this.title, this.icon, this.children);
}

class _Grp {
  final String title;
  final IconData icon;
  final Color color;
  final List<String> prefixes;
  const _Grp(this.title, this.icon, this.color, this.prefixes);
}

typedef SettingsTool = ({String title, IconData icon, VoidCallback onTap});

class SettingsScreen extends StatefulWidget {
  final VoidCallback onLocalLogout;
  final bool messagingOnly;
  final String? initialGroup;
  final String? initialSection;
  final List<SettingsTool> tools;
  final String? initialTool;
  const SettingsScreen({
    super.key,
    required this.onLocalLogout,
    this.tools = const [],
    this.messagingOnly = false,
    this.initialGroup,
    this.initialSection,
    this.initialTool,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _busy = false;
  bool _iCloudAvailable = false;

  @override
  void initState() {
    super.initState();
    if (!widget.messagingOnly) {
      _checkICloud();
      CloudBackupService.instance.loadStatus();
    }
  }

  Future<void> _checkICloud() async {
    final available = await CloudBackupService.instance.isICloudAvailable();
    if (mounted) setState(() => _iCloudAvailable = available);
  }

  Future<void> _editDesktopClient() async {
    final savedClientId = await DesktopDriveAuth.instance.savedClientId();
    if (!mounted) return;
    final id = TextEditingController(text: savedClientId);
    final secret = TextEditingController();
    final ok = await showDialogThroughTransition<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(Tr.t('بيانات Google للويندوز')),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text(
              'من console.cloud.google.com: فعّل Google Drive API، ثم Credentials ← Create OAuth client ID ← نوع Desktop app، وانسخ المعرّف والسرّ هنا.',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: id,
              textDirection: ui.TextDirection.ltr,
              decoration: const InputDecoration(labelText: 'Client ID'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: secret,
              obscureText: true,
              textDirection: ui.TextDirection.ltr,
              decoration: const InputDecoration(labelText: 'Client secret'),
            ),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(Tr.t('إلغاء'))),
          FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(Tr.t('حفظ'))),
        ],
      ),
    );
    final idText = id.text;
    final secretText = secret.text;
    id.dispose();
    secret.dispose();
    if (ok == true && idText.trim().isNotEmpty && secretText.trim().isNotEmpty) {
      await DesktopDriveAuth.instance.saveClient(idText, secretText);
      if (mounted) _message('تم حفظ بيانات Google. فعّل النسخ التلقائي هسه');
    }
  }

  Future<void> _connectGoogleDrive() async {
    setState(() => _busy = true);
    try {
      final cloud = CloudBackupService.instance;
      final email = await cloud.connectGoogleDrive();
      await AppState.i.setSetting('cloudBackupGoogleEmail', email);
      await AppState.i.setSetting('cloudBackupGoogleDriveEnabled', true);

      if (mounted) {
        _message('تم ربط Google Drive. يمكنك رفع نسخة أو اختيار نسخة للاستعادة.');
      }
      if (mounted) setState(() {});
    } catch (error) {
      if (mounted) _message(_cloudError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setDriveAutoBackup(bool enabled) async {
    if (enabled &&
        '${AppState.i.settings['cloudBackupGoogleEmail'] ?? ''}'.isEmpty) {
      await _connectGoogleDrive();
      return;
    }
    await AppState.i.setSetting('cloudBackupGoogleDriveEnabled', enabled);
  }

  Future<void> _setICloudAutoBackup(bool enabled) async {
    if (enabled && !_iCloudAvailable) {
      _message('iCloud غير متاح؛ تحقق من تسجيل Apple ID وتمكين iCloud Drive');
      return;
    }
    await AppState.i.setSetting('cloudBackupICloudEnabled', enabled);
  }

  Future<void> _uploadCloudNow() async {
    setState(() => _busy = true);
    try {
      final cloud = CloudBackupService.instance;
      if (await cloud.backupPassphrase() == null) {
        if (!mounted) return;
        final phrase = await askBackupPassphrase(context, create: true);
        if (phrase == null) return;
        await cloud.saveBackupPassphrase(phrase);
      }
      await AppState.i.loadLocal();
      await CloudBackupService.instance.uploadNow(
        json: const JsonEncoder.withIndent('  ')
            .convert(AppState.i.exportBackup()),
        googleDriveEnabled:
            AppState.i.settings['cloudBackupGoogleDriveEnabled'] == true,
        iCloudEnabled: AppState.i.settings['cloudBackupICloudEnabled'] == true,
        allowGooglePrompt: true,
      );
      if (mounted) _message('تم رفع النسخة الاحتياطية');
    } catch (error) {
      if (mounted) _message(_cloudError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _cloudError(Object error) => error is FormatException
      ? error.message
      : 'ما نجح إكمال النسخ السحابي؛ بقيت بياناتك محفوظة محلياً';

  Future<void> _exportBackup() async {
    setState(() => _busy = true);
    try {
      await AppState.i.loadLocal();
      final data =
          const JsonEncoder.withIndent('  ').convert(AppState.i.exportBackup());
      final date = DateTime.now()
          .toIso8601String()
          .substring(0, 16)
          .replaceAll(':', '-');
      final saved = await FilePicker.saveFile(
        fileName: 'إدارة-المشتركين-$date.json',
        bytes: Uint8List.fromList(utf8.encode(data)),
        type: FileType.custom,
        allowedExtensions: const ['json'],
        dialogTitle: 'حفظ النسخة الاحتياطية',
      );
      if (!mounted) return;
      _message(
        saved == null
            ? 'أُلغي حفظ النسخة'
            : 'تم حفظ النسخة الاحتياطية؛ اختر iCloud Drive أو Google Drive من نافذة الملفات',
      );
    } catch (e) {
      if (mounted) _message(Tr.p('ما نجح حفظ النسخة: {0}', [e]));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importBackup() async {
    setState(() => _busy = true);
    try {
      final picked = await FilePicker.pickFiles(
        dialogTitle: 'اختر نسخة التطبيق السابق',
        type: FileType.custom,
        allowedExtensions: const ['json'],
        withData: true,
      );
      if (picked == null || picked.files.isEmpty) return;
      final bytes = picked.files.single.bytes;
      if (bytes == null) {
        throw const FormatException('ما نجح قراءة ملف النسخة الاحتياطية المحدد');
      }
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map) {
        throw const FormatException('محتوى الملف ليس نسخة احتياطية صالحة');
      }
      final backup = Map<String, dynamic>.from(decoded);
      if (backup['version'] != 1 ||
          backup['customers'] is! List ||
          backup['transactions'] is! List) {
        throw const FormatException(
          'صيغة النسخة غير متوافقة مع التطبيق السابق',
        );
      }
      if (!mounted) return;
      final customers = (backup['customers'] as List).length;
      final transactions = (backup['transactions'] as List).length;
      final choice = await showDialog<_ImportAction>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(Tr.t('استعادة نسخة التطبيق السابق')),
          content: Text(
            Tr.p('النسخة تحتوي على {0} مشترك و{1} حركة. ', [customers, transactions]) +
            Tr.t('اختر دمجها مع البيانات الحالية أو استبدالها. عند الاستبدال تُحفظ نسخة رجوع محلية أولاً.'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(Tr.t('إلغاء')),
            ),
            OutlinedButton(
              onPressed: () =>
                  Navigator.pop(dialogContext, _ImportAction.merge),
              child: Text(Tr.t('دمج')),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.pop(dialogContext, _ImportAction.replace),
              child: Text(Tr.t('استبدال')),
            ),
          ],
        ),
      );
      if (choice == null) return;
      await AppState.i.importBackup(
        backup,
        merge: choice == _ImportAction.merge,
      );
      if (mounted) {
        _message(
          choice == _ImportAction.merge
              ? 'تم دمج نسخة التطبيق السابق مع البيانات الحالية'
              : 'تمت الاستعادة وحُفظت نسخة رجوع محلية',
        );
      }
    } on FormatException catch (e) {
      if (mounted) _message(e.message);
    } catch (e) {
      if (mounted) _message(Tr.p('ما نجحت استعادة النسخة: {0}', [e]));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// يعرض آخر 7 نسخ يومية على Drive ويستعيد المختارة.
  Future<void> _pickSnapshot() async {
    setState(() => _busy = true);
    List<({String id, String name, DateTime time, int size})> list;
    try {
      list = await CloudBackupService.instance.listDriveSnapshots();
    } catch (e) {
      if (mounted) _message(Tr.p('ما نجح جلب النسخ: {0}', [e]));
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    if (list.isEmpty) {
      _message('ماكو نسخ يومية بعد؛ تظهر بعد أول رفع ناجح إلى Drive');
      return;
    }
    final id = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(Tr.t('النسخ اليومية (آخر 7)'),
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
            ),
            for (var i = 0; i < list.length; i++)
              ListTile(
                leading: const Icon(Icons.history_rounded),
                title: Text(
                    DateFormat('yyyy/MM/dd · h:mm a', 'en').format(list[i].time)),
                subtitle: Text('${(list[i].size / 1024).toStringAsFixed(0)} KB'),
                trailing: i == 0
                    ? Chip(
                        label: Text(Tr.t('الأحدث')),
                        visualDensity: VisualDensity.compact)
                    : Text(Tr.t('استعادة')),
                onTap: () => Navigator.pop(sheet, list[i].id),
              ),
          ],
        ),
      ),
    );
    if (id != null) await _restoreFromDrive(snapshotId: id);
  }

  Future<void> _restoreFromDrive({String? snapshotId}) async {
    setState(() => _busy = true);
    try {
      final json = snapshotId != null
          ? await CloudBackupService.instance.downloadDriveSnapshot(snapshotId)
          : await CloudBackupService.instance
              .downloadGoogleDriveBackup(allowPrompt: true);
      if (json == null) {
        if (mounted) _message('ماكو نسخة في Google Drive');
        return;
      }
      if (!mounted) return;
      final plain = await unlockCloudBackup(context, json);
      if (plain == null) return;
      final decoded = jsonDecode(plain);
      if (decoded is! Map ||
          decoded['customers'] is! List ||
          decoded['transactions'] is! List) {
        throw const FormatException('النسخة الموجودة في Drive غير صالحة');
      }
      final backup = Map<String, dynamic>.from(decoded);
      if (!mounted) return;
      final choice = await showDialog<_ImportAction>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(Tr.t('استعادة من Google Drive')),
          content: Text(
            Tr.p('النسخة تحتوي على {0} مشترك و{1} حركة. ', [(backup['customers'] as List).length, (backup['transactions'] as List).length]) +
            Tr.t('دمج أو استبدال؟ عند الاستبدال تُحفظ نسخة رجوع محلية أولاً.'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(Tr.t('إلغاء')),
            ),
            OutlinedButton(
              onPressed: () =>
                  Navigator.pop(dialogContext, _ImportAction.merge),
              child: Text(Tr.t('دمج')),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.pop(dialogContext, _ImportAction.replace),
              child: Text(Tr.t('استبدال')),
            ),
          ],
        ),
      );
      if (choice == null) return;
      await AppState.i.importBackup(backup, merge: choice == _ImportAction.merge);
      if (mounted) _message('تمت الاستعادة من Google Drive');
    } on FormatException catch (e) {
      if (mounted) _message(e.message);
    } catch (e) {
      if (mounted) _message(Tr.p('ما نجحت الاستعادة من Drive: {0}', [e]));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _message(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _disconnectPortal() async {
    await AppState.i.logout();
    if (!mounted) return;
    _message('تم فصل حساب البوابة، وبقي دخول التطبيق وبياناته المحلية محفوظة');
  }

  Widget _themePicker(Map<String, dynamic> settings) {
    final cur = AppTheme.paletteById(settings['themeName']);
    final accent = settings['themeAccent'];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(Tr.t('الثيم'),
              style: TextStyle(fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final dark in AppTheme.palettes)
                Builder(builder: (_) {
                  final p = settings['themeMode'] == 'dark'
                      ? dark
                      : AppTheme.lightPaletteById(dark.id);
                  return GestureDetector(
                  onTap: () => _toggle('themeName', p.id),
                  child: Container(
                    width: 74,
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: p.bg,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                          color: p.id == cur.id
                              ? Theme.of(context).colorScheme.primary
                              : p.outline,
                          width: p.id == cur.id ? 2.5 : 1),
                    ),
                    child: Column(children: [
                      Container(
                        height: 28,
                        decoration: BoxDecoration(
                            color: p.surface,
                            borderRadius: BorderRadius.circular(8)),
                      ),
                      const SizedBox(height: 5),
                      Container(
                        height: 6,
                        decoration: BoxDecoration(
                            color: p.primary,
                            borderRadius: BorderRadius.circular(3)),
                      ),
                      const SizedBox(height: 5),
                      Text(p.name,
                          maxLines: 1,
                          style: TextStyle(color: p.text, fontSize: 10.5)),
                    ]),
                  ),
                  );
                }),
            ],
          ),
          const SizedBox(height: 14),
          Text(Tr.t('اللون الرئيسي (الأزرار والتمييز)'),
              style: TextStyle(fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              GestureDetector(
                onTap: () => _toggle('themeAccent', null),
                child: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                        color: accent == null
                            ? Theme.of(context).colorScheme.primary
                            : Colors.grey,
                        width: accent == null ? 2.5 : 1),
                  ),
                  child: const Icon(Icons.auto_awesome_rounded, size: 18),
                ),
              ),
              for (final c in AppTheme.accents)
                GestureDetector(
                  onTap: () => _toggle('themeAccent', c),
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: Color(c),
                      shape: BoxShape.circle,
                      border: Border.all(
                          color: accent == c ? Colors.white : Colors.white24,
                          width: accent == c ? 3 : 1.5),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          const Text(
              'الثيم يخص الوضع الداكن، واللون الرئيسي يعمل بالوضعين. ألوان الحالة ثابتة.',
              style: TextStyle(fontSize: 11.5, color: Colors.grey)),
        ],
      ),
    );
  }

  Future<void> _toggle(String key, Object? value) =>
      AppState.i.setSetting(key, value);

  Future<void> _editTextSetting(
    BuildContext context, {
    required String key,
    required String title,
    String initial = '',
    TextInputType keyboardType = TextInputType.text,
  }) async {
    final controller = TextEditingController(
      text: '${AppState.i.settings[key] ?? initial}',
    );
    final value = await showDialogThroughTransition<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          keyboardType: keyboardType,
          textAlign: TextAlign.right,
          maxLines: keyboardType == TextInputType.multiline ? 5 : 1,
          decoration: InputDecoration(labelText: title),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(Tr.t('إلغاء')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: Text(Tr.t('حفظ')),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value != null && mounted) await _toggle(key, value.trim());
  }

  static const _defaultKey = '__default__';

  Future<void> _editPrice(BuildContext context, String plan) async {
    final saved = AppState.i.settings['prices'];
    final prices =
        saved is Map ? Map<String, dynamic>.from(saved) : <String, dynamic>{};
    final isDefault = plan == _defaultKey;
    final controller = SmartAmountController(
      dinars: AppState.i.planPrice(isDefault ? '' : plan),
    );
    final value = await showSmartAmountDialog<double>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(isDefault ? 'السعر الافتراضي لكل الباقات' : Tr.p('سعر {0}', [plan])),
        content: SmartAmountField(
          controller: controller,
          textAlign: TextAlign.right,
          decoration: InputDecoration(
            labelText: Tr.t('السعر بالدينار العراقي'),
            suffixText: 'د.ع',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(Tr.t('إلغاء')),
          ),
          FilledButton(
            onPressed: () {
              final amount = controller.amount;
              if (amount != null && amount >= 0) {
                Navigator.pop(dialogContext, amount);
              }
            },
            child: Text(Tr.t('حفظ')),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value != null) {
      if (isDefault) {
        await _toggle('defaultPlanPrice', value);
      } else {
        prices[plan] = value;
        await _toggle('prices', prices);
      }
    }
  }

  String _planName(Map<String, dynamic> item) {
    final bundle = item['bundle'];
    if (bundle is Map) {
      return '${bundle['displayValue'] ?? bundle['name'] ?? ''}'.trim();
    }
    return '${bundle ?? item['subscriptionName'] ?? item['package'] ?? ''}'
        .trim();
  }

  List<int> _navOrder(Object? saved) {
    const fallback = [0, 1, 2, 3];
    if (saved is! List) return fallback;
    // قيم قديمة بخمس عناصر: يُحذف الفهرس 4 (المزيد سابقاً) ويبقى الترتيب المحفوظ للباقي.
    final order = saved
        .whereType<num>()
        .map((item) => item.toInt())
        .where((item) => item != 4)
        .toList();
    if (order.length != 4 ||
        order.toSet().length != 4 ||
        order.any((item) => item < 0 || item > 3) ||
        order[0] != 0 ||
        order[1] != 1) {
      return fallback;
    }
    return order;
  }

  Future<void> _moveNavItem(List<int> order, int position, int delta) async {
    final target = position + delta;
    if (position < 2 || target < 2 || target >= order.length) return;
    final updated = List<int>.from(order);
    final item = updated.removeAt(position);
    updated.insert(target, item);
    await _toggle('bottomNavOrder', updated);
  }

  Widget _settingEditor(
    BuildContext context, {
    required String title,
    required String keyName,
    required String value,
    required IconData icon,
  }) =>
      ListTile(
        leading: Icon(icon),
        title: Text(title, textAlign: TextAlign.right),
        subtitle: Text(value.isEmpty ? 'غير محدد' : value,
            textAlign: TextAlign.right),
        trailing: const Icon(Icons.edit_outlined),
        onTap: () => _editTextSetting(
          context,
          key: keyName,
          title: title,
        ),
      );

  Future<void> _editMessageTemplate(
    BuildContext context,
    Map<String, dynamic> settings,
    String key,
    String title,
    String defaultText,
  ) async {
    final saved = settings['messageTemplates'];
    final templates =
        saved is Map ? Map<String, dynamic>.from(saved) : <String, dynamic>{};
    final controller = TextEditingController(
      text: MessageTemplates.textFor(key, settings),
    );
    final result = await showDialogThroughTransition<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(Tr.p('نص رسالة {0}', [title])),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: controller,
                  minLines: 5,
                  maxLines: 9,
                  textAlign: TextAlign.right,
                  decoration: InputDecoration(
                    labelText: Tr.t('نص الرسالة'),
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                Text(Tr.t('المعاينة (مشترك تجريبي)'),
                    textAlign: TextAlign.right,
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                const SizedBox(height: 4),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: controller,
                  builder: (context, v, _) => Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(MessageTemplates.preview(key, v.text),
                        textAlign: TextAlign.right,
                        style: const TextStyle(fontSize: 12.5)),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  MessageTemplates.help(key),
                  textAlign: TextAlign.right,
                  style: const TextStyle(fontSize: 12),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => controller.text = defaultText,
            child: Text(Tr.t('الافتراضي')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(Tr.t('إلغاء')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: Text(Tr.t('حفظ')),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result != null && mounted) {
      templates[key] = result;
      await _toggle('messageTemplates', templates);
    }
  }

  List<String> _plans() => <String>{
        ...AppState.i.subs.map(_planName),
        ...AppState.i.customers.map((customer) =>
            '${customer['subscriptionName'] ?? customer['package'] ?? ''}'
                .trim()),
      }.where((name) => name.isNotEmpty).toList()
        ..sort();

  List<_Sec> _allSections(Map<String, dynamic> settings, List<String> plans) =>
      [
              _sec('إعدادات الاشتراك', Icons.calendar_month_outlined, [
                _choiceTile(
                  title: Tr.t('نظام 30 يوم ثابت'),
                  subtitle: Tr.t('تُحسب المدة من تاريخ تفعيل الاشتراك'),
                  value: settings['subscriptionPeriod'] != 'calendarMonth',
                  onChanged: (value) => _toggle(
                    'subscriptionPeriod',
                    value ? 'fixed30Days' : 'calendarMonth',
                  ),
                ),
                _choiceTile(
                  title: Tr.t('نظام الشهر'),
                  subtitle: Tr.t('تُحسب النهاية حسب أيام الشهر'),
                  value: settings['subscriptionPeriod'] == 'calendarMonth',
                  onChanged: (value) => _toggle(
                    'subscriptionPeriod',
                    value ? 'calendarMonth' : 'fixed30Days',
                  ),
                ),
              ]),
              _sec('إعدادات العرض', Icons.visibility_outlined, [
                _themePicker(settings),
                ListTile(
                  leading: const Icon(Icons.savings_outlined),
                  title: Text(Tr.t('راجع الشركة عن كل مشترك مفعّل')),
                  subtitle: Text(Tr.p('{0} د.ع', [NumberFormat('#,##0', 'en').format(AppState.i.rebatePerActivation)])),
                  trailing: const Icon(Icons.edit_outlined),
                  onTap: () async {
                    final controller = SmartAmountController(dinars: AppState.i.rebatePerActivation);
                    final amount = await showSmartAmountDialog<double>(context: context, builder: (ctx) => AlertDialog(
                      title: Text(Tr.t('راجع الشركة عن كل مشترك مفعّل')),
                      content: SmartAmountField(controller: controller),
                      actions: [FilledButton(onPressed: () {
                        if (controller.amount case final double amount) Navigator.pop(ctx, amount);
                      }, child: Text(Tr.t('حفظ')))],
                    ));
                    controller.dispose();
                    if (amount != null) await _toggle('rebatePerActivationIqd', amount);
                  },
                ),
                _switchTile(
                  'الوضع الداكن',
                  'بدّل المظهر من داخل التطبيق واحفظ اختيارك على هذا الجهاز',
                  'themeMode',
                  settings['themeMode'] == 'dark',
                  onChanged: (enabled) =>
                      _toggle('themeMode', enabled ? 'dark' : 'light'),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                  child: Row(children: [
                    Expanded(
                        child: Text(Tr.t('اللغة'),
                            style:
                                const TextStyle(fontWeight: FontWeight.w800))),
                    SegmentedButton<String>(
                      segments: [
                        ButtonSegment(value: 'ar', label: Text(Tr.t('العربية'))),
                        ButtonSegment(value: 'en', label: Text('English')),
                      ],
                      selected: {settings['language'] == 'en' ? 'en' : 'ar'},
                      onSelectionChanged: (v) => _toggle('language', v.first),
                    ),
                  ]),
                ),
                _switchTile(
                  'رقم على أيقونة التطبيق',
                  'يظهر عدد المنتهين ومن ينتهي خلال يوم والتفعيلات الخارجية بانتظار المراجعة',
                  'appBadge',
                  settings['appBadge'] != false,
                  onChanged: (v) async {
                    await _toggle('appBadge', v);
                    await AppState.i.refreshBadge();
                  },
                ),
                _switchTile(
                  'إظهار الدين في البطاقات',
                  'عرض الدين المحلي المسجل للمشترك',
                  'showDebtOnCards',
                  settings['showDebtOnCards'] != false,
                ),
                _switchTile(
                  'إظهار التاريخ والوقت',
                  'عرض وقت التفعيل في تفاصيل المشترك',
                  'showDateTime',
                  settings['showDateTime'] != false,
                ),
                _switchTile(
                  'إظهار شارة تذكير الدين',
                  'إظهار تمييز المشترك الذي عليه دين',
                  'showDebtReminderBadge',
                  settings['showDebtReminderBadge'] != false,
                ),
              ]),
              _sec('تخصيص الشريط السفلي', Icons.view_week_outlined, [
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Text(
                    'الرئيسية والمشتركون ثابتان. يمكنك ترتيب المالية والشبكة من الأزرار التالية. زر الإضافة بالوسط ثابت.',
                    textAlign: TextAlign.right,
                  ),
                ),
                for (final item in const [
                  ('الرئيسية ثابتة', Icons.home_outlined),
                  ('المشتركون ثابت', Icons.people_outline_rounded),
                ])
                  ListTile(
                    leading: Icon(item.$2),
                    title: Text(item.$1, textAlign: TextAlign.right),
                    trailing: const Icon(Icons.lock_outline_rounded, size: 18),
                  ),
                for (var position = 2;
                    position < _navOrder(settings['bottomNavOrder']).length;
                    position++)
                  Builder(builder: (context) {
                    final order = _navOrder(settings['bottomNavOrder']);
                    const labels = [
                      'الرئيسية',
                      'المشتركون',
                      'المالية',
                      'الشبكة',
                    ];
                    const icons = [
                      Icons.home_outlined,
                      Icons.people_outline_rounded,
                      Icons.account_balance_wallet_outlined,
                      Icons.network_check_rounded,
                    ];
                    final itemIndex = order[position];
                    return ListTile(
                      leading: Icon(icons[itemIndex]),
                      title:
                          Text(labels[itemIndex], textAlign: TextAlign.right),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: Tr.t('تحريك إلى اليمين'),
                            onPressed: position > 2
                                ? () => _moveNavItem(order, position, -1)
                                : null,
                            icon: const Icon(Icons.arrow_upward_rounded),
                          ),
                          IconButton(
                            tooltip: Tr.t('تحريك إلى اليسار'),
                            onPressed: position < order.length - 1
                                ? () => _moveNavItem(order, position, 1)
                                : null,
                            icon: const Icon(Icons.arrow_downward_rounded),
                          ),
                        ],
                      ),
                    );
                  }),
              ]),
              _sec('الأسعار', Icons.price_change_outlined, [
                ListTile(
                  leading: const Icon(Icons.chevron_left),
                  title: Text(Tr.t('تعديل الأسعار'),
                      textAlign: TextAlign.right),
                  subtitle: const Text(
                      'اللوحات والباقات: سعر البيع والتكلفة والربح',
                      textAlign: TextAlign.right),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const PricesScreen()),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.sell_outlined),
                  title: Text(Tr.t('السعر الافتراضي لكل الباقات'),
                      textAlign: TextAlign.right),
                  subtitle: Text(
                    Tr.p('{0} د.ع — يُستخدم لأي باقة ما إلها سعر خاص', [NumberFormat('#,##0', 'en').format(AppState.i.planPrice(''))]),
                    textAlign: TextAlign.right,
                  ),
                  trailing: const Icon(Icons.edit_outlined),
                  onTap: () => _editPrice(context, _defaultKey),
                ),
              ]),
              _sec('بيانات المكتب (تدخل الرسائل تلقائياً)',
                  Icons.business_outlined, [
                _settingEditor(
                  context,
                  title: Tr.t('اسم المكتب  {officeName}'),
                  keyName: 'officeName',
                  value: '${settings['officeName'] ?? ''}',
                  icon: Icons.business_outlined,
                ),
                _settingEditor(
                  context,
                  title: Tr.t('رقم المكتب  {officePhone}'),
                  keyName: 'officePhone',
                  value: '${settings['officePhone'] ?? ''}',
                  icon: Icons.phone_outlined,
                ),
                _settingEditor(
                  context,
                  title: Tr.t('وقت فتح المكتب  {officeOpen}'),
                  keyName: 'officeOpen',
                  value: '${settings['officeOpen'] ?? ''}',
                  icon: Icons.lock_open_outlined,
                ),
                _settingEditor(
                  context,
                  title: Tr.t('وقت إغلاق المكتب  {officeClose}'),
                  keyName: 'officeClose',
                  value: '${settings['officeClose'] ?? ''}',
                  icon: Icons.lock_clock_outlined,
                ),
                _settingEditor(
                  context,
                  title: Tr.t('الموقع / العنوان  {officeAddress}'),
                  keyName: 'officeAddress',
                  value: '${settings['officeAddress'] ?? ''}',
                  icon: Icons.location_on_outlined,
                ),
                _settingEditor(
                  context,
                  title: Tr.t('رابط الموقع على الخريطة  {officeLocation}'),
                  keyName: 'officeLocation',
                  value: '${settings['officeLocation'] ?? ''}',
                  icon: Icons.map_outlined,
                ),
                _settingEditor(
                  context,
                  title: Tr.t('واتساب المكتب  {officeWhatsapp}'),
                  keyName: 'officeWhatsapp',
                  value: '${settings['officeWhatsapp'] ?? ''}',
                  icon: Icons.chat_outlined,
                ),
                _settingEditor(
                  context,
                  title: Tr.t('أيام العمل  {officeDays}'),
                  keyName: 'officeDays',
                  value: '${settings['officeDays'] ?? ''}',
                  icon: Icons.calendar_month_outlined,
                ),
                _settingEditor(
                  context,
                  title: Tr.t('العطل  {officeHolidays}'),
                  keyName: 'officeHolidays',
                  value: '${settings['officeHolidays'] ?? ''}',
                  icon: Icons.event_busy_outlined,
                ),
                _settingEditor(
                  context,
                  title: Tr.t('عبارة أسفل الوصل  {receiptFooter}'),
                  keyName: 'receiptFooter',
                  value: '${settings['receiptFooter'] ?? ''}',
                  icon: Icons.short_text_rounded,
                ),
                ListTile(
                  leading: const Icon(Icons.receipt_long_outlined),
                  title: Text(Tr.t('هوية الوصولات: الشعار والإظهار والمعاينة')),
                  trailing: const Icon(Icons.chevron_left),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const OfficeIdentityScreen())),
                ),
              ]),
              // بعد اعتماد المركزي: الإرسال من السيرفر فقط، فلا خيارات إرسال يدوي على الموبايل.
              if (!AppState.i.centralMode || Platform.isWindows)
              _sec('إرسال إشعارات واتساب تلقائياً', Icons.chat_outlined, [
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Text(
                    'الإرسال اليدوي يفتح محادثة واتساب بالنص الجاهز؛ لا يرسل التطبيق رسائل جماعية بالخلفية.',
                    textAlign: TextAlign.right,
                  ),
                ),
                RadioListTile<String>(
                  value: 'manual',
                  groupValue: settings['whatsappMode'] ?? 'manual',
                  onChanged: (value) async {
                    await _toggle('mobileManualMessaging', null);
                    await _toggle('whatsappMode', value);
                  },
                  title: Text(Tr.t('يدوي — فتح واتساب للإرسال')),
                  subtitle: Text(Tr.t('تراجع الرسالة وتضغط إرسال بنفسك')),
                ),
                RadioListTile<String>(
                  value: 'off',
                  groupValue: settings['whatsappMode'] ?? 'manual',
                  onChanged: (value) async {
                    await _toggle('mobileManualMessaging', null);
                    await _toggle('whatsappMode', value);
                  },
                  title: Text(Tr.t('إيقاف إشعارات واتساب')),
                ),
                _switchTile(
                  'الإرسال اليدوي من الموبايل',
                  'فتح تطبيق الواتساب بعد تسجيل العمليات لإرسال الرسائل يدوياً من الهاتف',
                  'mobileManualMessaging',
                  opensPhoneForOperation(settings),
                ),
                ListTile(
                  title: Text(Tr.t('طريقة إرسال رسائل العمليات')),
                  subtitle: Text(switch (operationDelivery(settings)) {
                    OperationDelivery.gateway => 'إرسال عبر MILANO Connect',
                    OperationDelivery.off => 'متوقفة وفق الإعداد المحفوظ',
                    _ => 'إرسال يدوي من الهاتف',
                  }),
                ),
                const Divider(),
                _switchTile(
                  'إخفاء الوقت في رسائل الواتساب',
                  'يظهر التاريخ بس بلا الوقت',
                  'hideTimeInWhatsApp',
                  settings['hideTimeInWhatsApp'] == true,
                ),
                _switchTile(
                  'إخفاء الساعات في رسائل الواتساب',
                  'يظهر عدد الأيام بس بلا الساعات والدقائق',
                  'hideHoursInWhatsApp',
                  settings['hideHoursInWhatsApp'] == true,
                ),
                Padding(
                  padding: EdgeInsets.fromLTRB(16, 10, 16, 2),
                  child: Text(Tr.t('الأحداث التي تفتح واتساب بالرسالة جاهزة'),
                      textAlign: TextAlign.right,
                      style: TextStyle(fontWeight: FontWeight.w800)),
                ),
                Padding(
                  padding: EdgeInsets.fromLTRB(16, 10, 16, 2),
                  child: Text(Tr.t('إشعارات التطبيق'),
                      textAlign: TextAlign.right,
                      style: TextStyle(fontWeight: FontWeight.w800)),
                ),
                _switchTile(
                  'تنبيه قبل انتهاء الاشتراك',
                  'إشعار على الجهاز قبل يوم من انتهاء كل اشتراك الساعة 9 صباحاً',
                  'notifyExpiry',
                  settings['notifyExpiry'] != false,
                  onChanged: (enabled) async {
                    await _toggle('notifyExpiry', enabled);
                    if (enabled) {
                      await NotificationService.i.requestPermission();
                      await AppState.i.refresh();
                    } else {
                      await NotificationService.i.cancelAll();
                    }
                  },
                ),
                _switchTile(
                  'عند إضافة دين',
                  'يفتح واتساب بعد تسجيل الدين',
                  'notifyOnDebt',
                  settings['notifyOnDebt'] != false,
                ),
                _switchTile(
                  'عند تسديد الدين',
                  'يفتح واتساب بعد التسديد (يبقى خيار الإرسال داخل نافذة التسديد)',
                  'notifyOnPayment',
                  settings['notifyOnPayment'] != false,
                ),
                _switchTile(
                  'عند تجديد أو تمديد الاشتراك',
                  'يفتح واتساب بعد نجاح التجديد',
                  'notifyOnRenewal',
                  settings['notifyOnRenewal'] != false,
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.verified_outlined),
                  title: Text(Tr.t('اعتماد القوالب الرسمية'), textAlign: TextAlign.right),
                  subtitle: const Text(
                      'يطبّق القوالب الرسمية على كل الرسائل بعد حفظ نسخة من قوالبك (تكدر ترجعها)',
                      textAlign: TextAlign.right,
                      style: TextStyle(fontSize: 11)),
                  onTap: () => adoptOfficialTemplates(context, MilanoConnect.i),
                ),
                if (MessageTemplates.backups().isNotEmpty)
                  ListTile(
                    leading: const Icon(Icons.restore_rounded),
                    title: Text(Tr.t('استعادة القوالب السابقة'), textAlign: TextAlign.right),
                    onTap: () => restorePreviousTemplates(context, MilanoConnect.i),
                  ),
                for (final template in MessageTemplates.all)
                  ListTile(
                    title: Text(template.$2, textAlign: TextAlign.right),
                    subtitle: Text(template.$3,
                        textAlign: TextAlign.right,
                        style: const TextStyle(fontSize: 11)),
                    leading: const Icon(Icons.edit_note_rounded),
                    trailing: const Icon(Icons.chevron_left_rounded),
                    onTap: () => _editMessageTemplate(
                      context,
                      settings,
                      template.$1,
                      template.$2,
                      MessageTemplates.defaults[template.$1] ?? '',
                    ),
                  ),
              ]),
              _sec('إعدادات النانو', Icons.router_outlined, [
                _switchTile(
                  'إظهار معلومات الإشارة المتوفرة',
                  'يعرض قدرة الإشارة والحالة التي توفرها البوابة في تفاصيل المشترك',
                  'showNanoSignal',
                  settings['showNanoSignal'] != false,
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 4, 16, 12),
                  child: Text(
                    'ربط أجهزة Nano مباشر يحتاج توثيق واجهة الجهاز قبل تفعيل بيانات الدخول.',
                    textAlign: TextAlign.right,
                  ),
                ),
              ]),
              _sec('التنبيهات', Icons.notifications_active_outlined, [
                _switchTile(
                  'تذكير قرب انتهاء الاشتراك',
                  'تفضيل محفوظ محلياً على هذا الجهاز',
                  'notifyExpiringSoon',
                  settings['notifyExpiringSoon'] != false,
                ),
                _switchTile(
                  'تنبيه عطل الفات',
                  'إشعار إذا انقطع عدة مشتركين على نفس الفات بنفس الوقت (يعمل والتطبيق مفتوح أو بالخلفية القريبة)',
                  'fatAlertEnabled',
                  settings['fatAlertEnabled'] != false,
                  onChanged: (v) async {
                    await _toggle('fatAlertEnabled', v);
                    if (v) await NotificationService.i.requestPermission();
                  },
                ),
                ListTile(
                  title: Text(Tr.t('عدد المنقطعين لإطلاق التنبيه')),
                  subtitle: Text(Tr.t('منقطعين مع بعض على نفس الفات')),
                  trailing: DropdownButton<int>(
                    value: ((settings['fatAlertThreshold'] is num
                                ? (settings['fatAlertThreshold'] as num).toInt()
                                : 3)
                            .clamp(2, 10)),
                    items: [
                      for (var n = 2; n <= 10; n++)
                        DropdownMenuItem(value: n, child: Text('$n')),
                    ],
                    onChanged: (n) async {
                      if (n == null) return;
                      await AppState.i.setSetting('fatAlertThreshold', n);
                    },
                  ),
                ),
                _switchTile(
                  'تذكير الديون المسجلة',
                  'تفضيل محفوظ محلياً على هذا الجهاز',
                  'notifyDailyDebt',
                  settings['notifyDailyDebt'] == true,
                ),
              ]),
              _sec('إقفال الحساب والأرشيف', Icons.event_available_rounded, [
                ListTile(
                  leading: const Icon(Icons.lock_clock_rounded),
                  title: Text(Tr.t('إقفال الحساب (نهاية الدورة)')),
                  subtitle: const Text(
                      'يحفظ ملخص الشهر وحساب المالك، ويبقى المدينون بالأرشيف'),
                  onTap: () => showCloseMonthDialog(context),
                ),
                ListTile(
                  leading: const Icon(Icons.inventory_2_rounded),
                  title: Text(Tr.t('أرشيف الشهور')),
                  subtitle: Text(
                      Tr.p('الشهور المقفولة: {0}', [AppState.i.closedPeriods.length])),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => const MonthArchiveScreen()),
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.fact_check_rounded),
                  title: Text(Tr.t('مركز العمليات المالية')),
                  subtitle: Text(
                      Tr.p('تحتاج مراجعة: {0} · معلّقة: {1}', [AppState.i.reviewIntentCount, AppState.i.pendingDebtIntentCount - AppState.i.reviewIntentCount])),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => const FinancialCenterScreen()),
                  ),
                ),
              ]),
              _sec('الأمان', Icons.lock_outline_rounded, [
                SwitchListTile(
                  secondary: Icon(Icons.face_rounded),
                  title: Text(Tr.t('قفل التطبيق ببصمة الوجه')),
                  subtitle: Text(
                    'يطلب بصمة الوجه عند فتح التطبيق وبعد غيابه عن المدة المحددة. إن فشلت تستخدم رمز قفل الجوال.',
                  ),
                  value: AppState.i.settings['faceIdLock'] == true,
                  onChanged: (v) async {
                    final messenger = ScaffoldMessenger.of(context);
                    if (v) {
                      final auth = LocalAuthService.instance;
                      if (!await auth.biometricAvailable()) {
                        messenger.showSnackBar(SnackBar(
                            content: Text(Tr.t('الجهاز لا يدعم بصمة الوجه أو القفل'))));
                        return;
                      }
                      if (!await auth.verifyBiometric()) {
                        messenger.showSnackBar(SnackBar(
                            content: Text(Tr.t('ما اشتغل القفل: فشلت المصادقة'))));
                        return;
                      }
                    }
                    await AppState.i.setSetting('faceIdLock', v);
                  },
                ),
                if (AppState.i.settings['faceIdLock'] == true)
                  ListTile(
                    leading: Icon(Icons.timer_outlined),
                    title: Text(Tr.t('اطلب البصمة بعد غياب')),
                    trailing: DropdownButton<int>(
                      value: ((AppState.i.settings['faceIdLockMinutes']
                                  as num?)
                              ?.toInt()) ??
                          2,
                      items: [
                        DropdownMenuItem(value: 1, child: Text(Tr.t('دقيقة'))),
                        DropdownMenuItem(value: 2, child: Text(Tr.t('دقيقتين'))),
                        DropdownMenuItem(value: 5, child: Text(Tr.t('5 دقائق'))),
                        DropdownMenuItem(value: 10, child: Text(Tr.t('10 دقائق'))),
                      ],
                      onChanged: (m) => AppState.i
                          .setSetting('faceIdLockMinutes', m ?? 2),
                    ),
                  ),
              ]),
              _sec('النسخ والاستعادة', Icons.backup_outlined, [
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 2, 16, 12),
                  child: Text(
                    'تبقى قاعدة البيانات محفوظة محلياً على الجهاز. عند تفعيل النسخ التلقائي تُرفع نسخة JSON بعد حفظ التغييرات إلى Google Drive أو iCloud Drive. لا تتضمن النسخة كلمات المرور أو رموز الدخول.',
                  ),
                ),
                if (defaultTargetPlatform == TargetPlatform.windows)
                  ListTile(
                    leading: const Icon(Icons.vpn_key_outlined),
                    title: Text(Tr.t('بيانات Google للويندوز')),
                    subtitle: const Text(
                        'معرّف عميل Desktop app من Google Cloud (مرة واحدة)'),
                    onTap: _editDesktopClient,
                  ),
                SwitchListTile(
                  secondary: const Icon(Icons.cloud_upload_outlined),
                  title: Text(Tr.t('نسخ تلقائي إلى Google Drive')),
                  subtitle: Text(
                    '${AppState.i.settings['cloudBackupGoogleEmail'] ?? 'اربط حساب Google أولاً'}',
                    textDirection: ui.TextDirection.ltr,
                    textAlign: TextAlign.right,
                  ),
                  value: AppState.i.settings['cloudBackupGoogleDriveEnabled'] ==
                      true,
                  onChanged: _busy ? null : _setDriveAutoBackup,
                ),
                if ('${AppState.i.settings['cloudBackupGoogleEmail'] ?? ''}'
                    .isNotEmpty)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(
                      start: 12,
                      end: 12,
                      bottom: 6,
                    ),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        onPressed: _busy
                            ? null
                            : () async {
                                setState(() => _busy = true);
                                try {
                                  await CloudBackupService.instance
                                      .disconnectGoogleDrive();
                                  await AppState.i.setSetting(
                                    'cloudBackupGoogleDriveEnabled',
                                    false,
                                  );
                                  await AppState.i.setSetting(
                                    'cloudBackupGoogleEmail',
                                    '',
                                  );
                                  if (mounted) _message('تم فصل Google Drive');
                                } catch (error) {
                                  if (mounted) _message(_cloudError(error));
                                } finally {
                                  if (mounted) setState(() => _busy = false);
                                }
                              },
                        icon: const Icon(Icons.link_off_rounded),
                        label: Text(Tr.t('فصل حساب Google')),
                      ),
                    ),
                  ),
                if (defaultTargetPlatform == TargetPlatform.iOS) ...[
                  SwitchListTile(
                    secondary: const Icon(Icons.cloud_circle_outlined),
                    title: Text(Tr.t('نسخ تلقائي إلى iCloud Drive')),
                    subtitle: Text(
                      _iCloudAvailable
                          ? 'يحفظ أحدث نسخة في حاوية التطبيق على iCloud'
                          : 'تحقق من تسجيل Apple ID وتمكين حاوية iCloud في توقيع التطبيق',
                    ),
                    value:
                        AppState.i.settings['cloudBackupICloudEnabled'] == true,
                    onChanged: _busy || !_iCloudAvailable
                        ? null
                        : _setICloudAutoBackup,
                  ),
                ] else
                  ListTile(
                    leading: Icon(Icons.info_outline_rounded),
                    title: Text(Tr.t('iCloud Drive متاح على iPhone وiPad بس')),
                  ),
                ListTile(
                  leading: const Icon(Icons.folder_open),
                  title: Text(Tr.t('فتح مجلد النسخ في Google Drive')),
                  onTap: _busy ? null : () async {
                    try {
                      final uri = await CloudBackupService.instance.driveFolderUri();
                      if (mounted && !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
                        if (mounted) _message('تعذّر فتح مجلد Drive');
                      }
                    } catch (error) {
                      if (mounted) _message(_cloudError(error));
                    }
                  },
                ),
                ListenableBuilder(
                  listenable: CloudBackupService.instance,
                  builder: (context, _) {
                    final cloud = CloudBackupService.instance;
                    Widget provider(String title, String? at, String? error) {
                      final stamp = DateTime.tryParse(at ?? '');
                      final label = stamp == null ? 'لا رفع ناجح مؤكد' :
                        Tr.p('آخر رفع مؤكد: {0} · بغداد', [DateFormat('yyyy/MM/dd HH:mm', 'en').format(
                          stamp.toUtc().add(const Duration(hours: 3)))]);
                      return ListTile(
                        leading: Icon(error == null ? Icons.cloud_outlined : Icons.cloud_off_outlined),
                        title: Text(title),
                        subtitle: Text(error == null ? label : '$label\n$error'),
                      );
                    }
                    return Column(children: [
                      provider('Google Drive', cloud.driveLastSuccess, cloud.driveError),
                      provider('iCloud', cloud.iCloudLastSuccess, cloud.iCloudError),
                      if (cloud.uploading) const LinearProgressIndicator(),
                    ]);
                  },
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _busy ? null : _uploadCloudNow,
                      icon: const Icon(Icons.cloud_upload_rounded),
                      label: Text(Tr.t('رفع نسخة هسه')),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _busy ? null : _importBackup,
                          icon: const Icon(Icons.restore_rounded),
                          label: Text(Tr.t('استعادة نسخة')),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _busy ? null : _exportBackup,
                          icon: const Icon(Icons.save_alt_rounded),
                          label: Text(Tr.t('حفظ نسخة')),
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _restoreFromDrive,
                      icon: const Icon(Icons.cloud_download_rounded),
                      label: Text(Tr.t('استعادة من Google Drive')),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _pickSnapshot,
                      icon: Icon(Icons.history_rounded),
                      label: Text(Tr.t('النسخ السابقة في Drive')),
                    ),
                  ),
                ),
                if (_busy)
                  Padding(
                    padding: EdgeInsets.all(12),
                    child: Center(child: CircularProgressIndicator()),
                  ),
              ]),
              _sec('معلومات التطبيق', Icons.info_outline_rounded, [
                ListTile(
                  title: Text(Tr.t('إدارة المشتركين')),
                  subtitle: Text(Tr.p('الإصدار {0}', [appVersion])),
                  leading: Icon(Icons.wifi_tethering_rounded),
                ),
                ListTile(
                  title: Text(Tr.t('التطوير')),
                  subtitle: Text(Tr.t('علوش ميلانو')),
                  leading: Icon(Icons.code_rounded),
                ),
                ListTile(
                  title: Text(Tr.t('التخزين')),
                  subtitle: Text(
                    'محلي على الجهاز؛ لا تُرسل بيانات الدخول ضمن النسخة الاحتياطية',
                  ),
                  leading: Icon(Icons.storage_rounded),
                ),
              ]),
      ];

  String _query = '';
  final ValueNotifier<int> _rev = ValueNotifier<int>(0);

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    // لا نُشعر المستمعين أثناء مرحلة البناء (يسبب خطأ ويحوّل الصفحة لرمادية)
    final phase = WidgetsBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _rev.value++;
      });
    } else {
      _rev.value++;
    }
  }

  @override
  void dispose() {
    _rev.dispose();
    super.dispose();
  }

  static const _groups = <_Grp>[
    _Grp('الاشتراك والأسعار', Icons.calendar_month_outlined, Color(0xFF2F6AE8),
        ['إعدادات الاشتراك', 'الأسعار', 'إقفال']),
    _Grp('تنبيهات النظام', Icons.notifications_outlined, Color(0xFF1E9E6A), ['التنبيهات']),
    _Grp('المظهر', Icons.palette_outlined, Color(0xFFD9922B),
        ['إعدادات العرض', 'تخصيص الشريط']),
    _Grp('الأمان والنسخ', Icons.lock_outline_rounded, Color(0xFFD64545),
        ['الأمان', 'النسخ']),
    _Grp('النانو', Icons.router_outlined, Color(0xFF5B4BD6), ['إعدادات النانو']),
    _Grp('عن التطبيق', Icons.info_outline_rounded, Color(0xFF6B7280),
        ['معلومات']),
  ];

  List<_Sec> _secsOf(List<_Sec> all, _Grp g) => all
      .where((s) => g.prefixes.any((p) => s.title.startsWith(p)))
      .toList();

  String _groupSubtitle(_Grp g, Map<String, dynamic> st) {
    switch (g.title) {
      case 'الاشتراك والأسعار':
        return st['subscriptionPeriod'] == 'calendarMonth'
            ? 'نظام الشهر'
            : '30 يوم ثابت';
      case 'المظهر':
        return st['themeMode'] == 'dark' ? 'الوضع الداكن' : 'الوضع الفاتح';
      case 'الأمان والنسخ':
        return CloudBackupService.instance.lastError != null
            ? 'تحتاج انتباه'
            : 'النسخ الاحتياطي والقفل';
      case 'النانو':
        return 'إعدادات الأجهزة';
      default:
        return Tr.p('النسخة {0}', [appVersion]);
    }
  }

  Widget _statusCard(Map<String, dynamic> st) {
    final cs = Theme.of(context).colorScheme;
    final cloud = CloudBackupService.instance;
    final problem = AppState.i.error != null || cloud.lastError != null;
    final color = problem ? const Color(0xFFD64545) : const Color(0xFF1E9E6A);
    final m = st['whatsappMode'] ?? 'manual';
    Widget chip(IconData i, String t) => Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
            decoration: BoxDecoration(
                color: cs.surface, borderRadius: BorderRadius.circular(11)),
            child: Row(children: [
              Icon(i, size: 16, color: color),
              const SizedBox(width: 5),
              Expanded(
                  child: Text(t,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11.5))),
            ]),
          ),
        );
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
          color: color.withOpacity(.12),
          borderRadius: BorderRadius.circular(18)),
      child: Column(children: [
        Row(children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
                color: cs.surface, borderRadius: BorderRadius.circular(13)),
            child: Icon(problem ? Icons.warning_amber_rounded : Icons.wifi_rounded,
                color: color, size: 23),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(problem ? 'يحتاج انتباهك' : 'كل شي شغال',
                  style: TextStyle(
                      fontSize: 15.5, fontWeight: FontWeight.w800, color: color)),
              Text(
                  problem
                      ? (AppState.i.error ?? cloud.lastError ?? '')
                      : Tr.p('البوابة متصلة · النسخة {0}', [appVersion]),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: color)),
            ]),
          ),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          chip(Icons.cloud_done_outlined,
              cloud.lastSuccess == null ? 'لا نسخة بعد' : Tr.p('نسخة: {0}', [cloud.lastSuccess])),
          const SizedBox(width: 6),
          chip(Icons.chat_outlined,
              Tr.p('واتساب: {0}', [m == 'off' ? Tr.t('متوقف') : m == 'manual' ? Tr.t('يدوي') : Tr.t('تلقائي')])),
        ]),
      ]),
    );
  }

  Widget _searchField() => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          onChanged: (v) => setState(() => _query = v.trim()),
          decoration: InputDecoration(
            hintText: Tr.t('ابحث عن إعداد…'),
            prefixIcon: const Icon(Icons.search_rounded),
            isDense: true,
            filled: true,
            fillColor:
                Theme.of(context).colorScheme.surfaceContainerHighest.withOpacity(.5),
            border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide.none),
          ),
        ),
      );

  Widget _quickToggles(Map<String, dynamic> st) {
    final cs = Theme.of(context).colorScheme;
    Widget row(String t, bool v, ValueChanged<bool> on) => SwitchListTile(
          dense: true,
          title: Text(t, style: const TextStyle(fontSize: 14)),
          value: v,
          onChanged: on,
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
        child: Text(Tr.t('تبديل سريع'),
            style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
      ),
      Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Material(
          color: cs.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: cs.outlineVariant.withOpacity(.6)),
          ),
          child: Column(children: [
            row('الوضع الداكن', st['themeMode'] == 'dark',
                (v) => _toggle('themeMode', v ? 'dark' : 'light')),
          ]),
        ),
      ),
    ]);
  }

  Widget _toolsCard() {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Material(
        color: cs.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: cs.outlineVariant.withOpacity(.6)),
        ),
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            leading: Icon(Icons.handyman_outlined, color: cs.primary),
            title: Text(Tr.t('أدوات ومعلومات'),
                style: TextStyle(fontWeight: FontWeight.w800)),
            subtitle: Text(Tr.t('إكسل، الخصوصية، الشروط، حذف الحساب'),
                style: TextStyle(fontSize: 12)),
            children: [
              for (final t in widget.tools)
                ListTile(
                  dense: true,
                  leading: Icon(t.icon, size: 20),
                  title: Text(t.title),
                  onTap: t.onTap,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _groupGrid(List<_Sec> all, Map<String, dynamic> st) {
    final cs = Theme.of(context).colorScheme;
    Widget tile(_Grp g) => InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => _groupPage(g),
          )),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: cs.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: cs.outlineVariant.withOpacity(.6)),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                    color: g.color.withOpacity(.14),
                    borderRadius: BorderRadius.circular(11)),
                child: Icon(g.icon, size: 20, color: g.color),
              ),
              const SizedBox(height: 9),
              Text(g.title,
                  style:
                      const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800)),
              const SizedBox(height: 2),
              Text(_groupSubtitle(g, st),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            ]),
          ),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
        child: Text(Tr.t('الأقسام'),
            style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
      ),
      for (var i = 0; i < _groups.length; i += 2)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: IntrinsicHeight(
            child:
                Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Expanded(child: tile(_groups[i])),
              const SizedBox(width: 8),
              Expanded(
                  child: i + 1 < _groups.length
                      ? tile(_groups[i + 1])
                      : const SizedBox.shrink()),
            ]),
          ),
        ),
    ]);
  }

  Widget _groupPage(_Grp g) => Scaffold(
        appBar: AppBar(title: Text(g.title)),
        body: ListenableBuilder(
          listenable: Listenable.merge([AppState.i, _rev]),
          builder: (context, _) {
            final secs =
                _secsOf(_allSections(AppState.i.settings, _plans()), g);
            return ListView(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 40),
              children: [
                for (final s in secs) _sectionCard(s, expanded: true),
              ],
            );
          },
        ),
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: AppState.i,
        builder: (context, _) {
          final settings = AppState.i.settings;
          final all = _allSections(settings, _plans());
          bool isMessaging(_Sec section) => section.title.startsWith('إرسال إشعارات') ||
              section.title.startsWith('بيانات المكتب');
          final toolTitle = widget.initialTool;
          if (toolTitle != null) {
            return ListView(
              children: [
                for (final tool in widget.tools.where((item) => item.title == toolTitle))
                  ListTile(
                    selected: true,
                    leading: Icon(tool.icon),
                    title: Text(tool.title),
                    onTap: tool.onTap,
                  ),
              ],
            );
          }
          final sectionTitle = widget.initialSection;
          if (sectionTitle != null) {
            final matching = all.where((section) => section.title == sectionTitle);
            return ListView(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 40),
              children: [
                if (matching.isEmpty)
                  ListTile(title: Text(Tr.t('هذا الإعداد غير متاح على هذا الجهاز'))),
                for (final section in matching)
                  _sectionCard(section, expanded: true),
              ],
            );
          }
          if (widget.messagingOnly) {
            return ListView(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 40),
              children: [for (final section in all.where(isMessaging))
                _sectionCard(section, expanded: true)],
            );
          }
          final initial = _groups.where((group) => group.title == widget.initialGroup).firstOrNull;
          if (initial != null) {
            return ListView(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 40),
              children: [for (final section in _secsOf(all, initial)) _sectionCard(section, expanded: true)],
            );
          }
          final q = _query;
          final results = q.isEmpty
              ? const <_Sec>[]
              : all.where((s) => !isMessaging(s) && s.title.contains(q)).toList();
          return ListView(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 128),
            children: [
              _searchField(),
              if (q.isEmpty) ...[
                _statusCard(settings),
                _quickToggles(settings),
                _groupGrid(all, settings),
                if (widget.tools.isNotEmpty) _toolsCard(),
              ] else if (results.isEmpty)
                Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: Text(Tr.t('ماكو نتائج'))),
                )
              else
                for (final s in results) _sectionCard(s, expanded: false),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: _disconnectPortal,
                icon: const Icon(Icons.logout_rounded),
                label: Text(Tr.t('فصل حساب البوابة')),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const LinkPanelScreen(),
                  ),
                ),
                icon: const Icon(Icons.link_rounded),
                label: Text(Tr.t('ربط حساب المشروع الوطني')),
              ),
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: widget.onLocalLogout,
                icon: const Icon(Icons.person_off_outlined),
                label: Text(Tr.t('تسجيل الخروج المحلي')),
              ),
            ],
          );
        },
      );

  _Sec _sec(String title, IconData icon, List<Widget> children) =>
      _Sec(title, icon, children);

  Widget _sectionCard(_Sec s, {required bool expanded}) => Card(
        margin: const EdgeInsets.only(bottom: 10),
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          key: PageStorageKey('${s.title}$expanded'),
          initiallyExpanded: expanded,
          leading: Icon(s.icon),
          title: Text(s.title,
              style: const TextStyle(fontWeight: FontWeight.w800)),
          children: s.children,
        ),
      );

  Widget _switchTile(
    String title,
    String subtitle,
    String key,
    bool value, {
    ValueChanged<bool>? onChanged,
  }) =>
      SwitchListTile(
        title: Text(title),
        subtitle: Text(subtitle),
        value: value,
        onChanged: onChanged ?? ((next) => _toggle(key, next)),
      );

  Widget _choiceTile({
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) =>
      RadioListTile<bool>(
        title: Text(title),
        subtitle: Text(subtitle),
        value: true,
        groupValue: value,
        onChanged: (_) => onChanged(true),
      );
}
