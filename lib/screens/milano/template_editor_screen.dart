import 'package:flutter/material.dart';
import '../../core/i18n.dart';

import '../../core/semantic_colors.dart';
import '../../services/messaging/milano_catalog.dart';
import '../../services/messaging/milano_connect.dart';
import '../../services/messaging/milano_store.dart';
import '../../services/messaging/template_engine.dart';
import 'milano_ui.dart';

/// محرر قالب نوع حدث: نسخ متعددة، نسخ/استعادة الافتراضي، إدراج متغيرات، تحقق، ومعاينة كمحادثة واتساب.
/// الافتراضي = قالب المستخدم القديم (إن وجد) — ما يتعدّل؛ التعديل عليه ينحفظ كنسخة جديدة.
class TemplateEditorScreen extends StatefulWidget {
  final MilanoConnect m;
  final String type;
  const TemplateEditorScreen({super.key, required this.m, required this.type});
  @override
  State<TemplateEditorScreen> createState() => _TemplateEditorScreenState();
}

class _TemplateEditorScreenState extends State<TemplateEditorScreen> {
  MilanoConnect get m => widget.m;
  late String _selected = m.activeVariant(widget.type);
  late final _text = TextEditingController(text: _textOf(_selected));
  bool _dirty = false;

  static const _vars = <(String, String)>[
    ('name', 'الاسم'),
    ('endDate', 'تاريخ الانتهاء'),
    ('startDate', 'تاريخ البداية'),
    ('days', 'الأيام الباقية'),
    ('subscriptionAmount', 'سعر الاشتراك'),
    ('paidAmount', 'المبلغ الواصل'),
    ('totalDebt', 'إجمالي الدين'),
    ('previousDebt', 'الدين السابق'),
    ('addedDebt', 'الدين المضاف'),
    ('amount', 'مبلغ العملية'),
    ('debt', 'الدين'),
    ('remainingDebt', 'الدين الباقي'),
    ('promiseDate', 'موعد التسديد'),
    ('remaining', 'المدة المتبقية'),
    ('status', 'الحالة'),
    ('paymentMethods', 'طرق الدفع'),
    ('mastercardNumber', 'ماستر كارد'),
    ('zainCashNumber', 'زين كاش'),
    ('officeName', 'اسم المكتب'),
    ('officePhone', 'هاتف المكتب'),
    ('officeHours', 'الدوام'),
    ('officeAddress', 'العنوان'),
    ('officeLocation', 'رابط الموقع'),
    ('officeClosedInstructions', 'تعليمات خارج الدوام'),
  ];

  static const _snippets = <(String, String)>[
    ('[[ ... ]]', '[[]]'),
    ('{? ... ?}', '{??}'),
    ('<< ... >>', '<<>>'),
    ('(( ... ))', '(())'),
  ];

  String _textOf(String id) {
    if (id == 'default') return m.defaultTemplate(widget.type);
    for (final v in m.variantsOf(widget.type)) {
      if (v.id == id) return v.text;
    }
    return m.defaultTemplate(widget.type);
  }

  String _nameOf(String id) => id == 'default'
      ? 'الافتراضي'
      : m.variantsOf(widget.type).where((v) => v.id == id).map((v) => v.name).firstOrNull ?? id;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _insert(String s, {int back = 0}) {
    final v = _text.value;
    final sel = v.selection.isValid ? v.selection : TextSelection.collapsed(offset: v.text.length);
    final t = v.text.replaceRange(sel.start, sel.end, s);
    _text.value = TextEditingValue(
        text: t, selection: TextSelection.collapsed(offset: sel.start + s.length - back));
    setState(() => _dirty = true);
  }

  /// تنسيق واتساب حول النص المحدد (أو علامتين فارغتين عند المؤشر).
  void _wrap(String mark) {
    final v = _text.value;
    final sel = v.selection.isValid ? v.selection : TextSelection.collapsed(offset: v.text.length);
    final inner = v.text.substring(sel.start, sel.end);
    final t = v.text.replaceRange(sel.start, sel.end, '$mark$inner$mark');
    _text.value = TextEditingValue(
        text: t,
        selection: TextSelection.collapsed(
            offset: sel.start + mark.length + inner.length + (inner.isEmpty ? 0 : mark.length)));
    setState(() => _dirty = true);
  }

