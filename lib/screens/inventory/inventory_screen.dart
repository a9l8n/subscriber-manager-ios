import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/i18n.dart';
import '../../core/user_error.dart';
import '../../services/app_state.dart';
import '../../services/central/central_bootstrap.dart';
import '../../services/central/central_workspace.dart';
import '../../services/finance/finance_ids.dart';
import '../../services/label_parser.dart';
import '../../services/printing/print_doc.dart';
import '../../services/printing/print_docs.dart';
import '../../widgets/z_filters.dart';
import '../print_preview_screen.dart';
import '../../widgets/zeus_kit.dart';
import '../central_connect_screen.dart';
import 'scan_capture_screen.dart';

double _micro(Object? v) => ((v as num?) ?? 0) / 1000000;
num _n(Object? v) => (v as num?) ?? 0;
String _qty(num v) => v == v.roundToDouble() ? Z.fmt(v) : v.toStringAsFixed(2);
String _day(Object? iso) => '$iso'.split('T').first;

/// المخزون والمبيعات والمشتريات والجرد والمرتجعات والضمان بهوية ZEUS ELITE.
/// كل كتابة عبر السيرفر المركزي بمعرّف تكرار، وتتوقف مع بيانات غير محدثة.
class InventoryScreen extends StatefulWidget {
  const InventoryScreen({super.key, this.workspace, this.initialTab = 0});

  /// التبويب الابتدائي (0 أصناف، 1 مبيعات، 2 مشتريات، 3 ضمان).
  final int initialTab;

  /// للاختبارات والمعاينات.
  final CentralWorkspace? workspace;

  @override
  State<InventoryScreen> createState() => _InventoryScreenState();
}

class _InventoryScreenState extends State<InventoryScreen> {
  CentralInventory? _inv;
  late int _tab = widget.initialTab;

  @override
  void initState() {
    super.initState();
    final space = widget.workspace ??
        (CentralBootstrap.instance.repos == null || !AppState.i.centralMode
            ? null
            : CentralWorkspace(CentralBootstrap.instance.repos!));
    _inv = space == null ? null : CentralInventory(space);
  }

  @override
  Widget build(BuildContext context) {
    final inv = _inv;
    return Scaffold(
      body: ZBackdrop(
        child: SafeArea(
          child: ZPage(
            child: Column(children: [
              ZHeader(
                title: Tr.t('المخزون والمبيعات'),
                subtitle: Tr.t('الأصناف والفواتير والضمان — من السيرفر المركزي'),
                leading: Navigator.of(context).canPop()
                    ? IconButton(
                        icon: const Icon(Icons.arrow_back_rounded),
                        onPressed: () => Navigator.of(context).maybePop())
                    : null,
              ),
              if (inv == null)
                Expanded(
                  child: ZEmpty(
                    icon: Icons.cloud_off_rounded,
                    text: Tr.t('اربط الجهاز بالسيرفر المركزي أولاً.'),
                    hint: Tr.t('السيرفر المركزي'),
                  ),
                )
              else ...[
                ZTabs(
                  index: _tab,
                  onChanged: (i) => setState(() => _tab = i),
                  labels: [
                    Tr.t('الأصناف'),
                    Tr.t('المبيعات'),
                    Tr.t('المشتريات'),
                    Tr.t('الضمان'),
                  ],
                  icons: const [
                    Icons.inventory_2_outlined,
                    Icons.point_of_sale_rounded,
                    Icons.local_shipping_outlined,
                    Icons.verified_user_outlined,
                  ],
                ),
                Expanded(
                  child: Theme(
                    data: zForm(context),
                    child: IndexedStack(index: _tab, children: [
                      ProductsTab(inv: inv),
                      InvoicesTab(inv: inv, kind: 'sale'),
                      InvoicesTab(inv: inv, kind: 'purchase'),
                      WarrantyTab(inv: inv),
                    ]),
                  ),
                ),
              ],
              if (inv == null)
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: ZButton(Tr.t('السيرفر المركزي'),
                      icon: Icons.link_rounded,
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                          builder: (_) => const CentralConnectScreen()))),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// رسالة نجاح مع إجراء «طباعة» اختياري (قراءة فقط: لا حركة ولا تكرار).
void _toastPrint(BuildContext c, String m, PrintDoc doc) => ScaffoldMessenger.of(c)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      content: Text(m),
      action: SnackBarAction(label: Tr.t('طباعة'), onPressed: () => PrintPreviewScreen.open(c, doc))));

String _docNo(String prefix, String opId) => '$prefix-${opId.length > 6 ? opId.substring(opId.length - 6).toUpperCase() : opId}';

void _toast(BuildContext c, String m) => ScaffoldMessenger.of(c)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      content: Text(m)));

String _err(Object e) => userError(e);

/// يشغّل عملية كتابة ويعرض الخطأ بنص مفهوم؛ true عند النجاح.
Future<bool> _run(BuildContext c, Future<void> Function() op, {String? ok}) async {
  try {
    await op();
    if (c.mounted && ok != null) _toast(c, ok);
    return true;
  } catch (e) {
    if (c.mounted) _toast(c, _err(e));
    return false;
  }
}

class _Load<T> extends StatelessWidget {
  const _Load({required this.future, required this.builder, this.onRetry});
  final Future<T> future;
  final VoidCallback? onRetry;
  final Widget Function(BuildContext, T) builder;
  @override
  Widget build(BuildContext context) => FutureBuilder<T>(
        future: future,
        builder: (c, s) {
          if (s.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator(strokeWidth: 3));
          }
          if (s.hasError) {
            return ZEmpty(
              icon: Icons.cloud_off_rounded,
              text: _err(s.error!),
              hint: Tr.t('تعذّر تحميل البيانات. الكتابة متوقفة حتى تتحدث البيانات.'),
              action: onRetry == null ? null : ZButton(Tr.t('إعادة المحاولة'), icon: Icons.refresh_rounded, compact: true, onPressed: onRetry),
            );
          }
          return builder(c, s.data as T);
        },
      );
}

Widget _field(TextEditingController c, String label,
        {bool number = false, bool ltr = false, ValueChanged<String>? onChanged, Widget? suffix, int? maxLines = 1}) =>
    TextField(
      controller: c,
      maxLines: maxLines,
      keyboardType: number ? const TextInputType.numberWithOptions(decimal: true) : null,
      textDirection: ltr ? TextDirection.ltr : null,
      onChanged: onChanged,
      decoration: InputDecoration(labelText: label, suffixIcon: suffix),
    );

/// حوار بهوية ZEUS: عنوان، حقول، زر تأكيد.
Future<bool?> _dialog(BuildContext context, String title, Widget content, String okLabel,
    {IconData icon = Icons.edit_note_rounded}) {
  return showDialog<bool>(
    context: context,
    builder: (c) => Theme(
      data: zForm(c),
      child: Dialog(
        backgroundColor: Theme.of(c).colorScheme.surface,
        insetPadding: const EdgeInsets.all(20),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
            side: BorderSide(color: ZTone(c).line)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                ZIconChip(icon, size: 38),
                const SizedBox(width: 12),
                Expanded(child: Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
              ]),
              const SizedBox(height: 16),
              content,
              const SizedBox(height: 18),
              Row(children: [
                Expanded(child: ZButton(Tr.t('إلغاء'), primary: false, onPressed: () => Navigator.pop(c, false))),
                const SizedBox(width: 10),
                Expanded(flex: 2, child: ZButton(okLabel, icon: Icons.check_rounded, onPressed: () => Navigator.pop(c, true))),
              ]),
            ]),
          ),
        ),
      ),
    ),
  );
}

typedef _ProductsData = (List<Map<String, dynamic>>, Map<String, Map<String, dynamic>>);

// ─────────────── الأصناف ───────────────
class ProductsTab extends StatefulWidget {
  const ProductsTab({super.key, required this.inv});
  final CentralInventory inv;
  @override
  State<ProductsTab> createState() => _ProductsTabState();
}

enum _Level { all, low, out }

class _ProductsTabState extends State<ProductsTab> {
  final _f = ZFilterModel(defaultSort: 'name');
  late Future<_ProductsData> _data;
  Timer? _debounce;
  Future<List<Map<String, dynamic>>>? _unitHits;
  String _unitQ = '';

