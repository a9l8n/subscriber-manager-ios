import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../services/app_state.dart';
import '../services/cloud_backup_service.dart';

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
            .showSnackBar(const SnackBar(content: Text('تم أخذ نسخة احتياطية')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('تعذر النسخ: $e')));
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
          title: const Text('لا توجد نسخة احتياطية حديثة',
              style: TextStyle(fontWeight: FontWeight.w800, color: Colors.black87)),
          subtitle: const Text('آخر نسخة قبل 3 أيام أو أكثر',
              style: TextStyle(color: Colors.black54)),
          trailing: _busy
              ? const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : FilledButton(onPressed: _backup, child: const Text('نسخ الآن')),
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
        'type': '${t['type']}',
        'amount': (t['amount'] as num?) ?? 0,
        'who': names['${t['customerId']}'] ?? '',
        'note': '${t['description'] ?? ''}',
        'at': '${t['createdAt'] ?? t['date'] ?? ''}',
      });
    }
    final hist = st.settings['ftthHistory'];
    if (hist is List) {
      for (final h in hist) {
        if (h is! Map) continue;
        out.add({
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
      appBar: AppBar(title: const Text('سجل العمليات')),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: TextField(
            decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search_rounded),
                hintText: 'بحث بالاسم أو الملاحظة'),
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
              ? const Center(child: Text('لا توجد عمليات'))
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
                                : const Color(0xFFE5484D);
                    final dt = DateTime.tryParse('${e['at']}')?.toLocal();
                    final when = dt == null
                        ? '${e['at']}'
                        : DateFormat('yyyy-MM-dd HH:mm').format(dt);
                    return Card(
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
                    );
                  },
                ),
        ),
      ]),
    );
  }
}
