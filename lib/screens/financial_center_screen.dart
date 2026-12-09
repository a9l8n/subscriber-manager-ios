import 'dart:convert';
import '../core/i18n.dart';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../services/app_state.dart';
import '../services/debt_intents.dart';
import '../services/reconciliation.dart';
import 'finance_audit_screen.dart';
import '../core/semantic_colors.dart';

/// مركز العمليات المالية: عمليات معلّقة/تحتاج مراجعة/مُسترجَعة + تقرير مطابقة الديون + نسخة احتياطية.
class FinancialCenterScreen extends StatefulWidget {
  const FinancialCenterScreen({super.key, this.focusId});

  /// معرّف عملية (من إشعار): تُعرض مبرزة بأعلى الشاشة قبل بقية الأقسام.
  final String? focusId;
  @override
  State<FinancialCenterScreen> createState() => _FinancialCenterScreenState();
}

class _FinancialCenterScreenState extends State<FinancialCenterScreen> {
  final s = AppState.i;
  bool _busy = false;

  String _fmt(num v) => v.round().toString().replaceAllMapped(
      RegExp(r'\B(?=(\d{3})+(?!\d))'), (m) => ',');

  Future<void> _share(String name, String content, String mime) async {
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/$name');
    await f.writeAsString(content, encoding: utf8);
    await Share.shareXFiles([XFile(f.path, mimeType: mime)]);
  }

