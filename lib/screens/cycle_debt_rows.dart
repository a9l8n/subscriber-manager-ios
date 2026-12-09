import 'package:flutter/material.dart';
import '../core/i18n.dart';
import 'package:intl/intl.dart' show NumberFormat;
import '../services/app_state.dart';
import '../services/finance/finance_engine.dart';
import '../widgets/finance_surface.dart';

List<(String, String, VoidCallback)> cycleDebtMetrics(
    BuildContext context, AppState app) {
  final rows = app.cycleDebtRows();
  return [
    for (final (title, carried) in <(String, bool?)>[
      ('ديون الشهر الحالي', false),
      ('ديون الأشهر السابقة', true),
      ('إجمالي الديون المتبقية', null),
    ])
      (
        title,
        _money(rows
            .where((row) => carried == null || row.carried == carried)
            .fold<double>(0, (sum, row) => sum + row.remaining)),
        () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => _DebtDetails(app, title, carried),
            )),
      ),
  ];
}

String _money(double value) =>
    Tr.p('{0} د.ع', [NumberFormat('#,##0', 'en').format(value)]);

/// يفتح تفاصيل ديون الشهر الحالي (carried=false) أو الأشهر السابقة (true) أو الكل (null).
void openCycleDebtDetails(BuildContext context, AppState app, bool? carried) {
  final title = carried == null
      ? 'إجمالي الديون المتبقية'
      : carried
          ? 'ديون الأشهر السابقة'
          : 'ديون الشهر الحالي';
  Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => _DebtDetails(app, title, carried)));
}

/// تسديدات الديون القديمة فقط؛ مجموعها يطابق خانة «تحصيل الديون السابقة».
void openPreviousCollections(BuildContext context, AppState app, FinSummary s) {
  Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => Scaffold(
            appBar: AppBar(title: Text(Tr.t('تحصيل الديون السابقة'))),
            body: s.previousCollections.isEmpty
                ? Center(child: Text(Tr.t('لا تسديدات لديون سابقة')))
                : ListView(children: [
                    for (final c in s.previousCollections)
                      ListTile(
                        title: Text(c.tx.name.isEmpty ? 'مشترك' : c.tx.name),
                        subtitle: Text(Tr.p('{0} · بغداد', [financeDateTime(c.tx.wall)])),
                        trailing: Text(_money(c.amount)),
                      ),
                    ListTile(
                        title: Text(Tr.t('المجموع')),
                        trailing: Text(_money(s.previousDebtCollected))),
                  ]),
          )));
}

class _DebtDetails extends StatelessWidget {
  const _DebtDetails(this.app, this.title, this.carried);
  final AppState app;
  final String title;
  final bool? carried;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(title)),
        body: ListenableBuilder(
          listenable: app,
          builder: (context, _) {
            final rows = app
                .cycleDebtRows()
                .where((row) => carried == null || row.carried == carried)
                .toList();
            if (rows.isEmpty)
              return Center(child: Text(Tr.t('ماكو ديون متبقية')));
            return ListView.builder(
              itemCount: rows.length,
              itemBuilder: (context, index) {
                final row = rows[index];
                return ListTile(
                  title: Text(row.name),
                  subtitle: Text(row.originated == null
                      ? 'تاريخ نشوء الدين غير مسجّل'
                      : Tr.p('نشأ في {0} · بغداد', [financeDateTime(row.originated)])),
                  trailing: Text(_money(row.remaining)),
                );
              },
            );
          },
        ),
      );
}
