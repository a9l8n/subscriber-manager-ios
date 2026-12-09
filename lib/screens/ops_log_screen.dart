import 'dart:convert';
import '../core/i18n.dart';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../services/app_state.dart';
import '../services/cloud_backup_service.dart';
import '../core/semantic_colors.dart';

/// شريط تحذير النسخ الاحتياطي (يظهر إذا لا توجد نسخة منذ 3 أيام)
class BackupWarning extends StatefulWidget {
  const BackupWarning({super.key});
  @override
  State<BackupWarning> createState() => _BackupWarningState();
}

class _BackupWarningState extends State<BackupWarning> {
  bool _stale = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    final last = await CloudBackupService.lastBackupAt();
    final stale =
        last == null || DateTime.now().difference(last).inDays >= 3;
    if (mounted) setState(() => _stale = stale);
  }

  Future<void> _backup() async {
    setState(() => _busy = true);
    try {
      final s = AppState.i.settings;
      await CloudBackupService.instance.uploadNow(
        json: _json(),
        googleDriveEnabled: s['cloudBackupGoogleDriveEnabled'] == true,
        iCloudEnabled: s['cloudBackupICloudEnabled'] != false,
        allowGooglePrompt: false,
      );
      await _check();
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(Tr.t('تم أخذ نسخة احتياطية'))));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(Tr.p('ما نجح النسخ: {0}', [e]))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _json() => jsonEncode(AppState.i.exportBackup());

  @override
  Widget build(BuildContext context) {
    if (!_stale) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Card(
        color: const Color(0xFFFFF3E0),
        child: ListTile(
          leading: const Icon(Icons.cloud_off_rounded, color: Color(0xFFF19A32)),
          title: Text(Tr.t('ماكو نسخة احتياطية حديثة'),
              style: TextStyle(fontWeight: FontWeight.w800, color: Colors.black87)),
          subtitle: Text(Tr.t('آخر نسخة قبل 3 أيام أو أكثر'),
              style: TextStyle(color: Colors.black54)),
          trailing: _busy
              ? const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : FilledButton(onPressed: _backup, child: Text(Tr.t('نسخ هسه'))),
        ),
      ),
    );
  }
}

/// سجل العمليات: كل الحركات (تسديد، دين، إعفاء، مصروف...) مع فلتر وبحث
class OpsLogScreen extends StatefulWidget {
  const OpsLogScreen({super.key});
  @override
  State<OpsLogScreen> createState() => _OpsLogScreenState();
}

class _OpsLogScreenState extends State<OpsLogScreen> {
  String _filter = 'all';
  String _q = '';

  static const _labels = {
    'income': 'تسديد',
    'activation_paid': 'تفعيل مدفوع',
    'charge': 'إضافة دين',
    'activation_debt': 'تفعيل دين',
    'waiver': 'إعفاء',
    'expense': 'مصروف',
  };

  List<Map<String, dynamic>> _all() {
    final st = AppState.i;
    final names = <String, String>{};
    for (final c in st.customers) {
      names['${c['id']}'] = '${c['name'] ?? c['firstname'] ?? ''}';
    }
    final subNames = <String, String>{};
    for (final r in st.subs) {
      final id = '${(r['self'] is Map ? r['self']['id'] : '') ?? ''}';
      final cust = r['customer'] is Map ? r['customer'] as Map : {};
      subNames[id] = '${cust['displayValue'] ?? cust['name'] ?? ''}';
    }
    final out = <Map<String, dynamic>>[];
    for (final t in st.transactions) {
      out.add({
        'src': 'local',
        'id': '${t['id'] ?? ''}',
        'type': '${t['type']}',
        'amount': (t['amount'] as num?) ?? 0,
        'who': names['${t['customerId']}'] ?? '${t['customerName'] ?? ''}',
        'note': '${t['description'] ?? ''}',
        'at': '${t['createdAt'] ?? t['date'] ?? ''}',
      });
    }
    final hist = st.settings['ftthHistory'];
    if (hist is List) {
      for (final h in hist) {
        if (h is! Map) continue;
        out.add({
          'src': 'portal',
          'id': '${h['id'] ?? ''}',
          'type': '${h['type']}',
          'amount': (h['amount'] as num?) ?? 0,
          'who': subNames['${h['subId']}'] ?? '',
          'note': '${h['description'] ?? ''}',
          'at': '${h['createdAt'] ?? h['date'] ?? ''}',
        });
      }
    }
    out.sort((a, b) => b['at'].compareTo(a['at']));
    return out;
  }