  @override
  void initState() {
    super.initState();
    _data = _load();
    _f.addListener(_onFilter);
  }

  // كل الأصناف تُحمَّل بصفحات (3000+ صنف) ثم تُفلتر محلياً فوراً.
  Future<_ProductsData> _load() async {
    final products = await widget.inv.products();
    final stock = await widget.inv.stock();
    return (products, {for (final s in stock) '${s['productId']}': s});
  }

  void _reload() => setState(() => _data = _load());

  void _onFilter() {
    // بحث السيريال/MAC خادمياً بعد توقف الكتابة (٤ محارف فأكثر).
    _debounce?.cancel();
    final q = _f.query.trim();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (!mounted || q == _unitQ) return;
      setState(() {
        _unitQ = q;
        _unitHits = q.length >= 4 ? widget.inv.units(q) : null;
      });
    });
    setState(() {});
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _f.dispose();
    super.dispose();
  }

  _Level _levelOf(Map<String, dynamic> p, num qty) {
    final min = _n(p['minStock']);
    if (qty <= 0) return _Level.out;
    if (min > 0 && qty <= min) return _Level.low;
    return _Level.all;
  }

  Future<void> _newProduct() async {
    final name = TextEditingController();
    final barcode = TextEditingController();
    final price = TextEditingController();
    final min = TextEditingController();
    final warranty = TextEditingController();
    var serials = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => Theme(
          data: zForm(c),
          child: Dialog(
            backgroundColor: Theme.of(c).colorScheme.surface,
            insetPadding: const EdgeInsets.all(20),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: ZTone(c).line)),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(children: [
                    const ZIconChip(Icons.add_box_outlined, size: 38),
                    const SizedBox(width: 12),
                    Text(Tr.t('صنف جديد'), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
                  ]),
                  const SizedBox(height: 16),
                  _field(name, Tr.t('اسم الصنف')),
                  const SizedBox(height: 10),
                  _field(barcode, Tr.t('الباركود'),
                      ltr: true,
                      suffix: cameraScanSupported
                          ? IconButton(
                              icon: const Icon(Icons.qr_code_scanner_rounded),
                              onPressed: () async {
                                final v = await scanBarcodeOnce(c);
                                if (v != null) set(() => barcode.text = v);
                              })
                          : null),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(child: _field(price, Tr.t('سعر البيع'), number: true)),
                    const SizedBox(width: 10),
                    Expanded(child: _field(min, Tr.t('حد التنبيه'), number: true)),
                  ]),
                  const SizedBox(height: 10),
                  _field(warranty, Tr.t('أيام الضمان'), number: true),
                  const SizedBox(height: 6),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(Tr.t('يُتتبَّع بالرقم التسلسلي'), style: const TextStyle(fontWeight: FontWeight.w700)),
                    value: serials,
                    onChanged: (v) => set(() => serials = v),
                  ),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(child: ZButton(Tr.t('إلغاء'), primary: false, onPressed: () => Navigator.pop(c, false))),
                    const SizedBox(width: 10),
                    Expanded(flex: 2, child: ZButton(Tr.t('حفظ'), icon: Icons.check_rounded, onPressed: () => Navigator.pop(c, true))),
                  ]),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
    if (ok != true || name.text.trim().isEmpty || !mounted) return;
    final saved = await _run(
        context,
        () async => widget.inv.createProduct({
              'name': name.text.trim(),
              if (barcode.text.trim().isNotEmpty) 'barcode': barcode.text.trim(),
              'salePrice': double.tryParse(price.text.trim()) ?? 0,
              'minStock': double.tryParse(min.text.trim()) ?? 0,
              if (int.tryParse(warranty.text.trim()) != null) 'warrantyDays': int.parse(warranty.text.trim()),
              'trackSerials': serials,
            }, opId: FinanceIds.next()),
        ok: Tr.t('تم حفظ الصنف'));
    if (saved) _reload();
  }

  Future<void> _receive(Map<String, dynamic> product) async {
    final qty = TextEditingController();
    final cost = TextEditingController();
    final tracked = product['trackSerials'] == true;
    List<LabelReading> units = const [];
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => Theme(
          data: zForm(c),
          child: Dialog(
            backgroundColor: Theme.of(c).colorScheme.surface,
            insetPadding: const EdgeInsets.all(20),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: ZTone(c).line)),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(children: [
                    const ZIconChip(Icons.move_to_inbox_rounded, size: 38),
                    const SizedBox(width: 12),
                    Expanded(child: Text('${Tr.t('استلام')}: ${product['name']}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
                  ]),
                  const SizedBox(height: 10),
                  Text(Tr.t('للاستلام بدون فاتورة شراء (رصيد افتتاحي). فاتورة الشراء تستلم مخزونها تلقائياً — لا تستلمها هنا مرة ثانية.'),
                      style: TextStyle(color: ZTone(c).warn, fontSize: 12.5, height: 1.4)),
                  const SizedBox(height: 12),
                  if (!tracked) ...[_field(qty, Tr.t('الكمية'), number: true), const SizedBox(height: 10)],
                  _field(cost, Tr.t('كلفة الوحدة'), number: true),
                  if (tracked) ...[
                    const SizedBox(height: 12),
                    ZButton('${Tr.t('الأرقام التسلسلية')} (${units.length})',
                        primary: false,
                        icon: Icons.qr_code_scanner_rounded,
                        onPressed: () async {
                          final r = await captureSerials(c, initial: units);
                          if (r != null) set(() => units = r);
                        }),
                  ],
                  const SizedBox(height: 18),
                  Row(children: [
                    Expanded(child: ZButton(Tr.t('إلغاء'), primary: false, onPressed: () => Navigator.pop(c, false))),
                    const SizedBox(width: 10),
                    Expanded(flex: 2, child: ZButton(Tr.t('حفظ'), icon: Icons.check_rounded, onPressed: () => Navigator.pop(c, true))),
                  ]),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final unitCost = double.tryParse(cost.text.trim());
    final quantity = double.tryParse(qty.text.trim()) ?? 0;
    if (unitCost == null || (tracked ? units.isEmpty : quantity <= 0)) {
      _toast(context, Tr.t('أكمل الكمية والكلفة'));
      return;
    }
    final opId = FinanceIds.next();
    final saved = await _run(
        context,
        () async => widget.inv.receive({
              'productId': product['id'],
              'unitCost': unitCost,
              if (tracked)
                'serials': [for (final u in units) {'serial': u.serial, if (u.mac != null) 'mac': u.mac}]
              else
                'quantity': quantity,
            }, opId: opId));
    if (!saved) return;
    if (mounted) {
      _toastPrint(
          context,
          Tr.t('تم الاستلام'),
          PrintDocs.stockReceipt(
              number: _docNo('RC', opId),
              date: DateTime.now(),
              product: '${product['name']}',
              quantity: tracked ? units.length.toDouble() : quantity,
              unitCost: unitCost,
              serials: [for (final u in units) if ((u.serial ?? '').isNotEmpty) u.serial!],
              macs: [for (final u in units) if ((u.mac ?? '').isNotEmpty) u.mac!]));
    }
    _reload();
  }

  Future<void> _count(Map<String, dynamic> product, num current) async {
    final counted = TextEditingController();
    final note = TextEditingController();
    final ok = await _dialog(
      context,
      '${Tr.t('جرد')}: ${product['name']}',
      Column(children: [
        ZCard(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            Expanded(child: ZStat(label: Tr.t('الرصيد الحالي'), value: _qty(current), color: ZTone(context).accent)),
          ]),
        ),
        const SizedBox(height: 10),
        _field(counted, Tr.t('الكمية المعدودة'), number: true),
        const SizedBox(height: 10),
        _field(note, Tr.t('سبب الجرد')),
      ]),
      Tr.t('حفظ'),
      icon: Icons.fact_check_outlined,
    );
    if (ok != true || !mounted) return;
    final value = double.tryParse(counted.text.trim());
    if (value == null || value < 0 || note.text.trim().isEmpty) {
      _toast(context, Tr.t('أدخل الكمية والسبب'));
      return;
    }
    var pending = false;
    final opId = FinanceIds.next();
    final saved = await _run(
        context,
        () async {
          final r = await widget.inv.count({
            'productId': product['id'],
            'countedQuantity': value,
            'note': note.text.trim(),
          }, opId: opId);
          pending = r['status'] == 'pending_approval';
        });
    if (!saved) return;
    if (mounted) {
      _toastPrint(
          context,
          pending ? Tr.t('سُجّل الجرد وينتظر اعتماد التسوية') : Tr.t('تم الجرد'),
          PrintDocs.countReport(
              number: _docNo('CT', opId),
              date: DateTime.now(),
              rows: [(name: '${product['name']}', recorded: current.toDouble(), counted: value, reason: note.text.trim())]));
    }
    _reload();
  }

  /// مقترحات الجرد المعلّقة: الاعتماد/الرفض يُفرض على السيرفر (inventory.adjust).
  Future<void> _proposals() async {
    final names = {for (final p in await widget.inv.products()) '${p['id']}': '${p['name']}'};
    final res = await widget.inv.countProposals(status: 'pending');
    final items = [for (final i in (res['items'] as List? ?? const [])) Map<String, dynamic>.from(i as Map)];
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dc) => AlertDialog(
        title: Text(Tr.t('مقترحات الجرد المعلّقة')),
        content: SizedBox(
          width: 420,
          child: items.isEmpty
              ? Text(Tr.t('لا توجد مقترحات معلّقة'))
              : ListView(shrinkWrap: true, children: [
                  for (final it in items)
                    ListTile(
                      title: Text(names['${it['productId']}'] ?? '${it['productId']}'),
                      subtitle: Text(Tr.p('المسجّل {0} ← المعدود {1} · {2}', ['${it['recordedQuantity']}', '${it['countedQuantity']}', '${it['reason']}'])),
                      trailing: Wrap(children: [
                        IconButton(
                          tooltip: Tr.t('اعتماد'),
                          icon: const Icon(Icons.check_circle_outline),
                          onPressed: () async {
                            Navigator.pop(dc);
                            final ok = await _run(context, () => widget.inv.decideCount('${it['id']}', true, opId: FinanceIds.next()), ok: Tr.t('تم اعتماد التسوية'));
                            if (ok) _reload();
                          },
                        ),
                        IconButton(
                          tooltip: Tr.t('رفض'),
                          icon: const Icon(Icons.cancel_outlined),
                          onPressed: () async {
                            Navigator.pop(dc);
                            await _run(context, () => widget.inv.decideCount('${it['id']}', false, opId: FinanceIds.next()), ok: Tr.t('تم رفض المقترح'));
                          },
                        ),
                      ]),
                    ),
                ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(dc), child: Text(Tr.t('إغلاق')))],
      ),
    );
  }

  Widget _dashboard(List<Map<String, dynamic>> products, Map<String, Map<String, dynamic>> stock) {
    final t = ZTone(context);
    var value = 0.0, pieces = 0.0;
    var low = 0, out = 0;
    for (final p in products) {
      final s = stock['${p['id']}'];
      final qty = _n(s?['quantity']);
      pieces += qty;
      value += qty * _n(s?['avgCost']);
      final l = _levelOf(p, qty);
      if (l == _Level.low) low++;
      if (l == _Level.out) out++;
    }
    final hero = ZCard(
      hero: true,
      padding: const EdgeInsets.all(20),
      child: Row(children: [
        Expanded(
          child: ZStat(label: Tr.t('قيمة المخزون'), value: Z.fmt(value), unit: Tr.t('د.ع'), big: true, icon: Icons.account_balance_wallet_outlined),
        ),
        const SizedBox(width: 12),
        ZIconChip(Icons.inventory_2_rounded, size: 52, color: t.accent),
      ]),
    );
    Widget tile(String label, String v, IconData icon, Color color, bool narrow, {VoidCallback? onTap}) => ZCard(
          onTap: onTap,
          padding: const EdgeInsets.all(14),
          child: Builder(builder: (c) {
            if (narrow) {
              // هاتف: الأيقونة فوق والرقم تحتها، والعنوان كاملاً بسطرين.
              return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                ZIconChip(icon, size: 32, color: color),
                const SizedBox(height: 10),
                Text(v, style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: color, fontFeatures: Z.tabular, height: 1)),
                const SizedBox(height: 4),
                Text(label, maxLines: 2, style: TextStyle(fontSize: 11.5, color: t.muted, fontWeight: FontWeight.w600, height: 1.2)),
              ]);
            }
            return Row(children: [
              ZIconChip(icon, size: 36, color: color),
              const SizedBox(width: 10),
              Expanded(child: ZStat(label: label, value: v, color: color)),
            ]);
          }),
        );
    List<Widget> mk(bool narrow) => [
      tile(Tr.t('إجمالي القطع'), _qty(pieces), Icons.layers_outlined, t.info, narrow),
      tile(Tr.t('أصناف منخفضة'), '$low', Icons.trending_down_rounded, t.warn, narrow, onTap: () => _f.setFacet('level', 'low')),
      tile(Tr.t('أصناف نافدة'), '$out', Icons.remove_shopping_cart_outlined, t.bad, narrow, onTap: () => _f.setFacet('level', 'out')),
    ];
    return LayoutBuilder(builder: (c, box) {
      final wide = box.maxWidth >= 720;
      final tiles = mk(!wide);
      if (wide) {
        return IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(flex: 4, child: hero),
            const SizedBox(width: 12),
            for (final w in tiles) ...[Expanded(flex: 2, child: w), if (w != tiles.last) const SizedBox(width: 12)],
          ]),
        );
      }
      return Column(children: [
        hero,
        const SizedBox(height: 10),
        Row(children: [
          for (var i = 0; i < tiles.length; i++) ...[Expanded(child: tiles[i]), if (i < tiles.length - 1) const SizedBox(width: 8)],
        ]),
      ]);
    });
  }

  Widget _card(Map<String, dynamic> p, Map<String, dynamic>? s) {
    final t = ZTone(context);
    final qty = _n(s?['quantity']);
    final min = _n(p['minStock']);
    final level = _levelOf(p, qty);
    final color = switch (level) { _Level.out => t.bad, _Level.low => t.warn, _ => t.ok };
    final label = switch (level) { _Level.out => Tr.t('نافد'), _Level.low => Tr.t('منخفض'), _ => Tr.t('متوفر') };
    final ratio = min > 0 ? qty / (min * 3) : (qty > 0 ? 1.0 : 0.0);
    final barcode = '${p['barcode'] ?? ''}';
    return ZCard(
      accentEdge: color,
      padding: const EdgeInsets.fromLTRB(16, 14, 14, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          ZIconChip(p['trackSerials'] == true ? Icons.router_outlined : Icons.inventory_2_outlined, size: 38, color: t.accent),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${p['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
              if (barcode.isNotEmpty)
                Text(barcode, textDirection: TextDirection.ltr, style: TextStyle(color: t.muted, fontSize: 11.5, fontFeatures: Z.tabular)),
            ]),
          ),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(Z.fmt(_n(p['salePrice'])), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16, fontFeatures: Z.tabular)),
            Text(Tr.t('د.ع'), style: TextStyle(color: t.muted, fontSize: 11)),
          ]),
        ]),
        const Spacer(),
        Row(children: [
          Text(_qty(qty), style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: color, fontFeatures: Z.tabular, height: 1)),
          const SizedBox(width: 6),
          Text(Tr.t('قطعة'), style: TextStyle(color: t.muted, fontSize: 12)),
          const SizedBox(width: 10),
          Expanded(child: ZBar(value: ratio, color: color)),
          const SizedBox(width: 10),
          ZPill(label, color: color),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: ZButton(Tr.t('استلام'), compact: true, icon: Icons.move_to_inbox_rounded, onPressed: () => _receive(p))),
          const SizedBox(width: 8),
          Expanded(child: ZButton(Tr.t('جرد'), compact: true, primary: false, icon: Icons.fact_check_outlined, onPressed: () => _count(p, qty))),
        ]),
      ]),
    );
  }

  List<Map<String, dynamic>> _apply(List<Map<String, dynamic>> all, Map<String, Map<String, dynamic>> stock) {
    final q = _f.query.trim().toLowerCase();
    final level = _f.facet('level');
    final kind = _f.facet('kind');
    final list = all.where((p) {
      final qty = _n(stock['${p['id']}']?['quantity']);
      if (level != null) {
        final l = _levelOf(p, qty);
        final key = switch (l) { _Level.out => 'out', _Level.low => 'low', _ => 'ok' };
        if (key != level) return false;
      }
      if (kind != null && (p['trackSerials'] == true ? 'serial' : 'plain') != kind) return false;
      if (q.isNotEmpty && !'${p['name']}'.toLowerCase().contains(q) && !'${p['barcode'] ?? ''}'.toLowerCase().contains(q)) {
        return false;
      }
      return true;
    }).toList();
    num qty(Map<String, dynamic> p) => _n(stock['${p['id']}']?['quantity']);
    switch (_f.sort) {
      case 'qtyAsc':
        list.sort((a, b) => qty(a).compareTo(qty(b)));
      case 'qtyDesc':
        list.sort((a, b) => qty(b).compareTo(qty(a)));
      case 'priceDesc':
        list.sort((a, b) => _n(b['salePrice']).compareTo(_n(a['salePrice'])));
      case 'priceAsc':
        list.sort((a, b) => _n(a['salePrice']).compareTo(_n(b['salePrice'])));
      default:
        list.sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
    }
    return list;
  }

  List<ZFacet> _facets(List<Map<String, dynamic>> all, Map<String, Map<String, dynamic>> stock) {
    var low = 0, out = 0, ok = 0, serial = 0;
    for (final p in all) {
      switch (_levelOf(p, _n(stock['${p['id']}']?['quantity']))) {
        case _Level.out:
          out++;
        case _Level.low:
          low++;
        case _Level.all:
          ok++;
      }
      if (p['trackSerials'] == true) serial++;
    }
    return [
      ZFacet('level', Tr.t('مستوى المخزون'), [
        if (low > 0) ZOpt('low', Tr.t('منخفض'), count: low),
        if (out > 0) ZOpt('out', Tr.t('نافد'), count: out),
        if (ok > 0) ZOpt('ok', Tr.t('متوفر'), count: ok),
      ]),
      // نوع الصنف يظهر فقط إذا وُجد النوعان فعلاً في البيانات.
      if (serial > 0 && serial < all.length)
        ZFacet('kind', Tr.t('نوع الصنف'), [
          ZOpt('serial', Tr.t('بسيريال'), count: serial),
          ZOpt('plain', Tr.t('بدون سيريال'), count: all.length - serial),
        ]),
    ];
  }

  Widget _row(Map<String, dynamic> p, Map<String, dynamic>? s) {
    final t = ZTone(context);
    final qty = _n(s?['quantity']);
    final level = _levelOf(p, qty);
    final color = switch (level) { _Level.out => t.bad, _Level.low => t.warn, _ => t.ok };
    return ZCard(
      accentEdge: color,
      radius: 16,
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text('${p['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
            Text('${Z.fmt(_n(p['salePrice']))} ${Tr.t('د.ع')}', style: TextStyle(color: t.muted, fontSize: 11.5, fontFeatures: Z.tabular)),
          ]),
        ),
        Text(_qty(qty), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: color, fontFeatures: Z.tabular)),
        IconButton(tooltip: Tr.t('استلام'), icon: Icon(Icons.move_to_inbox_rounded, size: 20, color: t.accent), onPressed: () => _receive(p)),
        IconButton(tooltip: Tr.t('جرد'), icon: Icon(Icons.fact_check_outlined, size: 20, color: t.accent), onPressed: () => _count(p, qty)),
      ]),
    );
  }

  Widget _unitSection() {
    final t = ZTone(context);
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: _unitHits,
      builder: (c, s) {
        final rows = s.data ?? const [];
        if (rows.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
          child: ZCard(
            radius: 16,
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(Tr.p('وحدات مطابقة ({0})', [rows.length]), style: TextStyle(color: t.muted, fontWeight: FontWeight.w700, fontSize: 12.5)),
              const SizedBox(height: 6),
              for (final u in rows.take(8))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(children: [
                    Expanded(child: Text('${u['serial']}', textDirection: TextDirection.ltr, style: const TextStyle(fontWeight: FontWeight.w700, fontFeatures: Z.tabular))),
                    if ('${u['mac'] ?? ''}'.isNotEmpty) Text('${u['mac']}', textDirection: TextDirection.ltr, style: TextStyle(color: t.muted, fontSize: 12)),
                    const SizedBox(width: 8),
                    ZPill('${u['status']}', color: t.info),
                  ]),
                ),
            ]),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) => _Load<_ProductsData>(
        future: _data,
        onRetry: _reload,
        builder: (c, data) {
          final (all, stock) = data;
          final products = _apply(all, stock);
          final compact = _f.compact;
          return CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                sliver: SliverToBoxAdapter(child: _dashboard(all, stock)),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
                sliver: SliverToBoxAdapter(
                  child: ZFilterBar(
                    model: _f,
                    hint: Tr.t('بحث بالاسم أو الباركود أو السيريال أو MAC'),
                    quickFacet: 'level',
                    facets: _facets(all, stock),
                    resultCount: () => _apply(all, stock).length,
                    sorts: [
                      ZSortOpt('name', Tr.t('الاسم')),
                      ZSortOpt('qtyAsc', Tr.t('الكمية: الأقل أولاً')),
                      ZSortOpt('qtyDesc', Tr.t('الكمية: الأكثر أولاً')),
                      ZSortOpt('priceDesc', Tr.t('السعر: الأعلى أولاً')),
                      ZSortOpt('priceAsc', Tr.t('السعر: الأقل أولاً')),
                    ],
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(tooltip: Tr.t('مقترحات الجرد'), icon: const Icon(Icons.fact_check_outlined), onPressed: () => _run(context, _proposals)),
                      ZButton(Tr.t('صنف'), icon: Icons.add_rounded, onPressed: _newProduct),
                    ]),
                  ),
                ),
              ),
              if (_unitHits != null) SliverToBoxAdapter(child: _unitSection()),
              if (products.isEmpty)
                SliverFillRemaining(hasScrollBody: false, child: ZEmpty(icon: Icons.inventory_2_outlined, text: Tr.t('لا أصناف'), hint: _f.active > 0 ? Tr.t('لا نتائج مطابقة للفلاتر الحالية') : null))
              else
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                  sliver: SliverLayoutBuilder(builder: (c, box) {
                    final cols = Z.columns(box.crossAxisExtent);
                    return SliverGrid(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: compact ? (cols > 1 ? cols : 1) : cols, mainAxisSpacing: compact ? 8 : 12, crossAxisSpacing: 12, mainAxisExtent: compact ? 64 : 168),
                      delegate: SliverChildBuilderDelegate(
                        (c, i) => compact ? _row(products[i], stock['${products[i]['id']}']) : _card(products[i], stock['${products[i]['id']}']),
                        childCount: products.length,
                      ),
                    );
                  }),
                ),
            ],
          );
        },
      );
}

