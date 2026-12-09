import 'package:flutter/material.dart';
import '../core/i18n.dart';
import 'package:intl/intl.dart';

import '../services/app_state.dart';
import '../services/finance/finance_engine.dart';
import '../services/finance/finance_time.dart';

/// تدقيق مالي محلي على بيانات الجهاز الفعلية. لا يرفع شيئاً ولا يعدّل أي رصيد أو عملية.
/// يقارن مجموع القبض الخام (مسح مستقل للمخزنين) بمجموع المحرك، ويشرح كل فرق بعملية مستبعدة وسببها.
class FinanceAuditScreen extends StatefulWidget {
  const FinanceAuditScreen({super.key, this.initialCycle});
  final String? initialCycle;
  @override
  State<FinanceAuditScreen> createState() => _FinanceAuditScreenState();
}

class _RawRow {
  _RawRow(this.store, this.id, this.type, this.amount, this.wall, this.name);
  final String store, id, type, name;
  final double amount;
  final DateTime? wall;
}

const _reasonLabel = {
  'duplicate': 'مكررة (نفس المعرّف والمحتوى): تُحتسب مرة واحدة',
  'tombstoned': 'محذوفة معتمدة سابقاً',
  'orphan': 'سجل بوابة بمعرّف عميل محلي (خلل قديم)',
  'unknown_type': 'نوع غير معروف: لا يدخل أي مجموع',
  'no_date': 'بلا تاريخ صالح: لا تدخل أي شهر',
  'unattributed': 'مشترك غير محدد (محتسبة لكن بلا اسم)',
  'conflict': 'تعارض بنفس المعرّف (محتسبة للمراجعة)',
  'no_id': 'بلا معرّف (محتسبة)',
};

class _FinanceAuditScreenState extends State<FinanceAuditScreen> {
  late String? _sel = widget.initialCycle;
  static final _nf = NumberFormat('#,##0', 'en');
  static final _df = DateFormat('yyyy/MM/dd HH:mm', 'en');

  String _label(FinRange r) {
    String f(DateTime t) => FinRange.startsAtOrigin(FinRange(t, t)) ? 'البداية' : '${t.day}/${t.month}/${t.year}';
    return FinRange.isOpenCycle(r)
        ? Tr.p('{0} ← هسه (مفتوحة)', [f(r.from)])
        : Tr.p('{0} ← {1} (مقفولة)', [f(r.from), f(r.to)]);
  }

  void _step(int d) {
    final all = FinRange.allCycles();
    final cur = FinRange.cycleById(_sel ?? '') ?? all.last;
    final i = all.indexWhere((c) => FinRange.cycleId(c) == FinRange.cycleId(cur));
    final n = (i + d).clamp(0, all.length - 1);
    setState(() => _sel = FinRange.cycleId(all[n]));
  }

