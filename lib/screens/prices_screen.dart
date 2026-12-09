import 'package:flutter/material.dart';
import '../core/i18n.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../widgets/smart_amount_field.dart';
import '../services/app_state.dart';
import '../core/semantic_colors.dart';

/// شاشة الأسعار: اللوحات (المشروع الوطني / يدوي) ثم باقات كل لوحة بسعر البيع والتكلفة والربح.
const _kBlue = Color(0xFF0D47A1);
final _money = NumberFormat('#,##0', 'en');

class _Plan {
  final String name;
  final String panel; // national | manual
  final String desc;
  final int subs;
  final bool custom;
  _Plan(this.name, this.panel, this.desc, this.subs, this.custom);
}

Map<String, dynamic> _map(String key) {
  final v = AppState.i.settings[key];
  return v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
}

List<Map<String, dynamic>> _customPlans() {
  final v = AppState.i.settings['customPlans'];
  return v is List
      ? v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
      : <Map<String, dynamic>>[];
}

String _planOf(Map<String, dynamic> item) {
  final bundle = item['bundle'];
  if (bundle is Map) {
    return '${bundle['displayValue'] ?? bundle['name'] ?? ''}'.trim();
  }
  return '${bundle ?? item['subscriptionName'] ?? item['package'] ?? ''}'
      .trim();
}

List<_Plan> _allPlans() {
  final counts = <String, int>{};
  for (final s in AppState.i.subs) {
    final n = _planOf(s);
    if (n.isNotEmpty) counts[n] = (counts[n] ?? 0) + 1;
  }
  final out = <_Plan>[];
  final custom = _customPlans();
  final customNames = custom.map((e) => '${e['name']}').toSet();
  final hidden = AppState.i.settings['hiddenPlans'] is List
      ? (AppState.i.settings['hiddenPlans'] as List).map((e) => '$e').toSet()
      : <String>{};
  for (final e in counts.entries) {
    if (customNames.contains(e.key) || hidden.contains(e.key)) continue;
    out.add(_Plan(e.key, 'national', '', e.value, false));
  }
  for (final e in custom) {
    final n = '${e['name']}';
    out.add(_Plan(n, '${e['panel'] ?? 'manual'}', '${e['desc'] ?? ''}',
        counts[n] ?? 0, true));
  }
  out.sort((a, b) => a.name.compareTo(b.name));
  return out;
}

double _price(String plan) => AppState.i.planPrice(plan);

double _cost(String plan) {
  final c = _map('planCosts')[plan];
  return c is num ? c.toDouble() : double.tryParse('${c ?? ''}') ?? 0;
}

String _panelName(String p) => p == 'national' ? 'المشروع الوطني' : 'يدوي (عام)';

Future<void> _savePlan({
  required String name,
  String? oldName,
  required String panel,
  required String desc,
  required double price,
  required double cost,
  bool asCustom = false,
}) async {
  final st = AppState.i;
  final prices = _map('prices');
  final costs = _map('planCosts');
  if (oldName != null && oldName != name) {
    prices.remove(oldName);
    costs.remove(oldName);
  }
  prices[name] = price;
  costs[name] = cost;
  await st.setSetting('prices', prices);
  await st.setSetting('planCosts', costs);
  if (asCustom) {
    final list = _customPlans()
      ..removeWhere((e) => '${e['name']}' == (oldName ?? name));
    list.add({'name': name, 'panel': panel, 'desc': desc});
    await st.setSetting('customPlans', list);
  }
}