// ─────────────── الفواتير (مبيعات/مشتريات) ───────────────
class InvoicesTab extends StatefulWidget {
  const InvoicesTab({super.key, required this.inv, required this.kind});
  final CentralInventory inv;
  final String kind; // sale | purchase
  @override
  State<InvoicesTab> createState() => _InvoicesTabState();
}

class _InvoicesTabState extends State<InvoicesTab> {
  late Future<List<Map<String, dynamic>>> _data;
  final _f = ZFilterModel(defaultSort: 'newest');
  bool get _sale => widget.kind == 'sale';

  @override
  void initState() {
    super.initState();
    _data = widget.inv.invoices(kind: widget.kind);
    _f.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _f.dispose();
    super.dispose();
  }

  DateTime? _when(Object? v) => DateTime.tryParse('$v')?.toLocal();

  /// كشف بالفواتير المعروضة (بعد الفلاتر الحالية): قراءة فقط.
  PrintDoc _statementDoc(List<Map<String, dynamic>> list) {
    var total = 0.0, paid = 0.0, due = 0.0;
    final rows = <List<String>>[];
    for (final i in list) {
      final t = _micro(i['totalMicro']), p = _micro(i['paidMicro']), d = _micro(i['dueMicro']);
      total += t; paid += p; due += d;
      final when = _when(i['createdAt']);
      rows.add([
        '${i['number'] ?? i['id']}',
        when == null ? '' : '${when.year}-${when.month.toString().padLeft(2, '0')}-${when.day.toString().padLeft(2, '0')}',
        PrintDocs.fmt(t), PrintDocs.fmt(p), PrintDocs.fmt(d),
      ]);
    }
    return PrintDocs.statement(
      number: _docNo('ST', FinanceIds.next()),
      date: DateTime.now(),
      party: _sale ? Tr.t('فواتير البيع') : Tr.t('فواتير الشراء'),
      columns: [Tr.t('الرقم'), Tr.t('التاريخ'), Tr.t('الإجمالي'), Tr.t('المدفوع'), Tr.t('المتبقي')],
      rows: rows,
      totals: [(Tr.t('الإجمالي'), PrintDocs.fmt(total)), (Tr.t('المدفوع'), PrintDocs.fmt(paid)), (Tr.t('المتبقي'), PrintDocs.fmt(due))],
    );
  }

