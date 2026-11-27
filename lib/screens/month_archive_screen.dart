import '../core/money.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../services/app_state.dart';

String _m(num v) => '${NumberFormat('#,###', 'en').format(v)} د.ع';

double _n(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

/// نافذة إقفال الشهر: ملخص + حساب المالك (قابل للتعديل) ثم تأكيد
Future<void> showCloseMonthDialog(BuildContext context) async {
  final state = AppState.i;
  final now = DateTime.now();
  final month = AppState.monthKey(now);
  final summary = state.monthSummary(month);
  final debtors = state.currentDebtors();
  final debtTotal = debtors.fold<double>(0, (n, d) => n + _n(d['debt']));
  final due = TextEditingController(
      text: _n(summary['activationsAmount']).round().toString());
  final paid = TextEditingController(text: '0');
  final note = TextEditingController();
  final already = state.closedPeriods.any((p) => '${p['month']}' == month);

  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('إقفال شهر $month'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (already)
              const Padding(
                padding: EdgeInsets.only(bottom: 8),
                child: Text('هذا الشهر مقفول سابقاً، وسيتم استبدال سجله.',
                    style: TextStyle(color: Color(0xFFD93A3A))),
              ),
            Text('التفعيلات: ${summary['activations']}'),
            Text('إجمالي التفعيلات: ${_m(_n(summary['activationsAmount']))}'),
            Text('المقبوض (تسديدات): ${_m(_n(summary['collected']))}'),
            Text('المصاريف: ${_m(_n(summary['expenses']))}'),
            Text('مدينون سيبقون بالأرشيف: ${debtors.length} '
                '(${_m(debtTotal)})'),
            const SizedBox(height: 12),
            TextField(
              controller: due,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                  labelText: 'المستحق للمالك (عدّله إن اختلف)'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: paid,
              keyboardType: TextInputType.number,
              decoration:
                  const InputDecoration(labelText: 'المدفوع للمالك فعلاً'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: note,
              decoration: const InputDecoration(labelText: 'ملاحظة (اختياري)'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء')),
        FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('إقفال الشهر')),
      ],
    ),
  );
  if (ok != true) return;
  await state.closeMonth(
    month: month,
    ownerDue: (parseMoney(due.text) ?? 0),
    ownerPaid: (parseMoney(paid.text) ?? 0),
    note: note.text,
  );
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('تم إقفال شهر $month وحفظه بالأرشيف')),
    );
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
            appBar: AppBar(title: const Text('أرشيف الشهور')),
            body: periods.isEmpty
                ? const Center(child: Text('لا توجد شهور مقفولة بعد'))
                : ListView(
                    padding: const EdgeInsets.all(12),
                    children: [
                      for (final p in periods)
                        Card(
                          child: ListTile(
                            title: Text('شهر ${p['month']}',
                                style: const TextStyle(
                                    fontWeight: FontWeight.w800)),
                            subtitle: Text(
                                'تفعيلات ${p['activations']} · مدينون ${(p['debtors'] as List?)?.length ?? 0}'),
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
    final net = _n(p['activationsAmount']) - due - expenses;
    final debtors = (p['debtors'] as List? ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    return ListenableBuilder(
      listenable: AppState.i,
      builder: (context, _) {
        var remainingTotal = 0.0;
        final rows = <Widget>[];
        for (final d in debtors) {
          final snap = _n(d['debt']);
          final now = AppState.i
              .remainingFor('${d['id']}')
              .clamp(0, snap)
              .toDouble();
          remainingTotal += now;
          final settled = now <= 0;
          rows.add(ListTile(
            dense: true,
            leading: Icon(
              settled ? Icons.check_circle_rounded : Icons.flag_rounded,
              color: settled ? const Color(0xFF1F9D63) : const Color(0xFFD93A3A),
            ),
            title: Text('${d['name']}'),
            subtitle: Text(settled
                ? 'سدّد كامل الدين (${_m(snap)})'
                : 'وقت الإقفال ${_m(snap)}'),
            trailing: Text(
              settled ? 'مسدّد' : _m(now),
              style: TextStyle(
                  fontWeight: FontWeight.w800,
                  color: settled
                      ? const Color(0xFF1F9D63)
                      : const Color(0xFFD93A3A)),
            ),
          ));
        }
        return Scaffold(
          appBar: AppBar(title: Text('شهر ${p['month']}')),
          body: ListView(
            padding: const EdgeInsets.all(14),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('التفعيلات: ${p['activations']}'),
                      Text('إجمالي التفعيلات: ${_m(_n(p['activationsAmount']))}'),
                      Text('المقبوض: ${_m(_n(p['collected']))}'),
                      Text('المصاريف: ${_m(expenses)}'),
                      const Divider(),
                      Text('المستحق للمالك: ${_m(due)}'),
                      Text('المدفوع للمالك: ${_m(paid)}'),
                      Text('المتبقي للمالك: ${_m(due - paid)}',
                          style: const TextStyle(fontWeight: FontWeight.w800)),
                      const Divider(),
                      Text('ربحك الصافي التقريبي: ${_m(net)}',
                          style: const TextStyle(fontWeight: FontWeight.w800)),
                      if ('${p['note'] ?? ''}'.isNotEmpty)
                        Text('ملاحظة: ${p['note']}'),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'المدينون (${debtors.length}) · المتبقي عليهم الآن ${_m(remainingTotal)}',
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
              ...rows,
            ],
          ),
        );
      },
    );
  }
}