Future<void> _showPlanDialog(BuildContext context, {_Plan? plan}) async {
  final editing = plan != null;
  final name = TextEditingController(text: plan?.name ?? '');
  final desc = TextEditingController(text: plan?.desc ?? '');
  final price = SmartAmountController(dinars: editing ? _price(plan.name) : null);
  final cost = SmartAmountController(dinars: editing ? _cost(plan.name) : null);
  var panel = plan?.panel ?? 'manual';
  final ok = await showSmartAmountDialog<bool>(
    context: context,
    builder: (dctx) => StatefulBuilder(
      builder: (dctx, setS) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: Text(editing ? 'تعديل الاشتراك' : 'إضافة اشتراك جديد',
              textAlign: TextAlign.center),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                controller: name,
                decoration: InputDecoration(labelText: Tr.t('الاسم')),
              ),
              SizedBox(height: 10),
              if (!editing) ...[
                DropdownButtonFormField<String>(
                  value: panel,
                  decoration: InputDecoration(labelText: Tr.t('اللوحة')),
                  items: [
                    DropdownMenuItem(value: 'manual', child: Text(Tr.t('يدوي (عام)'))),
                    DropdownMenuItem(
                        value: 'national', child: Text(Tr.t('المشروع الوطني'))),
                  ],
                  onChanged: (v) => setS(() => panel = v ?? 'manual'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: desc,
                  decoration: InputDecoration(labelText: Tr.t('الوصف')),
                ),
                const SizedBox(height: 10),
              ] else ...[
                InputDecorator(
                  decoration: const InputDecoration(),
                  child: Text(Tr.p('{0} مشترك', [plan.subs])),
                ),
                const SizedBox(height: 10),
              ],
              SmartAmountField(
                controller: price,
                decoration: InputDecoration(
                    labelText: Tr.t('سعر البيع'), suffixText: '.000'),
              ),
              const SizedBox(height: 10),
              SmartAmountField(
                controller: cost,
                decoration: InputDecoration(
                    labelText: Tr.t('التكلفة'), suffixText: '.000'),
              ),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dctx, false),
                child: Text(Tr.t('إلغاء'))),
            FilledButton(
                onPressed: () {
                  if (price.error == null && cost.error == null) Navigator.pop(dctx, true);
                },
                child: Text(editing ? 'حفظ' : 'إضافة')),
          ],
        ),
      ),
    ),
  );
  final n = name.text.trim();
  final p = price.amount ?? 0;
  final c = cost.amount ?? 0;
  final d = desc.text.trim();
  name.dispose();
  desc.dispose();
  price.dispose();
  cost.dispose();
  if (ok != true || n.isEmpty) return;
  await _savePlan(
    name: n,
    oldName: plan?.name,
    panel: panel,
    desc: d,
    price: p,
    cost: c,
    asCustom: !editing || plan.custom,
  );
}

Future<void> _deletePlan(BuildContext context, _Plan plan) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (dctx) => Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: Text(Tr.t('حذف الاشتراك')),
        content: Text(Tr.p('حذف «{0}» وأسعاره من هذه القائمة؟', [plan.name])),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dctx, false),
              child: Text(Tr.t('إلغاء'))),
          FilledButton(
              onPressed: () => Navigator.pop(dctx, true),
              child: Text(Tr.t('حذف'))),
        ],
      ),
    ),
  );
  if (ok != true) return;
  final st = AppState.i;
  final prices = _map('prices')..remove(plan.name);
  final costs = _map('planCosts')..remove(plan.name);
  await st.setSetting('prices', prices);
  await st.setSetting('planCosts', costs);
  if (plan.custom) {
    final list = _customPlans()
      ..removeWhere((e) => '${e['name']}' == plan.name);
    await st.setSetting('customPlans', list);
  } else {
    final hidden = st.settings['hiddenPlans'] is List
        ? (st.settings['hiddenPlans'] as List).map((e) => '$e').toList()
        : <String>[];
    if (!hidden.contains(plan.name)) hidden.add(plan.name);
    await st.setSetting('hiddenPlans', hidden);
  }
}