  List<Map<String, dynamic>> _apply(List<Map<String, dynamic>> all) {
    final q = _f.query.trim().toLowerCase();
    final st = _f.facet('status');
    final per = _f.facet('period');
    final now = DateTime.now();
    final from = switch (per) {
      'today' => DateTime(now.year, now.month, now.day),
      'week' => now.subtract(const Duration(days: 7)),
      'month' => DateTime(now.year, now.month, 1),
      _ => null,
    };
    final list = all.where((i) {
      final due = _micro(i['dueMicro']);
      if (st == 'open' && due <= 0) return false;
      if (st == 'paid' && due > 0) return false;
      if (from != null) {
        final d = _when(i['createdAt']);
        if (d == null || d.isBefore(from)) return false;
      }
      if (q.isNotEmpty && !'${i['number'] ?? i['id']}'.toLowerCase().contains(q) && !'${i['partyName'] ?? i['note'] ?? ''}'.toLowerCase().contains(q)) {
        return false;
      }
      return true;
    }).toList();
    int cmpD(Map<String, dynamic> a, Map<String, dynamic> b) =>
        (_when(a['createdAt']) ?? DateTime(0)).compareTo(_when(b['createdAt']) ?? DateTime(0));
    switch (_f.sort) {
      case 'oldest':
        list.sort(cmpD);
      case 'totalDesc':
        list.sort((a, b) => _micro(b['totalMicro']).compareTo(_micro(a['totalMicro'])));
      case 'dueDesc':
        list.sort((a, b) => _micro(b['dueMicro']).compareTo(_micro(a['dueMicro'])));
      default:
        list.sort((a, b) => cmpD(b, a));
    }
    return list;
  }

