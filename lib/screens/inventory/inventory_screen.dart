import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show NumberFormat;

import '../../core/i18n.dart';
import '../../services/app_state.dart';
import '../../services/central/central_bootstrap.dart';
import '../../services/central/central_workspace.dart';
import '../../services/finance/finance_ids.dart';
import '../../services/label_parser.dart';
import '../../widgets/finance_surface.dart';
import '../central_connect_screen.dart';
import 'scan_capture_screen.dart';

String _money(num v) =>
    '${NumberFormat('#,###', 'en').format(v)} ${Tr.t('د.ع')}';
double _micro(Object? v) => ((v as num?) ?? 0) / 1000000;
num _n(Object? v) => (v as num?) ?? 0;

/// المخزون والمبيعات والمشتريات والجرد والمرتجعات والضمان.
/// مكونات وألوان التطبيق الأصلية (FinanceSurface والثيم الحالي)؛ كل كتابة عبر
/// السيرفر المركزي بمعرّف تكرار، وتتوقف مع بيانات غير محدثة.
class InventoryScreen extends StatefulWidget {
  const InventoryScreen({super.key, this.workspace});

  /// للاختبارات.
  final CentralWorkspace? workspace;

  @override
  State<InventoryScreen> createState() => _InventoryScreenState();
}

class _InventoryScreenState extends State<InventoryScreen> {
  CentralInventory? _inv;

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
    if (inv == null) {
      return Scaffold(
        appBar:
            AppBar(title: Text(Tr.t('المخزون والمبيعات')), centerTitle: true),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(Tr.t('اربط الجهاز بالسيرفر المركزي أولاً.'),
                  textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const CentralConnectScreen())),
                child: Text(Tr.t('السيرفر المركزي')),
              ),
            ]),
          ),
        ),
      );
    }
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: Text(Tr.t('المخزون والمبيعات')),
          centerTitle: true,
          bottom: TabBar(isScrollable: true, tabs: [
            Tab(text: Tr.t('الأصناف')),
            Tab(text: Tr.t('المبيعات')),
            Tab(text: Tr.t('المشتريات')),
            Tab(text: Tr.t('الضمان')),
          ]),
        ),
        body: Theme(
          data: financeFormTheme(context),
          child: TabBarView(children: [
            ProductsTab(inv: inv),
            InvoicesTab(inv: inv, kind: 'sale'),
            InvoicesTab(inv: inv, kind: 'purchase'),
            WarrantyTab(inv: inv),
          ]),
        ),
      ),
    );
  }
}

void _toast(BuildContext c, String m) => ScaffoldMessenger.of(c)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(m)));

String _err(Object e) => e is StateError ? e.message : '$e';

/// يشغّل عملية كتابة ويعرض الخطأ بنص مفهوم؛ true عند النجاح.
Future<bool> _run(BuildContext c, Future<void> Function() op,
    {String? ok}) async {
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
  const _Load({required this.future, required this.builder});
  final Future<T> future;
  final Widget Function(BuildContext, T) builder;
  @override
  Widget build(BuildContext context) => FutureBuilder<T>(
        future: future,
        builder: (c, s) {
          if (s.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (s.hasError) {
            return Center(
                child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(_err(s.error!), textAlign: TextAlign.center)));
          }
          return builder(c, s.data as T);
        },
      );
}

typedef _ProductsData = (
  List<Map<String, dynamic>>,
  Map<String, Map<String, dynamic>>
);

// ─────────────── الأصناف ───────────────
class ProductsTab extends StatefulWidget {
  const ProductsTab({super.key, required this.inv});
  final CentralInventory inv;
  @override
  State<ProductsTab> createState() => _ProductsTabState();
}

class _ProductsTabState extends State<ProductsTab> {
  final _q = TextEditingController();
  late Future<_ProductsData> _data;

  @override
  void initState() {
    super.initState();
    _data = _load();
  }

  Future<_ProductsData> _load() async {
    final products = await widget.inv.products(query: _q.text);
    final stock = await widget.inv.stock();
    return (products, {for (final s in stock) '${s['productId']}': s});
  }

