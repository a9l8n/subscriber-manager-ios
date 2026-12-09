// نظام الفلترة الموحّد لواجهات ZEUS ELITE.
//  - بحث + فلاتر سريعة صغيرة أعلى القائمة.
//  - فلاتر متقدمة داخل Bottom Sheet على الهاتف ولوحة جانبية على الديسكتوب.
//  - عدّاد الفلاتر المفعّلة، فرز، إعادة تعيين، وكثافة عرض (اعتيادي/مضغوط).
// الخيارات تُبنى من البيانات الفعلية للشاشة فقط؛ لا خيارات وهمية.
import 'package:flutter/material.dart';

import '../core/i18n.dart';
import 'zeus_kit.dart';

class ZOpt {
  const ZOpt(this.value, this.label, {this.count});
  final String value;
  final String label;
  final int? count;
}

/// مجموعة خيارات بقيمة واحدة (غياب القيمة = الكل).
class ZFacet {
  const ZFacet(this.id, this.title, this.options);
  final String id;
  final String title;
  final List<ZOpt> options;
}

class ZSortOpt {
  const ZSortOpt(this.id, this.label);
  final String id;
  final String label;
}

/// حالة الفلترة (بحث + قيم المجموعات + فرز + كثافة).
class ZFilterModel extends ChangeNotifier {
  ZFilterModel({required this.defaultSort});
  final String defaultSort;
  String query = '';
  final Map<String, String> facets = {};
  late String sort = defaultSort;
  bool compact = false;

  String? facet(String id) => facets[id];

  void setFacet(String id, String? value) {
    if (value == null || value.isEmpty) {
      facets.remove(id);
    } else {
      facets[id] = value;
    }
    notifyListeners();
  }

  void setQuery(String v) {
    query = v;
    notifyListeners();
  }

  void setSort(String v) {
    sort = v;
    notifyListeners();
  }

  void toggleCompact() {
    compact = !compact;
    notifyListeners();
  }

  /// عدد الفلاتر المفعّلة (المجموعات + فرز غير افتراضي + بحث).
  int get active =>
      facets.length + (sort != defaultSort ? 1 : 0) + (query.trim().isEmpty ? 0 : 1);

  void reset() {
    query = '';
    facets.clear();
    sort = defaultSort;
    notifyListeners();
  }
}

/// شريط البحث والفلاتر السريعة. [quickFacet] هي المجموعة المعروضة كرقائق سريعة.
class ZFilterBar extends StatefulWidget {
  const ZFilterBar({
    super.key,
    required this.model,
    required this.hint,
    required this.quickFacet,
    required this.facets,
    this.sorts = const [],
    this.resultCount,
    this.trailing,
    this.onSubmit,
  });
  final ZFilterModel model;
  final String hint;
  final String quickFacet;
  final List<ZFacet> facets;
  final List<ZSortOpt> sorts;
  final int Function()? resultCount;
  final Widget? trailing;
  final VoidCallback? onSubmit;

  @override
  State<ZFilterBar> createState() => _ZFilterBarState();
}

class _ZFilterBarState extends State<ZFilterBar> {
  late final TextEditingController _c = TextEditingController(text: widget.model.query);

  @override
  void initState() {
    super.initState();
    widget.model.addListener(_sync);
  }

  void _sync() {
    if (_c.text != widget.model.query) _c.text = widget.model.query;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.model.removeListener(_sync);
    _c.dispose();
    super.dispose();
  }

