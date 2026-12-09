import 'package:flutter/material.dart';
import '../../core/i18n.dart';

import '../../core/semantic_colors.dart';
import '../../services/messaging/gateway_models.dart';
import '../../services/messaging/milano_catalog.dart';
import '../../services/messaging/milano_connect.dart';
import 'milano_ui.dart';

/// إدارة الموافقات جماعياً: كل المشتركين (الحاليين والجدد) معروضين؛ تختار مجموعة وتسجّل
/// موافقتهم مرة وحدة (مع التاريخ والمصدر) — ما ينطلب منهم موافقة مع كل رسالة.
/// الرسائل الخدمية والمالية منفصلة عن الإعلانية.
class ConsentBulkScreen extends StatefulWidget {
  final MilanoConnect m;
  const ConsentBulkScreen({super.key, required this.m});
  @override
  State<ConsentBulkScreen> createState() => _ConsentBulkScreenState();
}

/// خدمية ومالية = كل الأنواع القابلة للموافقة عدا الإعلانية.
final serviceEventTypes = {
  for (final t in consentableEventTypes)
    if (!broadcastEventTypes.contains(t)) t
};

class _ConsentBulkScreenState extends State<ConsentBulkScreen> {
  final _search = TextEditingController();
  final _source = TextEditingController(text: 'موافقة سابقة على إشعارات الخدمة');
  String _filter = 'unknown'; // unknown | granted | denied | all
  final Set<String> _sel = {};
  bool _service = true, _promo = false, _busy = false;

  MilanoConnect get m => widget.m;

  @override
  void dispose() {
    _search.dispose();
    _source.dispose();
    super.dispose();
  }

  Future<void> _apply(String status) async {
    if (_sel.isEmpty) return;
    final types = <String>{
      if (_service) ...serviceEventTypes,
      if (_promo) ...broadcastEventTypes,
    };
    if (status == 'granted' && types.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(status == 'granted'
            ? Tr.p('تسجيل موافقة {0} مشترك؟', [_sel.length])
            : status == 'denied'
                ? Tr.p('تسجيل رفض {0} مشترك؟', [_sel.length])
                : Tr.p('إرجاع {0} مشترك لغير محددة؟', [_sel.length])),
        content: Text(status == 'granted'
            ? Tr.p('الأنواع: {0}{1}{2}\n', [_service ? Tr.t('خدمية ومالية') : '', _service && _promo ? ' + ' : '', _promo ? Tr.t('إعلانية') : '']) +
                Tr.p('المصدر: {0}\nالتاريخ: {1}', [_source.text.trim(), MilanoUi.time(m.now())])
            : Tr.t('الرسائل المعلّقة لهم تنلغي فوراً.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(Tr.t('لا'))),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(Tr.t('سجّل'))),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    final n = await m.bulkConsent(_sel.toList(), status, types, _source.text);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _sel.clear();
    });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(Tr.p('انحفظ لـ {0} مشترك', [n]))));
  }

  @override
  Widget build(BuildContext context) {
    final sc = SemanticColors.of(context);
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(Tr.t('موافقات المشتركين'))),
      body: ListenableBuilder(
        listenable: m,
        builder: (context, _) {
          final q = _search.text.trim();
          final all = m.knownSubscribers..sort((a, b) => a.name.compareTo(b.name));
          final items = [
            for (final f in all)
              if ((_filter == 'all' || m.consentOf(f.id).status == _filter) &&
                  (q.isEmpty || f.name.contains(q) || f.phone.contains(q)))
                f
          ];
          final allSel = items.isNotEmpty && items.every((f) => _sel.contains(f.id));
          return SafeArea(
            top: false,
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: TextField(
                  controller: _search,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: Icon(Icons.search_rounded),
                    hintText: Tr.t('ابحث بالاسم أو الرقم'),
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                child: Row(children: [
                  for (final (v, t) in const [
                    ('unknown', 'غير محددة'),
                    ('granted', 'موافق'),
                    ('denied', 'رافض'),
                    ('all', 'الكل'),
                  ])
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 6),
                      child: ChoiceChip(
                        label: Text(t),
                        selected: _filter == v,
                        onSelected: (_) => setState(() {
                          _filter = v;
                          _sel.clear();
                        }),
                      ),
                    ),
                ]),
              ),
              CheckboxListTile(
                value: allSel,
                onChanged: items.isEmpty
                    ? null
                    : (v) => setState(() {
                          if (v == true) {
                            _sel.addAll(items.map((f) => f.id));
                          } else {
                            _sel.removeAll(items.map((f) => f.id));
                          }
                        }),
                title: Text(Tr.p('تحديد الكل ({0}) — المحدد: {1}', [items.length, _sel.length])),
                controlAffinity: ListTileControlAffinity.leading,
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView.builder(
                  itemCount: items.length,
                  itemBuilder: (context, i) {
                    final f = items[i];
                    final c = m.consentOf(f.id);
                    final tone = switch (c.status) {
                      'granted' => sc.ok,
                      'denied' => sc.bad,
                      _ => sc.warn,
                    };
                    return CheckboxListTile(
                      dense: true,
                      value: _sel.contains(f.id),
                      onChanged: (v) => setState(() {
                        if (v == true) {
                          _sel.add(f.id);
                        } else {
                          _sel.remove(f.id);
                        }
                      }),
                      controlAffinity: ListTileControlAffinity.leading,
                      title: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(m.isStopped(f.id) ? 'المراسلات موقوفة' : f.phone),
                      secondary: MilanoPill(MilanoUi.consent(c.status), tone),
                    );
                  },
                ),
              ),
              Material(
                color: cs.surfaceContainerLow,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    TextField(
                      controller: _source,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                          isDense: true, labelText: Tr.t('المصدر'), border: OutlineInputBorder()),
                    ),
                    Wrap(spacing: 6, children: [
                      FilterChip(
                          label: Text(Tr.t('خدمية ومالية')),
                          selected: _service,
                          onSelected: (v) => setState(() => _service = v)),
                      FilterChip(
                          label: Text(Tr.t('إعلانية')),
                          selected: _promo,
                          onSelected: (v) => setState(() => _promo = v)),
                    ]),
                    if (_busy) const LinearProgressIndicator(),
                    Row(children: [
                      Expanded(
                        child: FilledButton(
                          onPressed: _sel.isEmpty || _busy || _source.text.trim().isEmpty ||
                                  (!_service && !_promo)
                              ? null
                              : () => _apply('granted'),
                          child: Text(Tr.t('سجّل موافقة')),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _sel.isEmpty || _busy ? null : () => _apply('denied'),
                          child: Text(Tr.t('سجّل رفض')),
                        ),
                      ),
                      PopupMenuButton<String>(
                        enabled: _sel.isNotEmpty && !_busy,
                        onSelected: _apply,
                        itemBuilder: (_) => [
                          PopupMenuItem(value: 'unknown', child: Text(Tr.t('رجّعها غير محددة'))),
                        ],
                      ),
                    ]),
                    Text(
                      Tr.p('غير المحددة تبقى للمراجعة والإرسال اليدوي. {0} نوع رسالة؛ ', [MilanoCatalog.kinds.length]) +
                      Tr.t('الإعلانية بس للي يوافق عليها صراحةً.'),
                      style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                    ),
                  ]),
                ),
              ),
            ]),
          );
        },
      ),
    );
  }
}