  void _reload() => setState(() => _data = widget.inv.invoices(kind: widget.kind));

  Future<void> _create() async {
    final done = await Navigator.of(context).push<bool>(
        MaterialPageRoute(builder: (_) => InvoiceEditorScreen(inv: widget.inv, kind: widget.kind)));
    if (done == true) _reload();
  }

  @override
  Widget build(BuildContext context) {
    final t = ZTone(context);
    return _Load<List<Map<String, dynamic>>>(
      future: _data,
      onRetry: _reload,
      builder: (c, all) {
        final list = _apply(all);
        var total = 0.0, due = 0.0;
        for (final i in all) {
          total += _micro(i['totalMicro']);
          due += _micro(i['dueMicro']);
        }
        return CustomScrollView(slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            sliver: SliverToBoxAdapter(
              child: ZCard(
                hero: true,
                padding: const EdgeInsets.all(18),
                child: Row(children: [
                  Expanded(flex: 3, child: ZStat(label: _sale ? Tr.t('إجمالي المبيعات') : Tr.t('إجمالي المشتريات'), value: Z.fmt(total), unit: Tr.t('د.ع'), big: true)),
                  Container(width: 1, height: 52, color: t.line, margin: const EdgeInsets.symmetric(horizontal: 14)),
                  Expanded(flex: 2, child: ZStat(label: Tr.t('المتبقي'), value: Z.fmt(due), color: due > 0 ? t.warn : t.ok, unit: Tr.t('د.ع'))),
                ]),
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            sliver: SliverToBoxAdapter(
              child: ZFilterBar(
                model: _f,
                hint: Tr.t('بحث برقم الفاتورة'),
                quickFacet: 'status',
                facets: [
                  ZFacet('status', Tr.t('الحالة'), [
                    ZOpt('open', Tr.t('آجل'), count: all.where((i) => _micro(i['dueMicro']) > 0).length),
                    ZOpt('paid', Tr.t('مسدّدة'), count: all.where((i) => _micro(i['dueMicro']) <= 0).length),
                  ]),
                  ZFacet('period', Tr.t('الفترة'), [
                    ZOpt('today', Tr.t('اليوم')),
                    ZOpt('week', Tr.t('آخر 7 أيام')),
                    ZOpt('month', Tr.t('هذا الشهر')),
                  ]),
                ],
                sorts: [
                  ZSortOpt('newest', Tr.t('الأحدث')),
                  ZSortOpt('oldest', Tr.t('الأقدم')),
                  ZSortOpt('totalDesc', Tr.t('الأعلى مبلغاً')),
                  ZSortOpt('dueDesc', Tr.t('الأعلى متبقياً')),
                ],
                resultCount: () => _apply(all).length,
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(
                    tooltip: Tr.t('طباعة كشف الفواتير'),
                    icon: const Icon(Icons.print_outlined),
                    onPressed: () => PrintPreviewScreen.open(context, _statementDoc(_apply(all))),
                  ),
                  ZButton(_sale ? Tr.t('فاتورة بيع') : Tr.t('فاتورة شراء'), icon: Icons.add_rounded, onPressed: _create),
                ]),
              ),
            ),
          ),
          if (list.isEmpty)
            SliverFillRemaining(hasScrollBody: false, child: ZEmpty(icon: Icons.receipt_long_outlined, text: Tr.t('لا فواتير')))
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
              sliver: SliverLayoutBuilder(builder: (c, box) {
                final cols = Z.columns(box.crossAxisExtent);
                return SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: cols, mainAxisSpacing: 12, crossAxisSpacing: 12, mainAxisExtent: 112),
                  delegate: SliverChildBuilderDelegate((c, i) {
                    final inv = list[i];
                    final d = _micro(inv['dueMicro']);
                    return ZCard(
                      accentEdge: d > 0 ? t.warn : t.ok,
                      onTap: () async {
                        await Navigator.of(context).push(MaterialPageRoute(
                            builder: (_) => InvoiceDetailScreen(inv: widget.inv, id: '${inv['id']}')));
                        _reload();
                      },
                      child: Row(children: [
                        ZIconChip(_sale ? Icons.point_of_sale_rounded : Icons.local_shipping_outlined, size: 42, color: t.accent),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text('#${inv['number'] ?? inv['id']}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16, fontFeatures: Z.tabular)),
                            const SizedBox(height: 2),
                            Text(_day(inv['createdAt']), style: TextStyle(color: t.muted, fontSize: 12, fontFeatures: Z.tabular)),
                            const SizedBox(height: 6),
                            ZPill(d > 0 ? Tr.t('آجل') : Tr.t('مسدّدة'), color: d > 0 ? t.warn : t.ok),
                          ]),
                        ),
                        Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                          Text(Z.fmt(_micro(inv['totalMicro'])), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 19, fontFeatures: Z.tabular)),
                          Text(Tr.t('د.ع'), style: TextStyle(color: t.muted, fontSize: 11)),
                          if (d > 0) Text('${Tr.t('متبقٍ')} ${Z.fmt(d)}', style: TextStyle(color: t.warn, fontSize: 12, fontWeight: FontWeight.w700, fontFeatures: Z.tabular)),
                        ]),
                      ]),
                    );
                  }, childCount: list.length),
                );
              }),
            ),
        ]);
      },
    );
  }
}

