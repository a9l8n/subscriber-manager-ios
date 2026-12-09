import 'package:flutter/material.dart';
import '../core/i18n.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../services/app_state.dart';
import '../models/subscriber.dart';
import '../services/messaging/milano_connect.dart';
import '../services/messaging/operation_delivery.dart';
import '../services/messaging/rules_engine.dart';
import '../services/finance/finance_time.dart';
import '../services/finance/finance_ids.dart';
import '../services/finance/finance_engine.dart';
import '../widgets/smart_amount_field.dart';
import 'finance_detail_screen.dart';

String _m(num v) => Tr.p('{0} د.ع', [NumberFormat('#,###', 'en').format(v)]);

String _dm(Object? iso) {
  final t = DateTime.tryParse('$iso');
  if (t == null) return '';
  return t.year <= 1970 ? 'البداية' : '${t.day}/${t.month}';
}

double _n(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

/// نافذة إقفال الحساب: بداية الدورة والملخص الكامل ثم تأكيد صريح. لا يُعدَّل أي رصيد ولا تُحذف عملية.
Future<void> showCloseMonthDialog(BuildContext context) async {
  final state = AppState.i;
  state.finance; // يضبط حدود الدورات من الإقفالات السابقة
  final open = FinRange.cycle();
  final now = BaghdadTime.nowWall();
  final summary = state.cycleSummary(FinRange(open.from, now));
  final debtors = state.currentDebtors();
  final debtTotal = debtors.fold<double>(0, (n, d) => n + _n(d['debt']));
  final due = SmartAmountController(dinars: _n(summary['activationsAmount']));
  final paid = SmartAmountController(dinars: 0);
  final note = TextEditingController();
  final startText = FinRange.startsAtOrigin(open)
      ? 'من بداية السجل (أول دورة)'
      : DateFormat('yyyy/MM/dd  h:mm a', 'en').format(open.from);
  var busy = false;

  final ok = await showSmartAmountDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) => AlertDialog(
        title: Text(Tr.t('إقفال الحساب')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(Tr.p('بداية الدورة: {0}', [startText]),
                  style: const TextStyle(fontWeight: FontWeight.w800)),
              Text(Tr.p('وقت الإقفال: {0}', [DateFormat('yyyy/MM/dd  h:mm a', 'en').format(now)])),
              const Divider(),
              Text(Tr.p('التفعيلات: {0}', [summary['activations']])),
              Text(Tr.p('إجمالي التفعيلات: {0}', [_m(_n(summary['activationsAmount']))])),
              Text(Tr.p('مقبوض الدورة: {0}', [_m(_n(summary['collected']))])),
              if (summary.containsKey('currentDebtCollected'))
                Text(Tr.p('تحصيل ديون الدورة: {0}', [_m(_n(summary['currentDebtCollected']))])),
              if (_n(summary['archivedDebtCollected']) > 0)
                Text(Tr.p('تحصيل من الأرشيف: {0}', [_m(_n(summary['archivedDebtCollected']))])),
              if (_n(summary['priorDebtCollected']) > 0)
                Text(Tr.p('تحصيل دين سابق: {0}', [_m(_n(summary['priorDebtCollected']))])),
              Text(Tr.p('مصاريف التشغيل: {0}', [_m(_n(summary['expenses']))])),
              Text(Tr.p('تعبئة البوابة: {0}', [_m(_n(summary['portalFunding']))])),
              Text(Tr.p('تكلفة الاستهلاك المسجّلة: {0}', [_m(_n(summary['activationCosts']))])),
              Text(Tr.p('صافي التدفق النقدي: {0}', [_m(_n(summary['netCashFlow']))]),
                  style: const TextStyle(fontWeight: FontWeight.w800)),
              Text(Tr.p('الديون الحالية: {0} مدين ({1})', [debtors.length, _m(debtTotal)])),
              const SizedBox(height: 6),
              const Text(
                  'الإقفال لا يغيّر أي دين ولا يحذف أي عملية. تنتهي هذه الدورة وتبدأ الجديدة من هذه اللحظة، وما تكدر ترجع عنه.',
                  style: TextStyle(fontSize: 12)),
              const SizedBox(height: 10),
              SmartAmountField(
                controller: due,
                decoration: InputDecoration(
                    labelText: Tr.t('المستحق للمالك (عدّله إن اختلف)')),
              ),
              const SizedBox(height: 8),
              SmartAmountField(
                controller: paid,
                decoration:
                    InputDecoration(labelText: Tr.t('المدفوع للمالك فعلاً')),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: note,
                decoration: InputDecoration(labelText: Tr.t('ملاحظة (اختياري)')),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: busy ? null : () => Navigator.pop(ctx, false),
              child: Text(Tr.t('إلغاء'))),
          FilledButton(
              // يُعطَّل فور أول ضغطة حتى لا يتكرر الإقفال
              onPressed: busy
                  ? null
                  : () {
                      if (due.amount == null || paid.amount == null) return;
                      setS(() => busy = true);
                      Navigator.pop(ctx, true);
                    },
              child: Text(Tr.t('تأكيد الإقفال'))),
        ],
      ),
    ),
  );
  final dueAmount = due.amount;
  final paidAmount = paid.amount;
  final description = note.text;
  due.dispose();
  paid.dispose();
  note.dispose();
  if (ok != true || dueAmount == null || paidAmount == null) return;
  try {
    await state.closeCycle(
      ownerDue: dueAmount,
      ownerPaid: paidAmount,
      note: description,
    );
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Tr.t('تم إقفال الحساب وبدأت دورة جديدة'))),
      );
    }
  } on StateError catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
    }
  }
}