  void _reload() => setState(() => _data = _load());

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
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
        builder: (c, set) => AlertDialog(
          title: Text(Tr.t('صنف جديد')),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                  controller: name,
                  decoration: InputDecoration(labelText: Tr.t('اسم الصنف'))),
              const SizedBox(height: 8),
              TextField(
                controller: barcode,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                  labelText: Tr.t('الباركود'),
                  suffixIcon: cameraScanSupported
                      ? IconButton(
                          icon: const Icon(Icons.qr_code_scanner_rounded),
                          onPressed: () async {
                            final v = await scanBarcodeOnce(c);
                            if (v != null) set(() => barcode.text = v);
                          })
                      : null,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                  controller: price,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: Tr.t('سعر البيع'))),
              const SizedBox(height: 8),
              TextField(
                  controller: min,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: Tr.t('حد التنبيه'))),
              const SizedBox(height: 8),
              TextField(
                  controller: warranty,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: Tr.t('أيام الضمان'))),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(Tr.t('يُتتبَّع بالرقم التسلسلي')),
                value: serials,
                onChanged: (v) => set(() => serials = v),
              ),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: Text(Tr.t('إلغاء'))),
            FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: Text(Tr.t('حفظ'))),
          ],
        ),
      ),
    );
    if (ok != true || name.text.trim().isEmpty || !mounted) return;
    final saved = await _run(
        context,
        () async => widget.inv.createProduct({
              'name': name.text.trim(),
              if (barcode.text.trim().isNotEmpty)
                'barcode': barcode.text.trim(),
              'salePrice': double.tryParse(price.text.trim()) ?? 0,
              'minStock': double.tryParse(min.text.trim()) ?? 0,
              if (int.tryParse(warranty.text.trim()) != null)
                'warrantyDays': int.parse(warranty.text.trim()),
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
        builder: (c, set) => AlertDialog(
          title: Text('${Tr.t('استلام')}: ${product['name']}'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            if (!tracked)
              TextField(
                  controller: qty,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: Tr.t('الكمية'))),
            TextField(
                controller: cost,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(labelText: Tr.t('كلفة الوحدة'))),
            if (tracked) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                icon: const Icon(Icons.qr_code_scanner_rounded),
                label: Text('${Tr.t('الأرقام التسلسلية')} (${units.length})'),
                onPressed: () async {
                  final r = await captureSerials(c, initial: units);
                  if (r != null) set(() => units = r);
                },
              ),
            ],
          ]),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: Text(Tr.t('إلغاء'))),
            FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: Text(Tr.t('حفظ'))),
          ],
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
    final saved = await _run(
        context,
        () async => widget.inv.receive({
              'productId': product['id'],
              'unitCost': unitCost,
              if (tracked)
                'serials': [
                  for (final u in units)
                    {'serial': u.serial, if (u.mac != null) 'mac': u.mac}
                ]
              else
                'quantity': quantity,
            }, opId: FinanceIds.next()),
        ok: Tr.t('تم الاستلام'));
    if (saved) _reload();
  }

  Future<void> _count(Map<String, dynamic> product, num current) async {
    final counted = TextEditingController();
    final note = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('${Tr.t('جرد')}: ${product['name']}'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('${Tr.t('الرصيد الحالي')}: $current'),
          TextField(
              controller: counted,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: Tr.t('الكمية المعدودة'))),
          TextField(
              controller: note,
              decoration: InputDecoration(labelText: Tr.t('سبب الجرد'))),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: Text(Tr.t('إلغاء'))),
          FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(Tr.t('حفظ'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final value = double.tryParse(counted.text.trim());
    if (value == null || value < 0 || note.text.trim().isEmpty) {
      _toast(context, Tr.t('أدخل الكمية والسبب'));
      return;
    }
    final saved = await _run(
        context,
        () async => widget.inv.count({
              'productId': product['id'],
              'countedQuantity': value,
              'note': note.text.trim(),
            }, opId: FinanceIds.next()),
        ok: Tr.t('تم الجرد'));
    if (saved) _reload();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.transparent,
        floatingActionButton: FloatingActionButton.extended(
          onPressed: _newProduct,
          icon: const Icon(Icons.add_rounded),
          label: Text(Tr.t('صنف')),
        ),
        body: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: TextField(
              controller: _q,
              decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search_rounded),
                  hintText: Tr.t('بحث بالاسم أو الباركود')),
              onSubmitted: (_) => _reload(),
            ),
          ),
          Expanded(
            child: _Load<_ProductsData>(
              future: _data,
              builder: (c, data) {
                final (products, stock) = data;
                if (products.isEmpty) {
                  return Center(child: Text(Tr.t('لا أصناف')));
                }
                return ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 90),
                  itemCount: products.length,
                  separatorBuilder: (context, index) => const SizedBox(height: 8),
                  itemBuilder: (c, i) {
                    final p = products[i];
                    final qty = _n(stock['${p['id']}']?['quantity']);
                    final minStock = _n(p['minStock']);
                    final low = minStock > 0 && qty <= minStock;
                    final barcode = '${p['barcode'] ?? ''}';
                    return FinanceSurface(
                      onTap: () => showModalBottomSheet<void>(
                        context: context,
                        builder: (s) => SafeArea(
                          child:
                              Column(mainAxisSize: MainAxisSize.min, children: [
                            ListTile(
                              leading: const Icon(Icons.move_to_inbox_rounded),
                              title: Text(Tr.t('استلام')),
                              onTap: () {
                                Navigator.pop(s);
                                _receive(p);
                              },
                            ),
                            ListTile(
                              leading: const Icon(Icons.fact_check_outlined),
                              title: Text(Tr.t('جرد')),
                              onTap: () {
                                Navigator.pop(s);
                                _count(p, qty);
                              },
                            ),
                          ]),
                        ),
                      ),
                      child: Row(children: [
                        Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('${p['name']}',
                                    style: const TextStyle(
                                        fontWeight: FontWeight.w800)),
                                Text(
                                    '${_money(_n(p['salePrice']))}'
                                    '${barcode.isEmpty ? '' : ' · $barcode'}',
                                    style:
                                        Theme.of(context).textTheme.bodySmall),
                              ]),
                        ),
                        Text('$qty',
                            style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w900,
                                color: low
                                    ? Theme.of(context).colorScheme.error
                                    : null)),
                      ]),
                    );
                  },
                );
              },
            ),
          ),
        ]),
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

  @override
  void initState() {
    super.initState();
    _data = widget.inv.invoices(kind: widget.kind);
  }

  void _reload() =>
      setState(() => _data = widget.inv.invoices(kind: widget.kind));

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.transparent,
        floatingActionButton: FloatingActionButton.extended(
          onPressed: () async {
            final done = await Navigator.of(context).push<bool>(
                MaterialPageRoute(
                    builder: (_) => InvoiceEditorScreen(
                        inv: widget.inv, kind: widget.kind)));
            if (done == true) _reload();
          },
          icon: const Icon(Icons.add_rounded),
          label: Text(widget.kind == 'sale'
              ? Tr.t('فاتورة بيع')
              : Tr.t('فاتورة شراء')),
        ),
        body: _Load<List<Map<String, dynamic>>>(
          future: _data,
          builder: (c, list) => list.isEmpty
              ? Center(child: Text(Tr.t('لا فواتير')))
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 90),
                  itemCount: list.length,
                  separatorBuilder: (context, index) => const SizedBox(height: 8),
                  itemBuilder: (c, i) {
                    final inv = list[i];
                    final due = _micro(inv['dueMicro']);
                    return FinanceSurface(
                      onTap: () async {
                        await Navigator.of(context).push(MaterialPageRoute(
                            builder: (_) => InvoiceDetailScreen(
                                inv: widget.inv, id: '${inv['id']}')));
                        _reload();
                      },
                      child: Row(children: [
                        Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('#${inv['number'] ?? inv['id']}',
                                    style: const TextStyle(
                                        fontWeight: FontWeight.w800)),
                                Text(
                                    '${inv['createdAt'] ?? ''}'
                                        .split('T')
                                        .first,
                                    style:
                                        Theme.of(context).textTheme.bodySmall),
                              ]),
                        ),
                        Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(_money(_micro(inv['totalMicro'])),
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w900)),
                              if (due > 0)
                                Text('${Tr.t('متبقٍ')} ${_money(due)}',
                                    style: TextStyle(
                                        color:
                                            Theme.of(context).colorScheme.error,
                                        fontSize: 12)),
                            ]),
                      ]),
                    );
                  },
                ),
        ),
      );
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
        _parties = [
          for (final p in (parties['items'] as List? ?? const []))
            if (p is Map) Map<String, dynamic>.from(p)
        ];
      });
    } catch (e) {
      if (mounted) _toast(context, _err(e));
    }
  }

  double get _subtotal => _lines.fold<double>(
      0,
      (s, l) =>
          s +
          (double.tryParse(l.qty.text.trim()) ?? 0) *
              (double.tryParse(l.price.text.trim()) ?? 0));

  Future<void> _save() async {
    final items = <Map<String, Object?>>[];
    for (final l in _lines) {
      final p = l.product;
      if (p == null) continue;
      final tracked = p['trackSerials'] == true;
      final q = double.tryParse(l.qty.text.trim()) ?? 0;
      final price = double.tryParse(l.price.text.trim()) ?? -1;
      if (price < 0 || (!tracked && q <= 0) || (tracked && l.serials.isEmpty)) {
        _toast(context,
            Tr.t('أكمل أسطر الفاتورة (الكمية والسعر والأرقام التسلسلية)'));
        return;
      }
      items.add({
        'productId': p['id'],
        if (!tracked) 'quantity': q,
        'unitPrice': price,
        if (tracked)
          'serials': [
            for (final s in l.serials)
              {'serial': s.serial, if (s.mac != null) 'mac': s.mac}
          ],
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
      'paidAmount': double.tryParse(_paid.text.trim()) ?? 0,
      'discount': double.tryParse(_discount.text.trim()) ?? 0,
      'note': _note.text.trim(),
    };
    setState(() => _busy = true);
    final ok = await _run(
        context,
        () async => _sale
            ? widget.inv.sale(body, opId: _opId)
            : widget.inv.purchase(body, opId: _opId),
        ok: Tr.t('تم حفظ الفاتورة'));
    if (mounted) {
      setState(() => _busy = false);
      if (ok) Navigator.pop(context, true);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
            title: Text(_sale ? Tr.t('فاتورة بيع') : Tr.t('فاتورة شراء')),
            centerTitle: true),
        body: Theme(
          data: financeFormTheme(context),
          child: ListView(padding: const EdgeInsets.all(16), children: [
            DropdownButtonFormField<String?>(
              initialValue: _party,
              decoration: InputDecoration(
                  labelText: _sale ? Tr.t('الزبون') : Tr.t('المورّد')),
              items: [
                DropdownMenuItem(value: null, child: Text(Tr.t('بدون'))),
                for (final p in _parties)
                  DropdownMenuItem(
                      value: '${p['id']}', child: Text('${p['name']}')),
              ],
              onChanged: (v) => setState(() => _party = v),
            ),
            const SizedBox(height: 12),
            for (var i = 0; i < _lines.length; i++) _lineCard(i),
            OutlinedButton.icon(
              onPressed: () => setState(() => _lines.add(_Line())),
              icon: const Icon(Icons.add_rounded),
              label: Text(Tr.t('سطر')),
            ),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                  child: TextField(
                      controller: _discount,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(labelText: Tr.t('خصم')))),
              const SizedBox(width: 8),
              Expanded(
                  child: DropdownButtonFormField<String>(
                initialValue: _payment,
                decoration: InputDecoration(labelText: Tr.t('طريقة الدفع')),
                items: [
                  DropdownMenuItem(value: 'cash', child: Text(Tr.t('نقد'))),
                  DropdownMenuItem(value: 'credit', child: Text(Tr.t('آجل'))),
                ],
                onChanged: (v) => setState(() => _payment = v ?? 'cash'),
              )),
            ]),
            const SizedBox(height: 8),
            TextField(
                controller: _paid,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(labelText: Tr.t('المدفوع'))),
            const SizedBox(height: 8),
            TextField(
                controller: _note,
                decoration: InputDecoration(labelText: Tr.t('ملاحظة'))),
            const SizedBox(height: 12),
            FinanceSurface(
              child: Row(children: [
                Expanded(child: Text(Tr.t('الإجمالي'))),
                Text(
                    _money(_subtotal -
                        (double.tryParse(_discount.text.trim()) ?? 0)),
                    style: const TextStyle(
                        fontWeight: FontWeight.w900, fontSize: 18)),
              ]),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _busy ? null : _save,
              icon: const Icon(Icons.check_rounded),
              label: Text(Tr.t('حفظ الفاتورة')),
            ),
          ]),
        ),
      );

  Widget _lineCard(int i) {
    final l = _lines[i];
    final tracked = l.product?['trackSerials'] == true;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: FinanceSurface(
        child: Column(children: [
          DropdownButtonFormField<Map<String, dynamic>>(
            initialValue: l.product,
            isExpanded: true,
            decoration: InputDecoration(labelText: Tr.t('الصنف')),
            items: [
              for (final p in _products)
                DropdownMenuItem(value: p, child: Text('${p['name']}')),
            ],
            onChanged: (p) => setState(() {
              l.product = p;
              l.serials = const [];
              if (p != null && _sale && l.price.text.isEmpty) {
                l.price.text = '${_n(p['salePrice'])}';
              }
            }),
          ),
          const SizedBox(height: 8),
          Row(children: [
            if (!tracked)
              Expanded(
                  child: TextField(
                      controller: l.qty,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(labelText: Tr.t('الكمية')))),
            if (!tracked) const SizedBox(width: 8),
            Expanded(
                child: TextField(
                    controller: l.price,
                    keyboardType: TextInputType.number,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                        labelText:
                            _sale ? Tr.t('سعر البيع') : Tr.t('كلفة الوحدة')))),
            if (_lines.length > 1)
              IconButton(
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => setState(() => _lines.removeAt(i))),
          ]),
          if (tracked)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                icon: const Icon(Icons.qr_code_scanner_rounded),
                label:
                    Text('${Tr.t('الأرقام التسلسلية')} (${l.serials.length})'),
                onPressed: () async {
                  final r = await captureSerials(context, initial: l.serials);
                  if (r != null) {
                    setState(() {
                      l.serials = r;
                      l.qty.text = '${r.length}';
                    });
                  }
                },
              ),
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

  Future<Map<String, dynamic>> _fetch() => widget.inv.space.read(
      '/api/v1/inventory/invoices/${Uri.encodeComponent(widget.id)}');

  @override
  void initState() {
    super.initState();
    _data = _fetch();
  }

  void _reload() => setState(() => _data = _fetch());

  Future<void> _pay(double due) async {
    final c = TextEditingController(text: '$due');
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(Tr.t('تسديد على الفاتورة')),
        content: TextField(
            controller: c,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(labelText: Tr.t('المبلغ'))),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: Text(Tr.t('إلغاء'))),
          FilledButton(
              onPressed: () => Navigator.pop(d, true),
              child: Text(Tr.t('تسديد'))),
        ],
      ),
    );
    final amount = double.tryParse(c.text.trim());
    if (ok != true || amount == null || amount <= 0 || !mounted) return;
    final saved = await _run(
        context,
        () async => widget.inv.space.write(() => widget.inv.api.invoicePayment(
            widget.id, {'amount': amount},
            idempotencyKey: FinanceIds.next())),
        ok: Tr.t('تم التسديد'));
    if (saved) _reload();
  }

  Future<void> _return(Map<String, dynamic> item) async {
    final c = TextEditingController(text: '1');
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('${Tr.t('إرجاع')}: ${item['name'] ?? item['productId']}'),
        content: TextField(
            controller: c,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(labelText: Tr.t('الكمية'))),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: Text(Tr.t('إلغاء'))),
          FilledButton(
              onPressed: () => Navigator.pop(d, true),
              child: Text(Tr.t('إرجاع'))),
        ],
      ),
    );
    final q = double.tryParse(c.text.trim());
    if (ok != true || q == null || q <= 0 || !mounted) return;
    final saved = await _run(
        context,
        () async => widget.inv.returnInvoice(widget.id, {
              'items': [
                {'invoiceItemId': item['id'], 'quantity': q}
              ],
            }, opId: FinanceIds.next()),
        ok: Tr.t('تم الإرجاع'));
    if (saved) _reload();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(Tr.t('تفاصيل الفاتورة')), centerTitle: true),
        body: Theme(
          data: financeFormTheme(context),
          child: _Load<Map<String, dynamic>>(
            future: _data,
            builder: (c, d) {
              final inv = Map<String, dynamic>.from(d['invoice'] as Map);
              final items = [
                for (final i in (d['items'] as List? ?? const []))
                  if (i is Map) Map<String, dynamic>.from(i)
              ];
              final due = _micro(inv['dueMicro']);
              return ListView(padding: const EdgeInsets.all(16), children: [
                FinanceSurface(
                  child: Column(children: [
                    _kv(Tr.t('الإجمالي'), _money(_micro(inv['totalMicro']))),
                    _kv(Tr.t('المدفوع'), _money(_micro(inv['paidMicro']))),
                    _kv(Tr.t('المتبقي'), _money(due)),
                    if (inv['kind'] == 'sale')
                      _kv(Tr.t('الربح'), _money(_micro(inv['profitMicro']))),
                  ]),
                ),
                const SizedBox(height: 12),
                for (final i in items)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: FinanceSurface(
                      child: Row(children: [
                        Expanded(
                            child: Text(
                                '${i['name'] ?? i['productId']} × ${_n(i['quantity'])}')),
                        IconButton(
                          tooltip: Tr.t('إرجاع'),
                          icon: const Icon(Icons.assignment_return_outlined),
                          onPressed: () => _return(i),
                        ),
                      ]),
                    ),
                  ),
                if (due > 0)
                  FilledButton.icon(
                    onPressed: () => _pay(due),
                    icon: const Icon(Icons.payments_outlined),
                    label: Text(Tr.t('تسديد')),
                  ),
              ]);
            },
          ),
        ),
      );

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          Expanded(child: Text(k)),
          Text(v, style: const TextStyle(fontWeight: FontWeight.w800)),
        ]),
      );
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

  @override
  void initState() {
    super.initState();
    _data = widget.inv.warrantyClaims();
  }

  void _reload() => setState(() => _data = widget.inv.warrantyClaims());

  Future<void> _open() async {
    final read = await captureSerials(context, expected: 1);
    if (read == null || read.isEmpty || !mounted) return;
    final note = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('${Tr.t('مطالبة ضمان')}: ${read.first.serial}'),
        content: TextField(
            controller: note,
            decoration: InputDecoration(labelText: Tr.t('وصف العطل'))),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: Text(Tr.t('إلغاء'))),
          FilledButton(
              onPressed: () => Navigator.pop(d, true),
              child: Text(Tr.t('فتح'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final saved = await _run(
        context,
        () async => widget.inv.openWarranty(
            {'serial': read.first.serial, 'note': note.text.trim()},
            opId: FinanceIds.next()),
        ok: Tr.t('فُتحت المطالبة'));
    if (saved) _reload();
  }

  Future<void> _resolve(Map<String, dynamic> claim) async {
    final status = await showModalBottomSheet<String>(
      context: context,
      builder: (s) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final (k, label) in [
            ('repaired', Tr.t('تم الإصلاح')),
            ('replaced', Tr.t('تم الاستبدال')),
            ('refunded', Tr.t('تم الاسترداد')),
            ('rejected', Tr.t('مرفوضة')),
          ])
            ListTile(title: Text(label), onTap: () => Navigator.pop(s, k)),
        ]),
      ),
    );
    if (status == null || !mounted) return;
    final saved = await _run(
        context,
        () async => widget.inv.space.write(() => widget.inv.api
                .resolveWarrantyClaim('${claim['id']}', {
              'status': status,
              'expectedRevision': claim['revision']
            }, idempotencyKey: FinanceIds.next())),
        ok: Tr.t('تم حسم المطالبة'));
    if (saved) _reload();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.transparent,
        floatingActionButton: FloatingActionButton.extended(
          onPressed: _open,
          icon: const Icon(Icons.add_rounded),
          label: Text(Tr.t('مطالبة')),
        ),
        body: _Load<List<Map<String, dynamic>>>(
          future: _data,
          builder: (c, list) => list.isEmpty
              ? Center(child: Text(Tr.t('لا مطالبات')))
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 90),
                  itemCount: list.length,
                  separatorBuilder: (context, index) => const SizedBox(height: 8),
                  itemBuilder: (c, i) {
                    final m = list[i];
                    final open = m['status'] == 'open';
                    return FinanceSurface(
                      onTap: open ? () => _resolve(m) : null,
                      child: Row(children: [
                        Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('${m['unitId']}',
                                      textDirection: TextDirection.ltr,
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w800)),
                                  if ('${m['note'] ?? ''}'.isNotEmpty)
                                    Text('${m['note']}'),
                                ])),
                        Text(open ? Tr.t('مفتوحة') : '${m['status']}'),
                      ]),
                    );
                  },
                ),
        ),
      );
}