  Future<void> _openAdvanced() async {
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final panel = _AdvancedPanel(
        model: widget.model, facets: widget.facets, sorts: widget.sorts, resultCount: widget.resultCount);
    if (wide) {
      await showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: Tr.t('فلاتر متقدمة'),
        barrierColor: Colors.black54,
        transitionDuration: const Duration(milliseconds: 180),
        pageBuilder: (c, a1, a2) => Align(
          alignment: AlignmentDirectional.centerEnd,
          child: Material(
            color: Theme.of(c).colorScheme.surface,
            child: SizedBox(width: 380, height: double.infinity, child: SafeArea(child: panel)),
          ),
        ),
      );
    } else {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        backgroundColor: Theme.of(context).colorScheme.surface,
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .86),
        builder: (c) => SafeArea(child: panel),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = ZTone(context);
    final m = widget.model;
    final quick = widget.facets.firstWhere((f) => f.id == widget.quickFacet);
    final advancedActive = m.active - (m.facets.containsKey(widget.quickFacet) ? 1 : 0) - (m.query.trim().isEmpty ? 0 : 1);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: TextField(
            controller: _c,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              isDense: true,
              prefixIcon: const Icon(Icons.search_rounded),
              hintText: widget.hint,
              suffixIcon: m.query.isEmpty
                  ? null
                  : IconButton(
                      tooltip: Tr.t('مسح'),
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () => m.setQuery('')),
            ),
            onChanged: m.setQuery,
            onSubmitted: (_) => widget.onSubmit?.call(),
          ),
        ),
        const SizedBox(width: 8),
        _IconBtn(
          icon: Icons.tune_rounded,
          tooltip: Tr.t('فلاتر متقدمة'),
          badge: advancedActive > 0 ? advancedActive : null,
          onTap: _openAdvanced,
        ),
        const SizedBox(width: 6),
        _IconBtn(
          icon: m.compact ? Icons.view_agenda_outlined : Icons.view_headline_rounded,
          tooltip: m.compact ? Tr.t('عرض اعتيادي') : Tr.t('عرض مضغوط'),
          selected: m.compact,
          onTap: m.toggleCompact,
        ),
        if (widget.trailing != null) ...[const SizedBox(width: 6), widget.trailing!],
      ]),
      const SizedBox(height: 8),
      SizedBox(
        height: 34,
        child: ListView(scrollDirection: Axis.horizontal, children: [
          if (m.active > 0) ...[
            GestureDetector(
              onTap: m.reset,
              child: Padding(
                padding: const EdgeInsetsDirectional.only(end: 6, start: 2),
                child: Center(child: Text(Tr.t('إعادة تعيين'), style: TextStyle(color: t.bad, fontSize: 12.5, fontWeight: FontWeight.w700))),
              ),
            ),
          ],
          ZFilter(label: Tr.t('الكل'), selected: !m.facets.containsKey(quick.id), onTap: () => m.setFacet(quick.id, null)),
          for (final o in quick.options) ...[
            const SizedBox(width: 6),
            ZFilter(label: o.label, count: o.count, selected: m.facet(quick.id) == o.value, onTap: () => m.setFacet(quick.id, o.value)),
          ],
        ]),
      ),
    ]);
  }
}

class _IconBtn extends StatelessWidget {
  const _IconBtn({required this.icon, required this.tooltip, required this.onTap, this.badge, this.selected = false});
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final int? badge;
  final bool selected;
  @override
  Widget build(BuildContext context) {
    final t = ZTone(context);
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: selected ? t.accent.withValues(alpha: .16) : null,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: selected || badge != null ? t.accent.withValues(alpha: .55) : t.line),
          ),
          child: Stack(alignment: Alignment.center, children: [
            Icon(icon, size: 21, color: selected || badge != null ? t.accent : t.muted),
            if (badge != null)
              PositionedDirectional(
                top: 5,
                end: 5,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  decoration: BoxDecoration(color: t.accent, borderRadius: BorderRadius.circular(9)),
                  child: Text('$badge', style: TextStyle(color: t.scheme.onPrimary, fontSize: 10, fontWeight: FontWeight.w800)),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

class _AdvancedPanel extends StatelessWidget {
  const _AdvancedPanel({required this.model, required this.facets, required this.sorts, this.resultCount});
  final ZFilterModel model;
  final List<ZFacet> facets;
  final List<ZSortOpt> sorts;
  final int Function()? resultCount;

  @override
  Widget build(BuildContext context) {
    final t = ZTone(context);
    return ListenableBuilder(
      listenable: model,
      builder: (c, _) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
          child: Row(children: [
            Expanded(child: Text(Tr.t('فلاتر متقدمة'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
            if (model.active > 0)
              TextButton(onPressed: model.reset, child: Text('${Tr.t('إعادة تعيين')} (${model.active})')),
          ]),
        ),
        Flexible(
          child: ListView(padding: const EdgeInsets.fromLTRB(20, 0, 20, 12), shrinkWrap: true, children: [
            for (final f in facets) ...[
              Padding(padding: const EdgeInsets.only(top: 10, bottom: 8), child: Text(f.title, style: TextStyle(color: t.muted, fontWeight: FontWeight.w700, fontSize: 13))),
              Wrap(spacing: 8, runSpacing: 8, children: [
                ZFilter(label: Tr.t('الكل'), selected: model.facet(f.id) == null, onTap: () => model.setFacet(f.id, null)),
                for (final o in f.options)
                  ZFilter(label: o.label, count: o.count, selected: model.facet(f.id) == o.value, onTap: () => model.setFacet(f.id, o.value)),
              ]),
            ],
            if (sorts.isNotEmpty) ...[
              Padding(padding: const EdgeInsets.only(top: 16, bottom: 8), child: Text(Tr.t('الفرز'), style: TextStyle(color: t.muted, fontWeight: FontWeight.w700, fontSize: 13))),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final s in sorts) ZFilter(label: s.label, selected: model.sort == s.id, onTap: () => model.setSort(s.id)),
              ]),
            ],
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
          child: ZButton(
            resultCount == null ? Tr.t('تطبيق') : Tr.p('عرض {0} نتيجة', [resultCount!()]),
            icon: Icons.check_rounded,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ),
      ]),
    );
  }
}