class _Line {
  Map<String, dynamic>? product;
  final qty = TextEditingController(text: '1');
  final price = TextEditingController();
  List<LabelReading> serials = const [];
}

class InvoiceEditorScreen extends StatefulWidget {
  const InvoiceEditorScreen({super.key, required this.inv, required this.kind});
  final CentralInventory inv;
  final String kind;
  @override
  State<InvoiceEditorScreen> createState() => _InvoiceEditorScreenState();
}

class _InvoiceEditorScreenState extends State<InvoiceEditorScreen> {
  final List<_Line> _lines = [_Line()];
  final _paid = TextEditingController(text: '0');
  final _discount = TextEditingController(text: '0');
  final _note = TextEditingController();
  String _payment = 'cash';
  List<Map<String, dynamic>> _products = const [];
  List<Map<String, dynamic>> _parties = const [];
  String? _party;
  bool _busy = false;
  // معرّف العملية ثابت لهذه المسودة: إعادة الضغط بعد انقطاع لا تكرر الفاتورة.
  final String _opId = FinanceIds.next();

  bool get _sale => widget.kind == 'sale';

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    try {
      final products = await widget.inv.products();
      final parties = await widget.inv.space.read(
          '/api/v1/inventory/${_sale ? 'customers' : 'suppliers'}',
          query: {'limit': '200'});
      if (!mounted) return;
      setState(() {
        _products = products;
        _parties = [for (final p in (parties['items'] as List? ?? const [])) if (p is Map) Map<String, dynamic>.from(p)];
      });
    } catch (e) {
      if (mounted) _toast(context, _err(e));
    }
  }

  double get _subtotal => _lines.fold<double>(
      0, (s, l) => s + (double.tryParse(l.qty.text.trim()) ?? 0) * (double.tryParse(l.price.text.trim()) ?? 0));
  double get _disc => double.tryParse(_discount.text.trim()) ?? 0;
  double get _total => _subtotal - _disc;
  double get _paidAmount => double.tryParse(_paid.text.trim()) ?? 0;

  Future<void> _save() async {
    final items = <Map<String, Object?>>[];
    for (final l in _lines) {
      final p = l.product;
      if (p == null) continue;
      final tracked = p['trackSerials'] == true;
      final q = double.tryParse(l.qty.text.trim()) ?? 0;
      final price = double.tryParse(l.price.text.trim()) ?? -1;
      if (price < 0 || (!tracked && q <= 0) || (tracked && l.serials.isEmpty)) {
        _toast(context, Tr.t('أكمل أسطر الفاتورة (الكمية والسعر والأرقام التسلسلية)'));
        return;
      }
      items.add({
        'productId': p['id'],
        if (!tracked) 'quantity': q,
        'unitPrice': price,
        if (tracked) 'serials': [for (final s in l.serials) {'serial': s.serial, if (s.mac != null) 'mac': s.mac}],
      });
    }
    if (items.isEmpty) {
      _toast(context, Tr.t('أضف صنفاً واحداً على الأقل'));
      return;
    }
    final body = <String, Object?>{
      'items': items,
      if (_party != null) (_sale ? 'customerId' : 'supplierId'): _party,
      'paymentType': _payment,
      'paidAmount': _paidAmount,
      'discount': _disc,
      'note': _note.text.trim(),
    };
    setState(() => _busy = true);
    final ok = await _run(
        context,
        () async => _sale ? widget.inv.sale(body, opId: _opId) : widget.inv.purchase(body, opId: _opId),
        ok: Tr.t('تم حفظ الفاتورة'));
    if (mounted) {
      setState(() => _busy = false);
      if (ok) Navigator.pop(context, true);
    }
  }

  Widget _summary() {
    final t = ZTone(context);
    final remaining = (_total - _paidAmount).clamp(0, double.infinity).toDouble();
    Widget row(String k, String v, {Color? c, bool bold = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(children: [
            Expanded(child: Text(k, style: TextStyle(color: t.muted, fontSize: 13, fontWeight: FontWeight.w600))),
            Text(v, style: TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w700, fontSize: bold ? 17 : 14, color: c, fontFeatures: Z.tabular)),
          ]),
        );
    return ZCard(
      hero: true,
      padding: const EdgeInsets.all(18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ZStat(label: Tr.t('الإجمالي'), value: Z.fmt(_total), unit: Tr.t('د.ع'), big: true),
        const SizedBox(height: 10),
        row(Tr.t('المجموع قبل الخصم'), Z.fmt(_subtotal)),
        row(Tr.t('خصم'), '− ${Z.fmt(_disc)}'),
        Divider(color: t.line, height: 16),
        row(Tr.t('المدفوع'), Z.fmt(_paidAmount), c: t.ok),
        row(Tr.t('المتبقي'), Z.fmt(remaining), c: remaining > 0 ? t.warn : t.ok, bold: true),
        const SizedBox(height: 12),
        ZButton(Tr.t('حفظ الفاتورة'), icon: Icons.check_rounded, onPressed: _busy ? null : _save),
      ]),
    );
  }

  Widget _form() {
    final t = ZTone(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      DropdownButtonFormField<String?>(
        initialValue: _party,
        decoration: InputDecoration(labelText: _sale ? Tr.t('الزبون') : Tr.t('المورّد'), prefixIcon: const Icon(Icons.person_outline_rounded)),
        items: [
          DropdownMenuItem(value: null, child: Text(Tr.t('بدون'))),
          for (final p in _parties) DropdownMenuItem(value: '${p['id']}', child: Text('${p['name']}')),
        ],
        onChanged: (v) => setState(() => _party = v),
      ),
      ZSection(Tr.t('الأصناف'), trailing: ZButton(Tr.t('سطر'), compact: true, primary: false, icon: Icons.add_rounded, onPressed: () => setState(() => _lines.add(_Line())))),
      for (var i = 0; i < _lines.length; i++) _lineCard(i),
      ZSection(Tr.t('الدفع')),
      ZCard(
        child: Column(children: [
          Row(children: [
            Expanded(child: _field(_discount, Tr.t('خصم'), number: true, onChanged: (_) => setState(() {}))),
            const SizedBox(width: 10),
            Expanded(child: _field(_paid, Tr.t('المدفوع'), number: true, onChanged: (_) => setState(() {}))),
          ]),
          const SizedBox(height: 12),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Wrap(spacing: 8, children: [
              ZFilter(label: Tr.t('نقد'), selected: _payment == 'cash', onTap: () => setState(() => _payment = 'cash')),
              ZFilter(label: Tr.t('آجل'), selected: _payment == 'credit', onTap: () => setState(() => _payment = 'credit')),
            ]),
          ),
          const SizedBox(height: 12),
          _field(_note, Tr.t('ملاحظة')),
        ]),
      ),
      SizedBox(height: t.dark ? 24 : 24),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: ZBackdrop(
        child: SafeArea(
          child: ZPage(
            child: Theme(
              data: zForm(context),
              child: Column(children: [
                ZHeader(
                  title: _sale ? Tr.t('فاتورة بيع') : Tr.t('فاتورة شراء'),
                  subtitle: Tr.t('مراجعة الأسطر والدفع قبل الحفظ'),
                  leading: IconButton(icon: const Icon(Icons.arrow_back_rounded), onPressed: () => Navigator.maybePop(context)),
                ),
                Expanded(
                  child: LayoutBuilder(builder: (c, box) {
                    if (box.maxWidth >= 900) {
                      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Expanded(child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(16, 4, 8, 16), child: _form())),
                        SizedBox(width: 360, child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(8, 4, 16, 16), child: _summary())),
                      ]);
                    }
                    return ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 16), children: [_summary(), const SizedBox(height: 4), _form()]);
                  }),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _lineCard(int i) {
    final l = _lines[i];
    final t = ZTone(context);
    final tracked = l.product?['trackSerials'] == true;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: ZCard(
        child: Column(children: [
          Row(children: [
            ZIconChip(Icons.inventory_2_outlined, size: 34, color: t.accent),
            const SizedBox(width: 10),
            Expanded(
              child: DropdownButtonFormField<Map<String, dynamic>>(
                initialValue: l.product,
                isExpanded: true,
                decoration: InputDecoration(labelText: Tr.t('الصنف')),
                items: [for (final p in _products) DropdownMenuItem(value: p, child: Text('${p['name']}'))],
                onChanged: (p) => setState(() {
                  l.product = p;
                  l.serials = const [];
                  if (p != null && _sale && l.price.text.isEmpty) l.price.text = '${_n(p['salePrice'])}';
                }),
              ),
            ),
            if (_lines.length > 1) IconButton(icon: Icon(Icons.delete_outline_rounded, color: t.bad), onPressed: () => setState(() => _lines.removeAt(i))),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            if (!tracked) ...[Expanded(child: _field(l.qty, Tr.t('الكمية'), number: true, onChanged: (_) => setState(() {}))), const SizedBox(width: 10)],
            Expanded(child: _field(l.price, _sale ? Tr.t('سعر البيع') : Tr.t('كلفة الوحدة'), number: true, onChanged: (_) => setState(() {}))),
          ]),
          if (tracked)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: ZButton('${Tr.t('الأرقام التسلسلية')} (${l.serials.length})',
                  primary: false,
                  icon: Icons.qr_code_scanner_rounded,
                  onPressed: () async {
                    final r = await captureSerials(context, initial: l.serials);
                    if (r != null) {
                      setState(() {
                        l.serials = r;
                        l.qty.text = '${r.length}';
                      });
                    }
                  }),
            ),
        ]),
      ),
    );
  }
}