class MonthArchiveScreen extends StatelessWidget {
  const MonthArchiveScreen({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: AppState.i,
        builder: (context, _) {
          final periods = AppState.i.closedPeriods;
          return Scaffold(
            appBar: AppBar(title: Text(Tr.t('أرشيف الشهور'))),
            body: periods.isEmpty
                ? Center(child: Text(Tr.t('ماكو شهور مقفولة بعد')))
                : ListView(
                    padding: const EdgeInsets.all(12),
                    children: [
                      for (final p in periods)
                        Card(
                          child: ListTile(
                            title: Text(p['legacy'] == true ? Tr.p('{0} (سجل قديم/تجريبي)', [p['label'] ?? Tr.p('شهر {0}', [p['month']])]) : p['cycleFrom'] != null ? Tr.p('دورة {0} ← {1}', [_dm(p['cycleFrom']), _dm(p['cycleTo'])]) : Tr.p('شهر {0}', [p['month']]),
                                style: const TextStyle(
                                    fontWeight: FontWeight.w800)),
                            subtitle: Builder(builder: (_) {
                              final lateN = AppState.i.lateArrivals(p).length;
                              return Text(
                                  Tr.p('تفعيلات {0} · مدينون {1}', [p['activations'], (p['debtors'] as List?)?.length ?? 0]) +
                                  (lateN > 0 ? Tr.p(' · ⚠ {0} عملية متأخرة للمراجعة', [lateN]) : ''));
                            }),
                            trailing: const Icon(Icons.chevron_left_rounded),
                            onTap: () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                  builder: (_) => _MonthDetail(period: p)),
                            ),
                          ),
                        ),
                    ],
                  ),
          );
        },
      );
}

class _MonthDetail extends StatelessWidget {
  final Map<String, dynamic> period;
  const _MonthDetail({required this.period});

