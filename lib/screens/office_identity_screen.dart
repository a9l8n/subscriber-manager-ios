import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/i18n.dart';
import '../services/app_state.dart';
import '../services/printing/office_identity.dart';
import '../services/printing/print_docs.dart';
import '../widgets/zeus_kit.dart';
import 'print_preview_screen.dart';

/// هوية المكتب الموحّدة للوصولات. المصدر نفسه إعدادات "بيانات المكتب" القديمة
/// (الاسم/الهاتف/العنوان/الدوام)؛ هنا يُكمَل الناقص فقط: الشعار وخيارات الإظهار
/// (والواتساب والأيام والعطل وعبارة الأسفل تُحرَّر من قسم بيانات المكتب).
class OfficeIdentityScreen extends StatefulWidget {
  const OfficeIdentityScreen({super.key});
  @override
  State<OfficeIdentityScreen> createState() => _OfficeIdentityScreenState();
}

class _OfficeIdentityScreenState extends State<OfficeIdentityScreen> {
  late Map<String, bool> _opts = OfficeIdentity.fromSettings(AppState.i.settings).options;
  bool _busy = false;

  OfficeIdentity get _office {
    final base = OfficeIdentity.fromSettings({...AppState.i.settings, 'receiptOptions': _opts});
    return base;
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    try {
      await AppState.i.setSetting('receiptOptions', _opts);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(Tr.t('تم الحفظ'))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickLogo() async {
    final r = await FilePicker.pickFiles(type: FileType.image, withData: true);
    final bytes = r?.files.single.bytes;
    if (bytes == null) return;
    if (bytes.length > 300 * 1024) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(Tr.t('الشعار أكبر من 300KB؛ اختر صورة أصغر.'))));
      return;
    }
    await AppState.i.setSetting('officeLogo', base64Encode(bytes));
    if (mounted) setState(() {});
  }

  Future<void> _clearLogo() async {
    await AppState.i.setSetting('officeLogo', '');
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final t = ZTone(context);
    final o = _office;
    final labels = {
      'logo': Tr.t('الشعار'),
      'address': Tr.t('العنوان'),
      'phone': Tr.t('الهاتف'),
      'whatsapp': Tr.t('واتساب'),
      'hours': Tr.t('ساعات الدوام'),
      'days': Tr.t('أيام العمل والعطل'),
      'serials': Tr.t('كشف السيريال وMAC'),
    };
    return Scaffold(
      appBar: AppBar(title: Text(Tr.t('هوية الوصولات'))),
      body: ZBackdrop(
        child: ZPage(
          maxWidth: 720,
          child: ListView(padding: const EdgeInsets.all(16), children: [
            ZCard(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(Tr.t('تُطبَّق هذه المعلومات تلقائياً على كل الوصولات والفواتير والمستندات المطبوعة.'), style: TextStyle(color: t.muted, height: 1.4)),
                const SizedBox(height: 10),
                Text(o.name.isEmpty ? Tr.t('اسم المكتب غير مُدخل (من إعدادات بيانات المكتب)') : o.name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
              ]),
            ),
            const SizedBox(height: 12),
            ZCard(
              child: Column(children: [
                Row(children: [
                  if (o.logo != null) Padding(padding: const EdgeInsetsDirectional.only(end: 12), child: Image.memory(o.logo!, height: 44)),
                  Expanded(child: Text(Tr.t('شعار المكتب'), style: const TextStyle(fontWeight: FontWeight.w700))),
                  ZButton(Tr.t('اختيار'), compact: true, primary: false, icon: Icons.image_outlined, onPressed: _pickLogo),
                  if (o.logo != null) IconButton(tooltip: Tr.t('إزالة'), icon: const Icon(Icons.delete_outline), onPressed: _clearLogo),
                ]),
                const Divider(),
                for (final e in labels.entries)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(e.value),
                    value: _opts[e.key] ?? false,
                    onChanged: (v) => setState(() => _opts = {..._opts, e.key: v}),
                  ),
              ]),
            ),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: ZButton(Tr.t('معاينة الوصل'), primary: false, icon: Icons.visibility_outlined, onPressed: () {
                final sample = PrintDocs.subscriptionReceipt(
                    number: 'DEMO-001', date: DateTime.now(), subscriber: Tr.t('اسم المشترك'), plan: '35 Mbps', amount: 35000, paid: 35000, phone: '07701234567', expiry: '2027-01-01');
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => PrintPreviewScreen(doc: sample, office: _office)));
              })),
              const SizedBox(width: 10),
              Expanded(child: ZButton(Tr.t('حفظ'), icon: Icons.check_rounded, onPressed: _busy ? null : _save)),
            ]),
          ]),
        ),
      ),
    );
  }
}