  Widget _delBg(Alignment a) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        alignment: a,
        decoration: BoxDecoration(
            color: SemanticColors.of(context).bad,
            borderRadius: BorderRadius.circular(12)),
        child: const Icon(Icons.delete_outline_rounded, color: Colors.white),
      );

  String _effect(String t, String amount) => switch (t) {
        'income' => Tr.p('سيرجع دين المشترك بمقدار {0} (يُلغى التسديد).', [amount]),
        'charge' => Tr.p('سينقص دين المشترك بمقدار {0} (يُلغى الدين).', [amount]),
        'activation_debt' =>
          Tr.p('سيُحذف التفعيل بدين وإضافة الدين المقترنة به، وينقص دين المشترك بمقدار {0}.', [amount]),
        'waiver' => Tr.p('سيرجع دين المشترك بمقدار {0} (يُلغى الإعفاء).', [amount]),
        'activation_paid' => 'سيُحذف سجل التفعيل المدفوع ولا يتغيّر دين المشترك.',
        'expense' => 'سيُحذف المصروف من المصاريف.',
        _ => 'ستُحذف هذه الحركة.',
      };

  Future<bool> _confirmDelete(Map<String, dynamic> e, NumberFormat money) async {
    final t = '${e['type']}';
    final ok = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: Text(Tr.t('حذف الحركة؟')),
            content: Text(
                Tr.p('{0} · {1}\n{2}\n{3}\nتُحذف من السجل وكل الحسابات. تُحفظ نسخة بأرشيف داخلي.', [_labels[t] ?? t, money.format(e['amount']), '${e['who']}'.isEmpty ? '' : '${e['who']}\n', _effect(t, money.format(e['amount']))])),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(c, false),
                  child: Text(Tr.t('إلغاء'))),
              FilledButton(
                  style: FilledButton.styleFrom(
                      backgroundColor: SemanticColors.of(context).bad),
                  onPressed: () => Navigator.pop(c, true),
                  child: Text(Tr.t('حذف'))),
            ],
          ),
        ) ??
        false;
    if (!ok) return false;
    final n = await AppState.i
        .deleteOperation(portal: e['src'] == 'portal', id: '${e['id']}');
    if (!mounted) return false;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(n == 0 ? 'لم تُوجد الحركة' : Tr.p('تم الحذف ({0})', [n]))));
    setState(() {});
    return false; // القائمة تُعاد بناؤها من البيانات؛ لا نترك العنصر مخفياً بالـ Dismissible
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final money = NumberFormat('#,###', 'en');
    final items = _all().where((e) {
      if (_filter != 'all' && e['type'] != _filter) return false;
      if (_q.isNotEmpty &&
          !('${e['who']} ${e['note']}'.contains(_q))) return false;
      return true;
    }).toList();
    return Scaffold(
      appBar: AppBar(title: Text(Tr.t('سجل العمليات'))),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: TextField(
            decoration: InputDecoration(
                prefixIcon: Icon(Icons.search_rounded),
                hintText: Tr.t('بحث بالاسم أو الملاحظة')),
            onChanged: (v) => setState(() => _q = v.trim()),
          ),
        ),
        SizedBox(
          height: 46,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            children: [
              for (final k in ['all', ..._labels.keys])
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: ChoiceChip(
                    label: Text(k == 'all' ? 'الكل' : _labels[k]!),
                    selected: _filter == k,
                    onSelected: (_) => setState(() => _filter = k),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: items.isEmpty
              ? Center(child: Text(Tr.t('ماكو عمليات')))
              : ListView.builder(
                  padding: const EdgeInsets.all(12),
                  itemCount: items.length > 300 ? 300 : items.length,
                  itemBuilder: (_, i) {
                    final e = items[i];
                    final t = '${e['type']}';
                    final good = t == 'income' || t == 'activation_paid';
                    final color = t == 'expense'
                        ? const Color(0xFFF19A32)
                        : good
                            ? const Color(0xFF2E9E6B)
                            : t == 'waiver'
                                ? colors.primary
                                : SemanticColors.of(context).bad;
                    final dt = DateTime.tryParse('${e['at']}')?.toLocal();
                    final when = dt == null
                        ? '${e['at']}'
                        : DateFormat('yyyy-MM-dd HH:mm').format(dt);
                    return Dismissible(
                      key: ValueKey('${e['src']}|${e['id']}|${e['at']}'),
                      direction: DismissDirection.horizontal,
                      background: _delBg(Alignment.centerRight),
                      secondaryBackground: _delBg(Alignment.centerLeft),
                      confirmDismiss: (_) => _confirmDelete(e, money),
                      child: Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        leading: CircleAvatar(
                            backgroundColor: color.withOpacity(.14),
                            child: Icon(
                                good
                                    ? Icons.south_rounded
                                    : Icons.north_rounded,
                                color: color)),
                        title: Text(
                            '${_labels[t] ?? t} · ${money.format(e['amount'])}',
                            style:
                                const TextStyle(fontWeight: FontWeight.w800)),
                        subtitle: Text(
                            [
                              if ('${e['who']}'.isNotEmpty) '${e['who']}',
                              if ('${e['note']}'.isNotEmpty) '${e['note']}',
                              when
                            ].join('\n'),
                            style: TextStyle(
                                color: colors.onSurfaceVariant, fontSize: 12)),
                        isThreeLine: '${e['who']}'.isNotEmpty,
                      ),
                    ));
                  },
                ),
        ),
      ]),
    );
  }
}
