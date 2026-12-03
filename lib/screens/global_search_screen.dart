import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../models/subscriber.dart';
import '../services/app_state.dart';
import 'subscriber_detail_screen.dart';
import '../core/semantic_colors.dart';

/// بحث شامل: المشتركون (الاسم، اليوزر، الهاتف، الباقة، الجهاز، IP …) والحركات المالية.
class GlobalSearchScreen extends StatefulWidget {
  const GlobalSearchScreen({super.key});
  @override
  State<GlobalSearchScreen> createState() => _GlobalSearchScreenState();
}

class _GlobalSearchScreenState extends State<GlobalSearchScreen> {
  final _c = TextEditingController();

  void _onState() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    AppState.i.addListener(_onState);
  }

  @override
  void dispose() {
    AppState.i.removeListener(_onState);
    _c.dispose();
    super.dispose();
  }

  static String _norm(String s) {
    const ar = '٠١٢٣٤٥٦٧٨٩';
    var t = s.toLowerCase();
    for (var i = 0; i < 10; i++) {
      t = t.replaceAll(ar[i], '$i');
    }
    return t
        .replaceAll(RegExp('[أإآ]'), 'ا')
        .replaceAll('ى', 'ي')
        .replaceAll('ة', 'ه')
        .replaceAll(RegExp(r'[ً-ْ]'), '')
        .trim();
  }

  Subscriber _toSub(Map<String, dynamic> row, AppState st) {
    final id = '${(row['self'] as Map?)?['id'] ?? ''}';
    final item = Subscriber.fromPortal(
      row,
      suspended: st.subscriptionSuspended(id),
      debt: st.debtFor(id, username: '${row['username'] ?? ''}'),
    );
    final bundle = row['bundle'];
    final plan = bundle is Map
        ? '${bundle['displayValue'] ?? bundle['name'] ?? ''}'.trim()
        : '${bundle ?? ''}'.trim();
    final saved = st.settings['prices'];
    if (saved is Map && saved[plan] != null) {
      item.price = double.tryParse('${saved[plan]}') ?? item.price;
    }
    return item;
  }

  @override
  Widget build(BuildContext context) {
    final st = AppState.i;
    final q = _norm(_c.text);
    final subs = <Subscriber>[];
    final txs = <Map<String, dynamic>>[];
    if (q.isNotEmpty) {
      final words = q.split(RegExp(r'\s+'));
      final fatQ = RegExp(r'^(?:fat|فات)\s*0*(\d+)$').firstMatch(q);
      for (final row in st.subs) {
        final sub = _toSub(row, st);
        if (fatQ != null) {
          if (st.fatMatches('${(row['self'] as Map?)?['id'] ?? ''}',
              fatQ.group(1)!)) {
            subs.add(sub);
          }
          continue;
        }
        final hay = _norm('${sub.name} ${sub.phone} ${sub.username} ${st.fatFor('${(row['self'] as Map?)?['id'] ?? ''}')} '
            '${sub.deviceName} ${sub.ip} ${sub.planType} ${sub.debt.toStringAsFixed(0)} '
            '${sub.price.toStringAsFixed(0)} ${row.toString()}');
        if (words.every(hay.contains)) subs.add(sub);
        if (subs.length >= 200) break;
      }
      for (final t in st.transactions.reversed) {
        final hay = _norm('${t['customerName'] ?? ''} ${t['description'] ?? ''} '
            '${t['username'] ?? ''} ${t['amount'] ?? ''} ${t['category'] ?? ''} '
            '${t['receivedFrom'] ?? ''}');
        if (words.every(hay.contains)) txs.add(t);
        if (txs.length >= 30) break;
      }
    }
    final cs = Theme.of(context).colorScheme;
    final money = NumberFormat('#,##0', 'en');
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: TextField(
          controller: _c,
          autofocus: true,
          onChanged: (v) {
            if (RegExp(r'^\s*(fat|فات)', caseSensitive: false).hasMatch(v)) {
              AppState.i.loadFats();
            }
            setState(() {});
          },
          decoration: InputDecoration(
            hintText: 'ابحث عن أي شي: اسم، يوزر، رقم، باقة، مبلغ…',
            border: InputBorder.none,
            suffixIcon: _c.text.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => setState(_c.clear)),
          ),
        ),
      ),
      bottomNavigationBar: st.fatLoading
          ? Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                  'دا يحمّل بيانات الـ FAT: ${st.fatDone}/${st.fatTotal}',
                  textAlign: TextAlign.center),
            )
          : null,
      body: q.isEmpty
          ? const Center(child: Text('اكتب أي كلمة للبحث بكل التطبيق'))
          : subs.isEmpty && txs.isEmpty
              ? const Center(child: Text('ما لقيت نتيجة'))
              : ListView(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 30),
                  children: [
                    if (subs.isNotEmpty) ...[
                      Text('المشتركون (${subs.length})',
                          style: const TextStyle(
                              fontWeight: FontWeight.w800, fontSize: 15)),
                      const SizedBox(height: 6),
                      for (final s in subs)
                        Card(
                          child: ListTile(
                            title: Text(s.name,
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text(
                                '${s.username}${s.phone.isEmpty ? '' : ' · ${s.phone}'}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                            trailing: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text('${s.daysLeft} يوم',
                                    style: TextStyle(
                                        fontWeight: FontWeight.w800,
                                        color: s.status == SubStatus.expired
                                            ? SemanticColors.of(context).bad
                                            : cs.primary)),
                                if (s.debt > 0)
                                  Text('دين ${money.format(s.debt)}',
                                      style: TextStyle(
                                          fontSize: 12,
                                          color: SemanticColors.of(context).bad)),
                              ],
                            ),
                            onTap: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                  builder: (_) =>
                                      SubscriberDetailScreen(sub: s)),
                            ),
                          ),
                        ),
                    ],
                    if (txs.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Text('الحركات (${txs.length})',
                          style: const TextStyle(
                              fontWeight: FontWeight.w800, fontSize: 15)),
                      const SizedBox(height: 6),
                      for (final t in txs)
                        Card(
                          child: ListTile(
                            title: Text(
                                '${t['customerName'] ?? t['category'] ?? t['description'] ?? '—'}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                            subtitle: Text(
                                '${t['date'] ?? ''} · ${t['description'] ?? t['type'] ?? ''}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                            trailing: Text(
                                money.format(
                                    double.tryParse('${t['amount']}') ?? 0),
                                style: const TextStyle(
                                    fontWeight: FontWeight.w800)),
                          ),
                        ),
                    ],
                  ],
                ),
    );
  }
}
