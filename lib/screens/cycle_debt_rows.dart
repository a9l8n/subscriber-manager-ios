import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show NumberFormat;
import '../services/app_state.dart';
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
    '${NumberFormat('#,##0', 'en').format(value)} د.ع';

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
              return const Center(child: Text('ماكو ديون متبقية'));
            return ListView.builder(
              itemCount: rows.length,
              itemBuilder: (context, index) {
                final row = rows[index];
                return ListTile(
                  title: Text(row.name),
                  subtitle: Text(row.originated == null
                      ? 'تاريخ نشوء الدين غير مسجّل'
                      : 'نشأ في ${financeDateTime(row.originated)} · بغداد'),
                  trailing: Text(_money(row.remaining)),
                );
              },
            );
          },
        ),
      );
}