  Future<void> _run(Future<void> Function() f, String okMsg) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await f();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(okMsg)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(Tr.p('ما نجح: {0}', [e]))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirm(String msg) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          content: Text(msg),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: Text(Tr.t('إلغاء'))),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(Tr.t('تأكيد'))),
          ],
        ),
      ) ??
      false;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: s,
      builder: (context, _) {
        final all = s.financialIntents;
        final review = all.where((e) => e['status'] == IntentStatus.review).toList();
        final pending = all
            .where((e) => e['status'] == null || e['status'] == IntentStatus.pending)
            .toList();
        final done = all
            .where((e) =>
                e['status'] == IntentStatus.recovered ||
                e['status'] == IntentStatus.dismissed)
            .toList();
        final rows = s.reconciliationRows;
        final idReview = s.identityReview;
        final changed = rows.where((r) => r.changed).length;
        return Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            appBar: AppBar(title: Text(Tr.t('مركز العمليات المالية'))),
            body: ListView(
              padding: const EdgeInsets.all(12),
              children: [
                if (_busy) const LinearProgressIndicator(),
                if (widget.focusId != null)
                  for (final e in all.where((e) => '${e['opId']}' == widget.focusId)) ...[
                    _head('العملية اللي ضغطت عليها'),
                    Container(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                            color: Theme.of(context).colorScheme.primary, width: 2),
                      ),
                      child: _intentCard(e,
                          actions: e['status'] == IntentStatus.review),
                    ),
                  ],
                _head(Tr.p('تحتاج مراجعة ({0})', [review.length])),
                if (review.isEmpty) _empty('ماكو عمليات تحتاج مراجعة'),
                for (final e in review) _intentCard(e, actions: true),
                _head(Tr.p('بانتظار التأكيد ({0})', [pending.length])),
                if (pending.isEmpty) _empty('ماكو عمليات معلّقة'),
                for (final e in pending) _intentCard(e),
                _head(Tr.p('مُسترجَعة / مغلقة ({0})', [done.length])),
                if (done.isEmpty) _empty('ماكو سجل بعد'),
                for (final e in done) _intentCard(e),
                if (s.orphanPortalEntries.isNotEmpty) ...[
                  _head(Tr.p('حركات غير مرتبطة بأي مشترك ({0})', [s.orphanPortalEntries.length])),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                        'سُجّلت بخلل قديم تحت معرّف وهمي ولم تؤثر على أي دين. نقلها للأرشيف يخفيها من السجل دون حذف نهائي.',
                        style: TextStyle(fontSize: 12)),
                  ),
                  for (final o in s.orphanPortalEntries)
                    Card(
                      child: ListTile(
                        dense: true,
                        title: Text(
                            Tr.p('{0} — {1} د.ع', [o['type'] == 'income' ? Tr.t('تسديد') : o['type'] == 'charge' ? Tr.t('إضافة دين') : '${o['type']}', _fmt((o['amount'] as num?) ?? 0)])),
                        subtitle: Text(
                            '${o['createdAt'] ?? o['date'] ?? ''}\n${o['description'] ?? ''}'),
                        isThreeLine: true,
                      ),
                    ),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.archive_outlined),
                      label: Text(Tr.t('نقلها للأرشيف')),
                      onPressed: _busy
                          ? null
                          : () async {
                              if (!await _confirm(
                                  Tr.p('نقل {0} حركة غير مرتبطة للأرشيف؟ لن تتغير ديون أي مشترك.', [s.orphanPortalEntries.length]))) {
                                return;
                              }
                              await _run(() async {
                                await s.archiveOrphanPortalEntries();
                              }, 'تم النقل للأرشيف');
                            },
                    ),
                  ),
                ],
                if (idReview.isNotEmpty) ...[
                  _head(Tr.p('ربط هوية يحتاج مراجعة ({0})', [idReview.length])),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                        'للعرض فقط: ما تغيّر أي رصيد ولا انعاد أي ربط. العمليات المالية الجديدة لهذي الحالات تنسجل على اشتراك البوابة نفسه.',
                        style: TextStyle(fontSize: 12)),
                  ),
                  for (final r in idReview.take(100))
                    Card(
                      child: ListTile(
                        dense: true,
                        leading: const Icon(Icons.help_outline_rounded),
                        title: Text(r.name.isEmpty ? r.id : r.name),
                        subtitle: Text(r.reason),
                      ),
                    ),
                ],
                _head(Tr.p('تقرير مطابقة الديون ({0} · تغيّر {1})', [rows.length, changed])),
                if (rows.isEmpty) _empty('لا فروقات سُجّلت عند ترحيل الديون'),
                for (final r in rows.take(100)) _reconTile(r),
                if (rows.length > 100)
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text(Tr.p('عُرض أول 100 صف. التصدير يشمل الكل ({0}).', [rows.length])),
                  ),
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  OutlinedButton.icon(
                    icon: const Icon(Icons.table_view_rounded),
                    label: Text(Tr.t('تصدير التقرير CSV')),
                    onPressed: rows.isEmpty
                        ? null
                        : () => _run(
                            () => _share('debt_reconciliation.csv',
                                reconciliationCsv(rows), 'text/csv'),
                            'تم التجهيز'),
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.save_alt_rounded),
                    label: Text(Tr.t('نسخة مالية احتياطية')),
                    onPressed: () => _run(
                        () => _share(
                            'financial_backup.json',
                            const JsonEncoder.withIndent('  ')
                                .convert(s.exportFinancialBackup()),
                            'application/json'),
                        'تم التجهيز'),
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.rule_rounded),
                    label: Text(Tr.t('تدقيق المقبوضات (شهر)')),
                    onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                            builder: (_) => const FinanceAuditScreen())),
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.fact_check_outlined),
                    label: Text(Tr.t('تقرير المطابقة المالي')),
                    onPressed: () => _run(
                        () => _share(
                            'finance_reconciliation.json',
                            const JsonEncoder.withIndent('  ')
                                .convert(s.financeReport()),
                            'application/json'),
                        'تم التجهيز'),
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.verified_outlined),
                    label: Text(Tr.t('نسخة مالية موثّقة')),
                    onPressed: () => _run(
                        () => _share(
                            'finance_backup_verified.json',
                            jsonEncode(s.buildFinanceBackup()),
                            'application/json'),
                        'تم التجهيز'),
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.settings_backup_restore_rounded),
                    label: Text(Tr.t('استرجاع نسخة مالية')),
                    onPressed: _busy ? null : _restoreFromFile,
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.history_rounded),
                    label: Text(Tr.t('نسخة ما قبل الترحيل')),
                    onPressed: () => _run(() async {
                      final j = await s.preMigrationBackupJson();
                      if (j == null) {
                        throw 'ماكو نسخة ما قبل الترحيل على هذا الجهاز';
                      }
                      await _share('financial_pre_migration.json', j, 'application/json');
                    }, 'تم التجهيز'),
                  ),
                ]),
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text(
                    'النسخ المالية لا تحتوي أي بيانات بطاقات (البطاقات في سلسلة مفاتيح الجهاز بس).',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _restoreFromFile() async {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['json'],
      dialogTitle: 'اختر نسخة مالية موثّقة',
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return;
    final bytes = picked.files.single.bytes;
    if (bytes == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(Tr.t('ما نجح قراءة الملف'))));
      }
      return;
    }
    if (!await _confirm(
        'راح تندمج الحركات والأشهر من النسخة مع البيانات الحالية، بعد حفظ لقطة محلية. تبقى الأرصدة الحالية معتمدة عند الاختلاف. تريد تكمّل؟')) {
      return;
    }
    await _run(() async {
      final missing = await s.restoreFinanceBackup(utf8.decode(bytes));
      if (missing.isNotEmpty) {
        throw Tr.p('تم الاسترجاع، لكن {0} عميل ما عاد موجود فما رجعت أرصدته', [missing.length]);
      }
    }, 'تم الاسترجاع');
  }

  Widget _head(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 16, 4, 6),
        child: Text(t, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
      );

  Widget _empty(String t) =>
      Padding(padding: const EdgeInsets.all(8), child: Text(t, style: const TextStyle(color: Colors.grey)));

  Widget _intentCard(Map<String, dynamic> e, {bool actions = false}) {
    final name = '${e['name'] ?? ''}'.trim();
    final amount = (e['amount'] as num?)?.toDouble() ?? 0;
    final status = e['status'] as String?;
    final label = switch (status) {
      IntentStatus.recovered =>
        e['source'] == 'auto' ? 'استُرجع تلقائياً' : 'سُجّل يدوياً',
      IntentStatus.dismissed => 'أُغلقت',
      IntentStatus.review => 'تحتاج مراجعة',
      _ => 'بانتظار التأكيد',
    };
    final note = '${e['reason'] ?? ''}';
    final opId = '${e['opId']}';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(Tr.p('{0} — {1} د.ع', [name.isEmpty ? e['id'] : name, _fmt(amount)]),
              style: const TextStyle(fontWeight: FontWeight.w600)),
          Text(label),
          Text('${e['chargeNote'] ?? ''}', style: const TextStyle(fontSize: 12)),
          if (note.isNotEmpty) Text(note, style: const TextStyle(fontSize: 12)),
          Text('${e['at'] ?? ''}'.split('T').first, style: const TextStyle(fontSize: 11, color: Colors.grey)),
          if (actions)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(spacing: 8, children: [
                FilledButton(
                  onPressed: _busy
                      ? null
                      : () async {
                          if (!await _confirm(
                              Tr.p('تأكيد أن التفعيل تمّ فعلاً؟ سيُسجَّل دين {0} د.ع مرة واحدة.', [_fmt(amount)]))) {
                            return;
                          }
                          await _run(() async {
                            await s.confirmIntentRecord(opId);
                          }, 'سُجّل الدين');
                        },
                  child: Text(Tr.t('تمّ التفعيل — سجّل الدين')),
                ),
                OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () async {
                          if (!await _confirm('إغلاق العملية دون تسجيل دين؟')) return;
                          await _run(() => s.dismissIntent(opId), 'أُغلقت');
                        },
                  child: Text(Tr.t('لم تتم / سُجّلت')),
                ),
              ]),
            ),
        ]),
      ),
    );
  }

  Widget _reconTile(ReconRow r) {
    final b = r.before == null ? '—' : _fmt(r.before!);
    return Card(
      child: ListTile(
        dense: true,
        title: Text(r.name.isEmpty ? r.id : r.name),
        subtitle: Text(Tr.p('{0}\nقبل: {1}  ←  بعد: {2}', [r.reason, b, _fmt(r.after)])),
        isThreeLine: true,
        trailing: r.changed
            ? Icon(Icons.change_circle_outlined, color: SemanticColors.of(context).warn)
            : null,
      ),
    );
  }
}