class PricesScreen extends StatelessWidget {
  const PricesScreen({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: AppState.i,
        builder: (context, _) {
          final plans = _allPlans();
          final panels = <String>{for (final p in plans) p.panel}.toList()
            ..sort();
          return Scaffold(
            appBar: AppBar(
              title: Text(Tr.t('الأسعار')),
              centerTitle: true,
              backgroundColor: _kBlue,
              foregroundColor: Colors.white,
            ),
            floatingActionButtonLocation: FloatingActionButtonLocation.startFloat,
            floatingActionButton: Padding(
              padding: const EdgeInsets.only(bottom: 100),
              child: FloatingActionButton(
                onPressed: () => _showPlanDialog(context),
                child: const Icon(Icons.add),
              ),
            ),
            body: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 140),
              children: [
                if (panels.isEmpty)
                  Padding(
                    padding: EdgeInsets.only(top: 60),
                    child: Center(child: Text(Tr.t('ماكو اشتراكات بعد'))),
                  ),
                for (final panel in panels)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => PanelPlansScreen(panel: panel)),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(children: [
                          Container(
                            width: 46,
                            height: 46,
                            decoration: BoxDecoration(
                              color: _kBlue.withOpacity(.12),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                                panel == 'national'
                                    ? Icons.public
                                    : Icons.edit_note_rounded,
                                color: _kBlue),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(_panelName(panel),
                                style: const TextStyle(
                                    color: _kBlue,
                                    fontSize: 17,
                                    fontWeight: FontWeight.w800)),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 6),
                            decoration: BoxDecoration(
                              color: _kBlue.withOpacity(.12),
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Text(
                                '${plans.where((p) => p.panel == panel).length}',
                                style: const TextStyle(
                                    color: _kBlue,
                                    fontWeight: FontWeight.w900)),
                          ),
                          const SizedBox(width: 6),
                          const Icon(Icons.chevron_left, color: _kBlue),
                        ]),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      );
}

class PanelPlansScreen extends StatelessWidget {
  final String panel;
  const PanelPlansScreen({super.key, required this.panel});

  Widget _box(String label, IconData icon, String value, Color color) =>
      Expanded(
        child: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: const Color(0xFFFFE3B3),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.black87, width: .8),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(icon, size: 14, color: color),
              const SizedBox(width: 4),
              Text(label, style: TextStyle(color: color, fontSize: 11)),
            ]),
            const SizedBox(height: 4),
            Text(value,
                style: TextStyle(
                    color: color, fontSize: 15, fontWeight: FontWeight.w900)),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: AppState.i,
        builder: (context, _) {
          final plans = _allPlans().where((p) => p.panel == panel).toList();
          return Scaffold(
            appBar: AppBar(
              title: Text(_panelName(panel)),
              centerTitle: true,
              backgroundColor: _kBlue,
              foregroundColor: Colors.white,
            ),
            floatingActionButtonLocation: FloatingActionButtonLocation.startFloat,
            floatingActionButton: Padding(
              padding: const EdgeInsets.only(bottom: 100),
              child: FloatingActionButton(
                onPressed: () => _showPlanDialog(context),
                child: const Icon(Icons.add),
              ),
            ),
            body: ListView(
              padding: const EdgeInsets.fromLTRB(14, 16, 14, 150),
              children: [
                for (var i = 0; i < plans.length; i++)
                  Container(
                    margin: const EdgeInsets.only(bottom: 14),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFF5E1),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: Colors.black87),
                      boxShadow: const [
                        BoxShadow(color: Colors.black26, blurRadius: 6)
                      ],
                    ),
                    child: Column(children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 10),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.primary.withOpacity(.12),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(children: [
                          Text(Tr.p('الاشتراك {0}', [i + 1]),
                              style: TextStyle(
                                  color: Theme.of(context).colorScheme.primary,
                                  fontWeight: FontWeight.w900,
                                  fontSize: 16)),
                          const Spacer(),
                          IconButton(
                            onPressed: () =>
                                _showPlanDialog(context, plan: plans[i]),
                            icon: Icon(Icons.edit_outlined,
                                color: Theme.of(context).colorScheme.primary),
                          ),
                          IconButton(
                            onPressed: () => _deletePlan(context, plans[i]),
                            icon: Icon(Icons.delete_outline,
                                color: SemanticColors.of(context).bad),
                          ),
                        ]),
                      ),
                      const SizedBox(height: 12),
                      Row(children: [
                        Container(
                          width: 46,
                          height: 46,
                          decoration: BoxDecoration(
                            color: const Color(0xFFFFE3B3),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.black54),
                          ),
                          child: Icon(Icons.card_membership,
                              color: Theme.of(context).colorScheme.primary),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(plans[i].name,
                                    style: const TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.w900)),
                                Text(Tr.p('{0} مشترك', [plans[i].subs]),
                                    style: const TextStyle(
                                        color: Colors.black54)),
                              ]),
                        ),
                      ]),
                      const SizedBox(height: 12),
                      Row(children: [
                        _box(
                            'سعر البيع',
                            Icons.sell_outlined,
                            _money.format(_price(plans[i].name)),
                            const Color(0xFF1976D2)),
                        const SizedBox(width: 8),
                        _box(
                            'التكلفة',
                            Icons.payments_outlined,
                            _money.format(_cost(plans[i].name)),
                            const Color(0xFF2E7D32)),
                        const SizedBox(width: 8),
                        _box(
                            'الربح',
                            Icons.trending_up,
                            Tr.p('{0} د.ع', [_money.format(_price(plans[i].name) - _cost(plans[i].name))]),
                            const Color(0xFFEF6C00)),
                      ]),
                    ]),
                  ),
              ],
            ),
          );
        },
      );
}