  @override
  Widget build(BuildContext context) {
    final p = period;
    final due = _n(p['ownerDue']);
    final paid = _n(p['ownerPaid']);
    final expenses = _n(p['expenses']);
    final activationCosts = _n(p['activationCosts']);
    final net = _n(p['activationsAmount']) - due - expenses - activationCosts;
    final debtors = (p['debtors'] as List? ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    return ListenableBuilder(
      listenable: AppState.i,
      builder: (context, _) {
        var remainingTotal = 0.0;
        final rows = <Widget>[];
        final key = AppState.archiveKeyOf(p);
        for (final d in debtors) {
          final id = '${d['id']}';
          final snap = _n(d['debt']);
          final viaArchive = AppState.i.archivedPaid(key, id);
          final now = AppState.i.archiveAllowed(p, id);
          remainingTotal += now;
          final settled = p['legacy'] != true && now <= 0;
          rows.add(ListTile(
            dense: true,
            leading: Icon(
              settled ? Icons.check_circle_rounded : Icons.flag_rounded,
              color: settled ? const Color(0xFF1F9D63) : const Color(0xFFD93A3A),
            ),
            title: Text('${d['name']}'),
            subtitle: Text(
                Tr.p('وقت الإقفال {0}{1}', [_m(snap), viaArchive > 0 ? Tr.p(' · سُدّد من الأرشيف {0}', [_m(viaArchive)]) : ''])),
            trailing: settled
                ? Text(Tr.t('مسدّد'),
                    style: TextStyle(
                        fontWeight: FontWeight.w800, color: Color(0xFF1F9D63)))
                : p['legacy'] == true
                    ? Text(_m(snap),
                        style: const TextStyle(fontWeight: FontWeight.w800))
                    : Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(_m(now),
                        style: const TextStyle(
                            fontWeight: FontWeight.w800, color: Color(0xFFD93A3A))),
                    const SizedBox(width: 6),
                    TextButton(
                      onPressed: () => _payDialog(context, p, d, now),
                      child: Text(Tr.t('تسديد')),
                    ),
                  ]),
          ));
        }
        final later = AppState.i.archivePayments(key);
        final laterTotal = later.fold<double>(0, (a, t) => a + t.amount);
        return Scaffold(
          appBar: AppBar(title: Text(Tr.p('شهر {0}', [p['month']]))),
          body: ListView(
            padding: const EdgeInsets.all(14),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(Tr.p('التفعيلات: {0}', [p['activations']])),
                      Text(Tr.p('إجمالي التفعيلات: {0}', [_m(_n(p['activationsAmount']))])),
                      Text(Tr.p('المقبوض: {0}', [_m(_n(p['collected']))])),
                      if (p.containsKey('currentDebtCollected'))
                Text(Tr.p('تحصيل ديون الدورة: {0}', [_m(_n(p['currentDebtCollected']))])),
              if (_n(p['archivedDebtCollected']) > 0)
                Text(Tr.p('تحصيل من الأرشيف: {0}', [_m(_n(p['archivedDebtCollected']))])),
              if (_n(p['priorDebtCollected']) > 0)
                        Text(Tr.p('تحصيل دين سابق: {0}', [_m(_n(p['priorDebtCollected']))])),
                      Text(Tr.p('المصاريف: {0}', [_m(expenses)])),
                      if (p.containsKey('portalFunding'))
                        Text(Tr.p('تعبئة البوابة: {0}', [_m(_n(p['portalFunding']))])),
                      if (p.containsKey('activationCosts'))
                        Text(Tr.p('تكلفة الاستهلاك المسجّلة: {0}', [_m(activationCosts)])),
                      const Divider(),
                      Text(Tr.p('المستحق للمالك: {0}', [_m(due)])),
                      Text(Tr.p('المدفوع للمالك: {0}', [_m(paid)])),
                      Text(Tr.p('المتبقي للمالك: {0}', [_m(due - paid)]),
                          style: const TextStyle(fontWeight: FontWeight.w800)),
                      const Divider(),
                      Text(Tr.p('ربحك الصافي التقريبي: {0}', [_m(net)]),
                          style: const TextStyle(fontWeight: FontWeight.w800)),
                      if ('${p['note'] ?? ''}'.isNotEmpty)
                        Text(Tr.p('ملاحظة: {0}', [p['note']])),
                    ],
                  ),
                ),
              ),
              if (p['cycleFrom'] != null) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  icon: const Icon(Icons.list_alt_rounded),
                  label: Text(Tr.t('عرض عمليات هذه الدورة')),
                  onPressed: () => FinanceDetailScreen.open(context,
                      title: Tr.t('عمليات الدورة'),
                      cycleId: '${p['cycleFrom']}'),
                ),
                Builder(builder: (_) {
                  final lateList = AppState.i.lateArrivals(p);
                  if (lateList.isEmpty) return const SizedBox.shrink();
                  final sum = lateList.fold<double>(0, (a, t) => a + t.amount);
                  return Card(
                    color: const Color(0xFFFFF4E0),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                          Tr.p('⚠ وصلت {0} عملية بعد الإقفال (مجموع المبالغ {1}) ووقتها داخل هذه الدورة. أرقام الدورة أعلاه لقطة الإقفال ولم تتغير؛ راجع العمليات المتأخرة من «عرض عمليات هذه الدورة».', [lateList.length, _m(sum)])),
                    ),
                  );
                }),
              ],
              const SizedBox(height: 8),
              Text(
                Tr.p('المدينون ({0}) · المتبقي عليهم هسه {1}', [debtors.length, _m(remainingTotal)]),
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
              ...rows,
              if (later.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  Tr.p('تسديدات لاحقة من هذا الأرشيف ({0}) · {1}', [later.length, _m(laterTotal)]),
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                const Text(
                    'منفصلة عن ملخص الإقفال أعلاه، ولا تدخل مقبوضات الدورة الجديدة؛ تظهر بالتدفق النقدي.',
                    style: TextStyle(fontSize: 12)),
                for (final t in later)
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.payments_rounded, color: Color(0xFF1F9D63)),
                    title: Text(t.name.isNotEmpty ? t.name : '${t.raw['archiveSubject']}'),
                    subtitle: Text(t.wall == null
                        ? 'بلا تاريخ'
                        : '${t.wall!.year}-${t.wall!.month.toString().padLeft(2, '0')}-${t.wall!.day.toString().padLeft(2, '0')} ${t.wall!.hour.toString().padLeft(2, '0')}:${t.wall!.minute.toString().padLeft(2, '0')}'),
                    trailing: Text(_m(t.amount),
                        style: const TextStyle(fontWeight: FontWeight.w800)),
                  ),
              ],
            ],
          ),
        );
      },
    );
  }

  Future<void> _payDialog(BuildContext context, Map<String, dynamic> p,
      Map<String, dynamic> d, double allowed) async {
    final ctrl = SmartAmountController(dinars: allowed, minimum: 1, maximum: allowed.floor());
    final opId = FinanceIds.next();
    double? confirmed;
    FinanceAccount? account;
    var busy = false;
    String? err;
    await showSmartAmountDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(Tr.p('تسديد دين {0}', [d['name']])),
          scrollable: true,
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(Tr.p('المتبقي: {0}', [_m(allowed)])),
            SmartAmountField(
              controller: ctrl,
              enabled: !busy,
              decoration: InputDecoration(labelText: Tr.t('المبلغ (جزئي أو كامل)')),
            ),
            DropdownButtonFormField<FinanceAccount>(
              initialValue: account,
              decoration: InputDecoration(labelText: Tr.t('طريقة القبض')),
              items: [
                for (final method in [FinanceAccount.cash, FinanceAccount.electronic])
                  DropdownMenuItem(value: method, child: Text(method.label)),
              ],
              onChanged: busy ? null : (value) => setS(() => account = value),
            ),
            if (err != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(err!, style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
              ),
          ]),
          actions: [
            TextButton(
                onPressed: busy ? null : () => Navigator.pop(ctx),
                child: Text(Tr.t('إلغاء'))),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      final v = ctrl.amount;
                      if (v == null || v <= 0) {
                        setS(() => err = 'اكتب مبلغ صحيح');
                        return;
                      }
                      if (account == null) {
                        setS(() => err = 'اختر طريقة القبض');
                        return;
                      }
                      setS(() {
                        busy = true;
                        err = null;
                      });
                      try {
                        final saved = await AppState.i.payArchivedDebt(
                            cycleKey: AppState.archiveKeyOf(p),
                            debtorId: '${d['id']}',
                            amount: v, opId: opId, account: account);
                        if (saved) confirmed = v;
                        if (ctx.mounted) Navigator.pop(ctx);
                      } catch (e) {
                        if (ctx.mounted) setS(() {
                          busy = false;
                          err = e is StateError ? e.message : 'تعذّر حفظ التسديد. أعد المحاولة.';
                        });
                      }
                    },
              child: Text(Tr.t('تأكيد التسديد')),
            ),
          ],
        ),
      ),
    );
    ctrl.dispose();
    final paid = confirmed;
    if (paid == null || !context.mounted) return;
    final state = AppState.i;
    final id = '${d['id']}';
    final gateway = MilanoConnect.i;
    final rule = gateway.store.rules['archivedDebtPaid'];
    if (!archivedReceiptOpensPhone(state.settings,
        gatewayOwnsArchive: gateway.configured &&
            rule?.enabled == true && rule?.mode != RuleMode.off,
        stopped: gateway.store.stopped.contains(id))) return;
    final portalRow = state.subs.where((row) =>
        Subscriber.fromPortal(row).portalId == id).firstOrNull;
    final customer = state.customers.where((row) =>
        'local:${row['id']}' == id || row['portalSubscriptionId'] == id).firstOrNull;
    final phone = portalRow == null ? '' : Subscriber.fromPortal(portalRow).phone;
    final mobile = phone.isNotEmpty ? phone : '${customer?['phone'] ?? customer?['line'] ?? ''}';
    try {
      final opened = await gateway.openManual(mobile,
          Tr.p('تم استلام {0} من دين الدورة المؤرشفة. ', [_m(paid)]) +
              Tr.p('إجمالي دين الاشتراك المتبقي: {0}.', [_m(state.remainingFor(id))]));
      if (!opened && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(Tr.t('حُفظ التسديد. تعذّر فتح رسالة واتساب.'))));
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(Tr.t('حُفظ التسديد. تعذّر فتح رسالة واتساب.'))));
      }
    }
  }
}
