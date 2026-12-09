import 'package:flutter/material.dart';

import '../../core/i18n.dart';
import '../../services/app_state.dart';
import '../../services/central/central_bootstrap.dart';
import '../../services/central/central_workspace.dart';
import '../../services/finance/finance_ids.dart';
import '../../widgets/finance_surface.dart';
import '../central_connect_screen.dart';

/// واتساب والإشعارات: الإرسال يتم من السيرفر المركزي فقط.
/// حالة الإرسال، الإيقاف الطارئ، وطابور الرسائل (إرسال/إلغاء).
class CentralMessagingScreen extends StatefulWidget {
  const CentralMessagingScreen({super.key, this.workspace});
  final CentralWorkspace? workspace;

  @override
  State<CentralMessagingScreen> createState() => _CentralMessagingScreenState();
}

class _CentralMessagingScreenState extends State<CentralMessagingScreen> {
  CentralMessaging? _m;
  late Future<(Map<String, dynamic>, Map<String, dynamic>)> _data;

  @override
  void initState() {
    super.initState();
    final space = widget.workspace ??
        (CentralBootstrap.instance.repos == null || !AppState.i.centralMode
            ? null
            : CentralWorkspace(CentralBootstrap.instance.repos!));
    _m = space == null ? null : CentralMessaging(space);
    _data = _load();
  }

  Future<(Map<String, dynamic>, Map<String, dynamic>)> _load() async {
    final m = _m;
    if (m == null) return (const <String, dynamic>{}, const <String, dynamic>{});
    return (await m.state(), await m.outbox());
  }

  void _reload() => setState(() => _data = _load());

  void _toast(String msg) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(msg)));

  Future<void> _do(Future<void> Function() op, String ok) async {
    try {
      await op();
      if (mounted) _toast(ok);
      _reload();
    } catch (e) {
      if (mounted) _toast(e is StateError ? e.message : '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = _m;
    return Scaffold(
      appBar: AppBar(title: Text(Tr.t('واتساب والإشعارات')), centerTitle: true),
      body: m == null
          ? Center(
              child: FilledButton(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const CentralConnectScreen())),
                child: Text(Tr.t('اربط الجهاز بالسيرفر المركزي أولاً.')),
              ),
            )
          : Theme(
              data: financeFormTheme(context),
              child: FutureBuilder<(Map<String, dynamic>, Map<String, dynamic>)>(
                future: _data,
                builder: (c, s) {
                  if (s.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (s.hasError) {
                    final e = s.error!;
                    return Center(
                        child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(e is StateError ? e.message : '$e',
                                textAlign: TextAlign.center)));
                  }
                  final (state, outbox) = s.data!;
                  final stopped = state['emergencyStop'] != null &&
                      '${state['emergencyStop']}'.isNotEmpty &&
                      '${state['emergencyStop']}' != 'false';
                  final items = [
                    for (final i in (outbox['items'] as List? ?? const []))
                      if (i is Map) Map<String, dynamic>.from(i)
                  ];
                  return ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      FinanceSurface(
                        child: Column(children: [
                          Row(children: [
                            Expanded(
                                child: Text(Tr.t('الإرسال يتم من السيرفر المركزي'))),
                            Text(stopped ? Tr.t('متوقف') : Tr.t('يعمل'),
                                style: TextStyle(
                                    fontWeight: FontWeight.w800,
                                    color: stopped
                                        ? Theme.of(context).colorScheme.error
                                        : null)),
                          ]),
                          const SizedBox(height: 8),
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: OutlinedButton.icon(
                              icon: Icon(stopped
                                  ? Icons.play_arrow_rounded
                                  : Icons.stop_circle_outlined),
                              label: Text(stopped
                                  ? Tr.t('رفع الإيقاف الطارئ')
                                  : Tr.t('إيقاف طارئ')),
                              onPressed: () => _do(
                                  () async => m.emergencyStop(
                                      {'active': !stopped, 'reason': 'app'},
                                      key: FinanceIds.next()),
                                  Tr.t('تم')),
                            ),
                          ),
                        ]),
                      ),
                      const SizedBox(height: 12),
                      Text('${Tr.t('طابور الرسائل')} (${outbox['pending'] ?? items.length})',
                          style: const TextStyle(fontWeight: FontWeight.w800)),
                      const SizedBox(height: 8),
                      if (items.isEmpty) Center(child: Text(Tr.t('لا رسائل معلقة'))),
                      for (final i in items)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: FinanceSurface(
                            child: Row(children: [
                              Expanded(
                                child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text('${i['kind'] ?? ''}',
                                          style: const TextStyle(
                                              fontWeight: FontWeight.w700)),
                                      Text('${i['status'] ?? ''}'
                                          '${(i['error'] ?? '').toString().isEmpty ? '' : ' · ${i['error']}'}',
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodySmall),
                                    ]),
                              ),
                              IconButton(
                                tooltip: Tr.t('إرسال'),
                                icon: const Icon(Icons.send_rounded),
                                onPressed: () => _do(
                                    () async => m.send('${i['opId']}',
                                        key: FinanceIds.next()),
                                    Tr.t('تم الإرسال')),
                              ),
                              IconButton(
                                tooltip: Tr.t('إلغاء'),
                                icon: const Icon(Icons.close_rounded),
                                onPressed: () => _do(
                                    () async => m.cancel('${i['opId']}',
                                        key: FinanceIds.next()),
                                    Tr.t('تم الإلغاء')),
                              ),
                            ]),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
    );
  }
}