class InvoiceDetailScreen extends StatefulWidget {
  const InvoiceDetailScreen({super.key, required this.inv, required this.id});
  final CentralInventory inv;
  final String id;
  @override
  State<InvoiceDetailScreen> createState() => _InvoiceDetailScreenState();
}

class _InvoiceDetailScreenState extends State<InvoiceDetailScreen> {
  late Future<Map<String, dynamic>> _data;
  Map<String, dynamic>? _loaded;

  /// معاينة/طباعة الفاتورة: قراءة فقط، لا حركة مالية ولا مخزنية.
  void _print() {
    final d = _loaded;
    if (d == null) return;
    PrintPreviewScreen.open(context, PrintDocs.invoice(d));
  }

  Future<Map<String, dynamic>> _fetch() =>
      widget.inv.space.read('/api/v1/inventory/invoices/${Uri.encodeComponent(widget.id)}');

  @override
  void initState() {
    super.initState();
    _data = _fetch();
  }

  void _reload() => setState(() => _data = _fetch());

  Future<void> _pay(double due) async {
    final c = TextEditingController(text: '$due');
    final ok = await _dialog(context, Tr.t('تسديد على الفاتورة'), _field(c, Tr.t('المبلغ'), number: true), Tr.t('تسديد'), icon: Icons.payments_outlined);
    final amount = double.tryParse(c.text.trim());
    if (ok != true || amount == null || amount <= 0 || !mounted) return;
    final saved = await _run(
        context,
        () async => widget.inv.space.write(() => widget.inv.api.invoicePayment(widget.id, {'amount': amount}, idempotencyKey: FinanceIds.next())),
        ok: Tr.t('تم التسديد'));
    if (saved) _reload();
  }