  static const _emojis = ['📌', '⏳', '🔔', '💰', '✅', '🙏', '🏢', '📞', '🕘', '📍', '⚠️', '🎉'];

  Future<String?> _askName(String initial) async {
    final c = TextEditingController(text: initial);
    final r = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(Tr.t('اسم النسخة')),
        content: TextField(controller: c, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: Text(Tr.t('إلغاء'))),
          FilledButton(onPressed: () => Navigator.pop(d, c.text.trim()), child: Text(Tr.t('تمام'))),
        ],
      ),
    );
    c.dispose();
    return r == null || r.isEmpty ? null : r;
  }

  Future<void> _save() async {
    final chk = TemplateEngine.check(_text.text);
    if (chk.issues.isNotEmpty || chk.unknownVars.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(Tr.t('صلّح الأخطاء أولاً حتى ينحفظ القالب'))));
      return;
    }
    if (_selected == 'default') {
      // الافتراضي ما يتعدّل: نحفظ التعديل كنسخة جديدة
      final name = await _askName(Tr.p('نسخة {0}', [m.variantsOf(widget.type).length + 1]));
      if (name == null) return;
      final id = m.newVariantId();
      m.saveVariant(widget.type, TemplateVariant(id, name, _text.text));
      setState(() {
        _selected = id;
        _dirty = false;
      });
    } else {
      m.saveVariant(widget.type, TemplateVariant(_selected, _nameOf(_selected), _text.text));
      setState(() => _dirty = false);
    }
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(Tr.t('انحفظ القالب وصار هو الفعّال'))));
    }
  }

  Future<void> _clone() async {
    final name = await _askName(Tr.p('نسخة من {0}', [_nameOf(_selected)]));
    if (name == null) return;
    final id = m.newVariantId();
    m.saveVariant(widget.type, TemplateVariant(id, name, _text.text), activate: false);
    setState(() => _selected = id);
  }

  void _select(String id) {
    setState(() {
      _selected = id;
      _text.text = _textOf(id);
      _dirty = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final k = MilanoCatalog.byType[widget.type]!;
    final sc = SemanticColors.of(context);
    final cs = Theme.of(context).colorScheme;
    final active = m.activeVariant(widget.type);
    final chk = TemplateEngine.check(_text.text);
    return Scaffold(
      appBar: AppBar(
        title: Text(Tr.p('قالب: {0}', [k.label])),
        actions: [
          IconButton(tooltip: Tr.t('نسخ'), icon: const Icon(Icons.copy_rounded), onPressed: _clone),
          if (_selected != 'default')
            IconButton(
              tooltip: Tr.t('حذف النسخة'),
              icon: const Icon(Icons.delete_outline_rounded),
              onPressed: () async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (d) => AlertDialog(
                    title: Text(Tr.p('حذف «{0}»؟', [_nameOf(_selected)])),
                    content: Text(Tr.t('تنحذف هذي النسخة بس. القالب الافتراضي وقوالبك القديمة تبقى.')),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(d, false), child: Text(Tr.t('لا'))),
                      FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(Tr.t('احذف'))),
                    ],
                  ),
                );
                if (ok == true) {
                  m.deleteVariant(widget.type, _selected);
                  _select('default');
                }
              },
            ),
        ],
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(14, 10, 14, 32), children: [
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final id in ['default', ...m.variantsOf(widget.type).map((v) => v.id)])
            ChoiceChip(
              label: Text('${_nameOf(id)}${id == active ? ' ✓' : ''}'),
              selected: _selected == id,
              onSelected: (_) => _select(id),
            ),
        ]),
        const SizedBox(height: 6),
        Row(children: [
          Expanded(
            child: Text(
              _selected == active ? 'هذي النسخة الفعّالة' : 'هذي النسخة غير فعّالة',
              style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12.5),
            ),
          ),
          if (_selected != active && !_dirty)
            TextButton(
              onPressed: () {
                m.activateVariant(widget.type, _selected);
                setState(() {});
              },
              child: Text(Tr.t('خلّيها الفعّالة')),
            ),
          if (active != 'default')
            TextButton(
              onPressed: () {
                m.activateVariant(widget.type, 'default');
                _select('default');
              },
              child: Text(Tr.t('استعادة الافتراضي')),
            ),
        ]),
        const SizedBox(height: 6),
        TextField(
          controller: _text,
          minLines: 6,
          maxLines: 14,
          onChanged: (_) => setState(() => _dirty = true),
          decoration: InputDecoration(border: OutlineInputBorder(), labelText: Tr.t('نص الرسالة')),
        ),
        const SizedBox(height: 4),
        Wrap(spacing: 2, children: [
          IconButton(tooltip: Tr.t('عريض *'), icon: const Icon(Icons.format_bold_rounded), onPressed: () => _wrap('*')),
          IconButton(tooltip: Tr.t('مائل _'), icon: const Icon(Icons.format_italic_rounded), onPressed: () => _wrap('_')),
          IconButton(
              tooltip: Tr.t('مشطوب ~'),
              icon: const Icon(Icons.format_strikethrough_rounded),
              onPressed: () => _wrap('~')),
          IconButton(tooltip: Tr.t('ثابت ```'), icon: const Icon(Icons.code_rounded), onPressed: () => _wrap('```')),
          for (final e in _emojis)
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => _insert(e),
              child: Padding(padding: const EdgeInsets.all(6), child: Text(e, style: const TextStyle(fontSize: 20))),
            ),
        ]),
        const SizedBox(height: 4),
        if (chk.unknownVars.isNotEmpty)
          Text(Tr.p('متغيرات غير معروفة: {0}', [chk.unknownVars.map((v) => '{$v}').join('، ')]),
              style: TextStyle(color: sc.bad, fontSize: 12.5)),
        for (final i in chk.issues)
          Text(i, style: TextStyle(color: sc.bad, fontSize: 12.5)),
        const SizedBox(height: 6),
        Text(Tr.t('إدراج متغير'), style: TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        Wrap(spacing: 6, runSpacing: 4, children: [
          for (final (v, label) in _vars)
            ActionChip(
                label: Text(label),
                tooltip: TemplateEngine.varHelp[v],
                onPressed: () => _insert('{$v}')),
        ]),
        const SizedBox(height: 4),
        Text(
          '{paidAmount} المبلغ المستلم فعلاً (صفر بالدين) • {totalDebt} الدين الباقي بعد العملية • '
          '{subscriptionAmount} سعر الاشتراك • {paymentMethods} طرق الدفع (تظهر بس عند وجود مستحقات). '
          'السطر اللي متغيره غير متوفر ينخفي بدل صفر وهمي.',
          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: 8),
        Text(Tr.t('مقاطع شرطية'), style: TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        Wrap(spacing: 6, runSpacing: 4, children: [
          for (final (label, s) in _snippets)
            ActionChip(label: Text(label), onPressed: () => _insert(s, back: 2)),
        ]),
        const SizedBox(height: 4),
        Text(
          '[[ ]] يظهر إذا عليه دين • << >> إذا التفعيل بالدين • (( )) إذا استُلم المبلغ وبعده عليه دين • '
          '{? ?} فقرة تنخفي إذا متغير بيها ناقص',
          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: 14),
        Text(Tr.t('المعاينة (مشترك تجريبي)'), style: TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        WhatsAppBubblePreview(m.preview(widget.type, _text.text)),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _save,
          icon: const Icon(Icons.save_outlined),
          label: Text(_selected == 'default' ? 'حفظ كنسخة جديدة' : 'حفظ'),
        ),
      ]),
    );
  }
}