  // مسح خام مستقل عن المحرك: كل سجل نوعه تسديد/تجديد نقدي بأي مخزن، بلا إزالة تكرار أو محذوف.
  List<_RawRow> _scan(AppState s) {
    const dateKeys = ['createdAt', 'timestamp', 'operationDate', 'date', 'time'];
    final rows = <_RawRow>[];
    void add(String store, Object? raw, String idKey) {
      if (raw is! List) return;
      for (final r in raw) {
        if (r is! Map) continue;
        final type = '${r['type']}';
        if (type != 'income' && type != 'activation_paid') continue;
        // تسديدات أرشيف الدورات المغلقة ليست من مقبوضات الدورة: تُعرض منفصلة.
        if ('${r['archiveCycleId'] ?? ''}'.trim().isNotEmpty) continue;
        DateTime? w;
        for (final k in dateKeys) {
          w = BaghdadTime.parse(r[k]);
          if (w != null) break;
        }
        final a = double.tryParse('${r['amount'] ?? r['value'] ?? r['total'] ?? 0}') ?? 0;
        rows.add(_RawRow(store, '${r['opId'] ?? r['id'] ?? ''}', type, a, w,
            '${r['customerName'] ?? ''}'));
      }
    }

    add('محلي', s.localState['transactions'], 'id');
    add('سجل البوابة', s.settings['ftthHistory'], 'id');
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(Tr.t('تدقيق المقبوضات (دورة الحساب)'))),
      body: ListenableBuilder(
        listenable: AppState.i,
        builder: (context, _) {
          final s = AppState.i;
          final e = s.finance;
          final range = FinRange.cycleById(_sel ?? '') ?? FinRange.cycle();
          final sum = e.summarize(range);
          final raw = _scan(s);
          bool inMonth(_RawRow r) =>
              r.wall != null && !r.wall!.isBefore(range.from) && r.wall!.isBefore(range.to);
          final rawIn = raw.where(inMonth).toList();
          final rawTotal = rawIn.fold<double>(0, (a, r) => a + r.amount);
          final noDate = raw.where((r) => r.wall == null).toList();

          // المستبعدة من الحساب بهذا الشهر (مكرر/محذوف/يتيم) مع السبب
          final reasonByUid = <String, String>{};
          for (final i in e.issues) {
            reasonByUid.putIfAbsent(i.uid, () => i.code);
          }
          final excl = [
            for (final t in e.excluded)
              if (finCollectedKinds.contains(t.kind) &&
                  t.wall != null &&
                  !t.wall!.isBefore(range.from) &&
                  t.wall!.isBefore(range.to))
                t
          ];
          final exclTotal = excl.fold<double>(0, (a, t) => a + t.amount);
          final gap = rawTotal - exclTotal - sum.collected;
          final listRows = e.query(range: range, kinds: finCollectedKinds);
          final listTotal = listRows.fold<double>(0, (a, t) => a + t.amount);

          Widget line(String l, String v, {Color? c, bool bold = false}) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(children: [
                  Expanded(child: Text(l)),
                  Text(v,
                      style: TextStyle(
                          fontWeight: bold ? FontWeight.w900 : FontWeight.w600,
                          color: c)),
                ]),
              );

          return ListView(padding: const EdgeInsets.all(14), children: [
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              IconButton(
                  icon: const Icon(Icons.chevron_right_rounded),
                  onPressed: () => _step(-1)),
              Text(_label(range),
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
              IconButton(
                  icon: const Icon(Icons.chevron_left_rounded),
                  onPressed: () => _step(1)),
            ]),
            Text(Tr.t('الدورة تنتهي لحظة إقفال الحساب وتبدأ الجديدة منها (بتوقيت بغداد UTC+3).'),
                style: TextStyle(fontSize: 12)),
            const SizedBox(height: 10),
            Card(
                child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(children: [
                line('مسح خام للمخزنين (تسديد + تجديد نقدي)',
                    '${_nf.format(rawTotal)}  (${rawIn.length})'),
                line('− مستبعد (مكرر/محذوف/يتيم)',
                    '${_nf.format(exclTotal)}  (${excl.length})'),
                const Divider(),
                line('= المقبوض حسب المحرك', _nf.format(sum.collected), bold: true),
                line('مجموع كشف الحركات (نفس الفترة)', _nf.format(listTotal)),
                line('الفرق غير المفسَّر', _nf.format(gap),
                    c: gap.abs() < 0.5 ? const Color(0xFF1F9D61) : const Color(0xFFD64545),
                    bold: true),
                if (sum.archivedDebtCount > 0)
                  line('تسديدات ديون مؤرشفة (خارج المقبوضات، داخل التدفق النقدي)',
                      '${_nf.format(sum.archivedDebtCollected)}  (${sum.archivedDebtCount})'),
                line('عدد المشتركين الذين سددوا', '${sum.payers}'),
                line('عدد عمليات القبض', '${listRows.length}'),
              ]),
            )),
            if (gap.abs() >= 0.5)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 6),
                child: Text(
                    'يوجد فرق لا يفسّره أي استبعاد معروف: لا تعتمد الأرقام وأرسل هذا التقرير للمراجعة.',
                    style: TextStyle(color: Color(0xFFD64545), fontWeight: FontWeight.w800)),
              ),
            if (noDate.isNotEmpty)
              Card(
                color: const Color(0xFFFFF4E0),
                child: ListTile(
                  title: Text(Tr.p('{0} عملية قبض بلا تاريخ صالح', [noDate.length])),
                  subtitle: Text(
                      Tr.p('مجموعها {0} د.ع، لا تدخل أي شهر.', [_nf.format(noDate.fold<double>(0, (a, r) => a + r.amount))])),
                ),
              ),
            const SizedBox(height: 8),
            Text(Tr.t('العمليات المستبعدة من هذا الشهر وسببها'),
                style: TextStyle(fontWeight: FontWeight.w900)),
            if (excl.isEmpty) Padding(padding: EdgeInsets.all(8), child: Text(Tr.t('لا شيء مستبعد.'))),
            for (final t in excl)
              ListTile(
                dense: true,
                title: Text(t.name.isEmpty ? (t.subject.isEmpty ? 'غير محدَّد' : t.subject) : t.name),
                subtitle: Text(
                    '${finKindLabel(t.kind)} · ${t.wall == null ? '' : _df.format(t.wall!)} · '
                    '${_reasonLabel[reasonByUid[t.uid]] ?? reasonByUid[t.uid] ?? ''}'),
                trailing: Text(_nf.format(t.amount),
                    style: TextStyle(fontWeight: FontWeight.w800, color: cs.error)),
              ),
            const Divider(),
            Text(Tr.t('عمليات محتسبة بملاحظة'),
                style: TextStyle(fontWeight: FontWeight.w900)),
            for (final i in e.issues.where((i) =>
                i.code == 'conflict' || i.code == 'unattributed' || i.code == 'no_id'))
              ListTile(
                dense: true,
                title: Text(_reasonLabel[i.code] ?? i.code),
                subtitle: Text(i.detail, maxLines: 2),
              ),
          ]);
        },
      ),
    );
  }
}