  Future<void> _return(Map<String, dynamic> item) async {
    final c = TextEditingController(text: '1');
    final ok = await _dialog(context, '${Tr.t('إرجاع')}: ${item['name'] ?? item['productId']}', _field(c, Tr.t('الكمية'), number: true), Tr.t('إرجاع'),
        icon: Icons.assignment_return_outlined);
    final q = double.tryParse(c.text.trim());
    if (ok != true || q == null || q <= 0 || !mounted) return;
    final opId = FinanceIds.next();
    final saved = await _run(
        context,
        () async => widget.inv.returnInvoice(widget.id, {
              'items': [{'invoiceItemId': item['id'], 'quantity': q}],
            }, opId: opId));
    if (!saved) return;
    if (mounted) {
      final inv = _loaded?['invoice'];
      final unit = _micro(item['unitPriceMicro']);
      _toastPrint(
          context,
          Tr.t('تم الإرجاع'),
          PrintDocs.returnDoc(
              number: _docNo('RT', opId),
              date: DateTime.now(),
              invoiceNumber: inv is Map ? '${inv['number'] ?? widget.id}' : widget.id,
              lines: [PrintLine(name: '${item['name'] ?? item['productId']}', qty: q, unitPrice: unit, total: q * unit)]));
    }
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    final t = ZTone(context);
    return Scaffold(
      body: ZBackdrop(
        child: SafeArea(
          child: ZPage(
            maxWidth: 900,
            child: Column(children: [
              ZHeader(
                title: Tr.t('تفاصيل الفاتورة'),
                actions: [IconButton(tooltip: Tr.t('طباعة'), icon: const Icon(Icons.print_outlined), onPressed: _print)],
                leading: IconButton(icon: const Icon(Icons.arrow_back_rounded), onPressed: () => Navigator.maybePop(context)),
              ),
              Expanded(
                child: Theme(
                  data: zForm(context),
                  child: _Load<Map<String, dynamic>>(
                    future: _data,
                    onRetry: _reload,
                    builder: (c, d) {
                      _loaded = d;
                      final inv = Map<String, dynamic>.from(d['invoice'] as Map);
                      final items = [for (final i in (d['items'] as List? ?? const [])) if (i is Map) Map<String, dynamic>.from(i)];
                      final total = _micro(inv['totalMicro']);
                      final paid = _micro(inv['paidMicro']);
                      final due = _micro(inv['dueMicro']);
                      final sale = inv['kind'] == 'sale';
                      final ratio = total <= 0 ? 1.0 : paid / total;
                      return ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 28), children: [
                        ZCard(
                          hero: true,
                          padding: const EdgeInsets.all(20),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                            Row(children: [
                              Expanded(child: ZStat(label: Tr.t('الإجمالي'), value: Z.fmt(total), unit: Tr.t('د.ع'), big: true)),
                              ZPill(due > 0 ? Tr.t('آجل') : Tr.t('مسدّدة'), color: due > 0 ? t.warn : t.ok, icon: due > 0 ? Icons.schedule_rounded : Icons.check_circle_outline_rounded),
                            ]),
                            const SizedBox(height: 16),
                            ZBar(value: ratio, color: due > 0 ? t.warn : t.ok, height: 8),
                            const SizedBox(height: 14),
                            Row(children: [
                              Expanded(child: ZStat(label: Tr.t('المدفوع'), value: Z.fmt(paid), color: t.ok)),
                              Expanded(child: ZStat(label: Tr.t('المتبقي'), value: Z.fmt(due), color: due > 0 ? t.warn : t.muted)),
                              if (sale) Expanded(child: ZStat(label: Tr.t('الربح'), value: Z.fmt(_micro(inv['profitMicro'])), color: t.accent)),
                            ]),
                          ]),
                        ),
                        ZSection(Tr.t('الأصناف'), trailing: Text('${items.length}', style: TextStyle(color: t.muted, fontWeight: FontWeight.w800, fontFeatures: Z.tabular))),
                        for (final i in items)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: ZCard(
                              padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
                              child: Row(children: [
                                ZIconChip(Icons.inventory_2_outlined, size: 38, color: t.accent),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                    Text('${i['name'] ?? i['productId']}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                                    Text('× ${_qty(_n(i['quantity']))}', style: TextStyle(color: t.muted, fontSize: 12.5, fontFeatures: Z.tabular)),
                                  ]),
                                ),
                                ZButton(Tr.t('إرجاع'), compact: true, primary: false, icon: Icons.assignment_return_outlined, onPressed: () => _return(i)),
                              ]),
                            ),
                          ),
                        if (due > 0) ...[
                          const SizedBox(height: 6),
                          ZButton(Tr.t('تسديد'), icon: Icons.payments_outlined, onPressed: () => _pay(due)),
                        ],
                      ]);
                    },
                  ),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

// ─────────────── الضمان ───────────────
class WarrantyTab extends StatefulWidget {
  const WarrantyTab({super.key, required this.inv});
  final CentralInventory inv;
  @override
  State<WarrantyTab> createState() => _WarrantyTabState();
}

class _WarrantyTabState extends State<WarrantyTab> {
  late Future<List<Map<String, dynamic>>> _data;
  final _f = ZFilterModel(defaultSort: 'status');

  @override
  void initState() {
    super.initState();
    _data = widget.inv.warrantyClaims();
    _f.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _f.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> _apply(List<Map<String, dynamic>> all) {
    final q = _f.query.trim().toLowerCase();
    final st = _f.facet('status');
    final list = all.where((m) {
      if (st != null && '${m['status']}' != st) return false;
      if (q.isNotEmpty && !'${m['unitId']}'.toLowerCase().contains(q) && !'${m['note'] ?? ''}'.toLowerCase().contains(q)) return false;
      return true;
    }).toList();
    if (_f.sort == 'status') {
      list.sort((a, b) => (a['status'] == 'open' ? 0 : 1).compareTo(b['status'] == 'open' ? 0 : 1));
    } else {
      list.sort((a, b) => '${a['unitId']}'.compareTo('${b['unitId']}'));
    }
    return list;
  }

  void _reload() => setState(() => _data = widget.inv.warrantyClaims());

  Future<void> _open() async {
    final read = await captureSerials(context, expected: 1);
    if (read == null || read.isEmpty || !mounted) return;
    final note = TextEditingController();
    final ok = await _dialog(context, '${Tr.t('مطالبة ضمان')}: ${read.first.serial}', _field(note, Tr.t('وصف العطل'), maxLines: 3), Tr.t('فتح'),
        icon: Icons.verified_user_outlined);
    if (ok != true || !mounted) return;
    final saved = await _run(
        context,
        () async => widget.inv.openWarranty({'serial': read.first.serial, 'note': note.text.trim()}, opId: FinanceIds.next()),
        ok: Tr.t('فُتحت المطالبة'));
    if (saved) _reload();
  }

  Future<void> _resolve(Map<String, dynamic> claim) async {
    final t = ZTone(context);
    final status = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (s) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(Tr.t('حسم المطالبة'), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
            const SizedBox(height: 12),
            for (final (k, label, icon, color) in [
              ('repaired', Tr.t('تم الإصلاح'), Icons.build_circle_outlined, t.ok),
              ('replaced', Tr.t('تم الاستبدال'), Icons.swap_horiz_rounded, t.info),
              ('refunded', Tr.t('تم الاسترداد'), Icons.payments_outlined, t.warn),
              ('rejected', Tr.t('مرفوضة'), Icons.block_rounded, t.bad),
            ])
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: ZCard(
                  padding: const EdgeInsets.all(12),
                  onTap: () => Navigator.pop(s, k),
                  child: Row(children: [ZIconChip(icon, size: 36, color: color), const SizedBox(width: 12), Text(label, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15))]),
                ),
              ),
          ]),
        ),
      ),
    );
    if (status == null || !mounted) return;
    final saved = await _run(
        context,
        () async => widget.inv.space.write(() => widget.inv.api.resolveWarrantyClaim(
            '${claim['id']}', {'status': status, 'expectedRevision': claim['revision']},
            idempotencyKey: FinanceIds.next())),
        ok: Tr.t('تم حسم المطالبة'));
    if (saved) _reload();
  }

  (String, Color, IconData) _status(ZTone t, String s) => switch (s) {
        'open' => (Tr.t('مفتوحة'), t.warn, Icons.hourglass_top_rounded),
        'repaired' => (Tr.t('تم الإصلاح'), t.ok, Icons.build_circle_outlined),
        'replaced' => (Tr.t('تم الاستبدال'), t.info, Icons.swap_horiz_rounded),
        'refunded' => (Tr.t('تم الاسترداد'), t.warn, Icons.payments_outlined),
        'rejected' => (Tr.t('مرفوضة'), t.bad, Icons.block_rounded),
        _ => (s, t.muted, Icons.help_outline_rounded),
      };

  @override
  Widget build(BuildContext context) {
    final t = ZTone(context);
    return _Load<List<Map<String, dynamic>>>(
      future: _data,
      onRetry: _reload,
      builder: (c, all) {
        final open = all.where((m) => m['status'] == 'open').length;
        final list = _apply(all);
        final statuses = <String, int>{};
        for (final m in all) {
          statuses['${m['status']}'] = (statuses['${m['status']}'] ?? 0) + 1;
        }
        return CustomScrollView(slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            sliver: SliverToBoxAdapter(
              child: ZCard(
                hero: true,
                padding: const EdgeInsets.all(18),
                child: Row(children: [
                  Expanded(child: ZStat(label: Tr.t('مطالبات مفتوحة'), value: '$open', big: true, color: open > 0 ? t.warn : t.ok, icon: Icons.verified_user_outlined)),
                  Expanded(child: ZStat(label: Tr.t('إجمالي المطالبات'), value: '${all.length}')),
                  ZButton(Tr.t('مطالبة'), icon: Icons.add_rounded, onPressed: _open),
                ]),
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            sliver: SliverToBoxAdapter(
              child: ZFilterBar(
                model: _f,
                hint: Tr.t('بحث بالسيريال أو الملاحظة'),
                quickFacet: 'status',
                facets: [
                  // الحالات الموجودة فعلاً في البيانات فقط.
                  ZFacet('status', Tr.t('الحالة'), [
                    for (final e in statuses.entries) ZOpt(e.key, _status(t, e.key).$1, count: e.value),
                  ]),
                ],
                sorts: [
                  ZSortOpt('status', Tr.t('المفتوحة أولاً')),
                  ZSortOpt('serial', Tr.t('السيريال')),
                ],
                resultCount: () => _apply(all).length,
              ),
            ),
          ),
          if (list.isEmpty)
            SliverFillRemaining(hasScrollBody: false, child: ZEmpty(icon: Icons.verified_user_outlined, text: Tr.t('لا مطالبات')))
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              sliver: SliverLayoutBuilder(builder: (c, box) {
                final cols = Z.columns(box.crossAxisExtent);
                return SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: cols, mainAxisSpacing: 12, crossAxisSpacing: 12, mainAxisExtent: 112),
                  delegate: SliverChildBuilderDelegate((c, i) {
                    final m = list[i];
                    final (label, color, icon) = _status(t, '${m['status']}');
                    final isOpen = m['status'] == 'open';
                    return ZCard(
                      accentEdge: color,
                      onTap: isOpen ? () => _resolve(m) : null,
                      child: Row(children: [
                        ZIconChip(icon, size: 42, color: color),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text('${m['unitId']}', textDirection: TextDirection.ltr, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15, fontFeatures: Z.tabular)),
                            if ('${m['note'] ?? ''}'.isNotEmpty) Text('${m['note']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: t.muted, fontSize: 12.5)),
                          ]),
                        ),
                        Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                          Row(mainAxisSize: MainAxisSize.min, children: [
                            InkWell(
                              onTap: () => PrintPreviewScreen.open(
                                  c,
                                  PrintDocs.warrantyReceipt(
                                      number: '${m['id']}'.length > 8 ? '${m['id']}'.substring('${m['id']}'.length - 8).toUpperCase() : '${m['id']}',
                                      date: DateTime.tryParse('${m['openedAt']}')?.toLocal() ?? DateTime.now(),
                                      serial: '${m['unitId']}',
                                      product: m['invoiceId'] == null ? '-' : '${Tr.t('فاتورة')} ${m['invoiceId']}',
                                      status: label,
                                      note: '${m['note'] ?? ''}')),
                              child: Padding(padding: const EdgeInsets.all(4), child: Icon(Icons.print_outlined, size: 18, color: t.muted)),
                            ),
                            ZPill(label, color: color),
                          ]),
                          if (isOpen) Padding(padding: const EdgeInsets.only(top: 6), child: Text(Tr.t('اضغط للحسم'), style: TextStyle(color: t.muted, fontSize: 11))),
                        ]),
                      ]),
                    );
                  }, childCount: list.length),
                );
              }),
            ),
        ]);
      },
    );
  }
}
