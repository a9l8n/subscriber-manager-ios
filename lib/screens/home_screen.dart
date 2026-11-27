import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../services/app_state.dart';
import '../widgets/fx.dart';
import '../widgets/anim_icon.dart';
import 'sync_progress_screen.dart';
import 'external_activations_screen.dart';
import 'insights_screens.dart';
import 'link_panel_screen.dart';
import 'ops_log_screen.dart';
import 'tickets_screen.dart';
import 'shell.dart';
import 'subscribers_screen.dart';

class HomeScreen extends StatefulWidget {
  final void Function(bool debtsOnly, String filter, String sort)
      onOpenSubscribers;
  const HomeScreen({super.key, required this.onOpenSubscribers});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  bool _hideBalances = false;

  Widget _briefingCard() {
    final b = homeBriefing();
    final cs = Theme.of(context).colorScheme;
    String money(double v) => NumberFormat('#,###', 'en').format(v);
    Widget cell(String value, String label, Color color, VoidCallback? onTap) =>
        Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(value,
                      style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w900,
                          color: color)),
                ),
                const SizedBox(height: 4),
                Text(label,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
              ]),
            ),
          ),
        );
    void sections() => Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const ReminderSectionsScreen()));
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 12, 10, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 6),
            child: Text('ملخص اليوم',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
          ),
          const SizedBox(height: 6),
          Row(children: [
            cell('${b.soon}', 'ينتهي اليوم\nأو غداً',
                const Color(0xFFF2A116), sections),
            cell('${b.expiredDebt}', 'منتهي\nوعليه دين',
                const Color(0xFFE5484D), sections),
            cell(money(b.collected), 'المقبوض\nاليوم',
                const Color(0xFF28C76F), null),
            cell(money(b.debt), 'إجمالي\nالديون', const Color(0xFF6C6CF0),
                () => _openSubscribers(debtsOnly: true)),
          ]),
        ]),
      ),
    );
  }

  Widget _quickActions() {
    final scheme = Theme.of(context).colorScheme;
    Widget btn(IconData icon, String label, VoidCallback onTap,
            {bool primary = false}) =>
        Expanded(
          child: PressScale(
            onTap: onTap,
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 4),
              padding: const EdgeInsets.symmetric(vertical: 16),
              decoration: BoxDecoration(
                color: primary
                    ? scheme.primary
                    : scheme.primary.withOpacity(.1),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Column(children: [
                Icon(icon,
                    color: primary ? Colors.white : scheme.primary, size: 26),
                const SizedBox(height: 6),
                Text(label,
                    style: TextStyle(
                        fontWeight: FontWeight.w800,
                        color: primary ? Colors.white : scheme.onSurface)),
              ]),
            ),
          ),
        );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('إجراءات سريعة',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
          const SizedBox(height: 12),
          Row(children: [
            btn(
                Icons.chat_rounded,
                'تذكير واتساب',
                () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const ReminderSectionsScreen()))),
            btn(
                Icons.south_rounded,
                'تسجيل واصل',
                () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) =>
                        const DebtorsScreen(mode: DebtorsMode.payment))),
                primary: true),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            btn(
                Icons.assessment_rounded,
                'التقرير',
                () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const ReportScreen()))),
            btn(
                Icons.cell_tower_rounded,
                'خريطة الفاتات',
                () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const FatMapScreen()))),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            btn(
                Icons.history_rounded,
                'سجل العمليات',
                () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const OpsLogScreen()))),
            btn(
                Icons.build_circle_outlined,
                'الصيانة',
                () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const TicketsScreen()))),
          ]),
        ]),
      ),
    );
  }

  void _openSubscribers(
          {bool debtsOnly = false,
          String filter = 'all',
          String sort = 'name'}) =>
      widget.onOpenSubscribers(debtsOnly, filter, sort);

  Map<String, dynamic>? _latestActivation(AppState state, String kind) {
    final events = state.transactions.where((item) {
      if (_activationKind(item) == kind) return true;
      // نفس مصدر قائمتي «آخر الواصل/الديون»، حتى لا تتأخر البطاقة عنها
      final amount = double.tryParse('${item['amount'] ?? 0}') ?? 0;
      if (amount <= 0) return false;
      final type = _txType(item);
      return kind == 'paid' && type == 'income';
    }).toList()
      ..sort((a, b) => _activationDate(b).compareTo(_activationDate(a)));
    if (events.isEmpty) return null;
    final latest = events.first;
    final existingName = _eventText([
      latest['customerName'],
      latest['subscriberName'],
      latest['clientName'],
      latest['customer'],
      latest['name'],
    ]);
    if (existingName.isNotEmpty) return latest;
    final customerId = '${latest['customerId'] ?? latest['clientId'] ?? ''}';
    final username =
        '${latest['username'] ?? latest['user'] ?? ''}'.trim().toLowerCase();
    for (final customer in state.customers) {
      final sameId =
          customerId.isNotEmpty && '${customer['id'] ?? ''}' == customerId;
      final samePortal = '${latest['portalSubscriptionId'] ?? ''}'.isNotEmpty &&
          '${customer['portalSubscriptionId'] ?? ''}' ==
              '${latest['portalSubscriptionId']}';
      final sameUser = username.isNotEmpty &&
          '${customer['username'] ?? customer['user'] ?? ''}'
                  .trim()
                  .toLowerCase() ==
              username;
      if (sameId || samePortal || sameUser) {
        return {
          ...latest,
          'customerName': customer['name'] ?? customer['firstname'] ?? '',
          'receivedFrom': latest['receivedFrom'] ?? customer['name'] ?? '',
        };
      }
    }
    return latest;
  }

  DateTime _activationDate(Map<String, dynamic> item) {
    for (final key in ['createdAt', 'timestamp', 'operationDate', 'date']) {
      final raw = '${item[key] ?? ''}'.trim();
      if (raw.isEmpty) continue;
      final date = DateTime.tryParse(raw);
      if (date != null) return date.toLocal();
      for (final pattern in [
        'yyyy/MM/dd HH:mm:ss',
        'yyyy/MM/dd HH:mm',
        'yyyy/MM/dd',
        'dd/MM/yyyy HH:mm:ss',
        'dd/MM/yyyy HH:mm',
        'dd/MM/yyyy',
      ]) {
        try {
          return DateFormat(pattern, 'en').parseStrict(raw);
        } catch (_) {
          // Continue with the next date format used by older backups.
        }
      }
    }
    return DateTime.fromMillisecondsSinceEpoch(0);
  }

  String? _activationKind(Map<String, dynamic> item) {
    final type = _eventText([
      item['type'],
      item['transactionType'],
      item['operationType'],
      item['kind'],
      item['action'],
    ]).toLowerCase().replaceAll(RegExp(r'[^a-z0-9\u0600-\u06ff]'), '');
    final details = _eventText([
      item['description'],
      item['note'],
      item['details'],
      item['title'],
      item['category'],
      item['operation'],
    ]).toLowerCase();
    final text = '$type $details';
    final isActivation = [
      'activation',
      'activate',
      'renewal',
      'renew',
      'تفعيل',
      'تجديد',
    ].any(text.contains);
    if (!isActivation) return null;
    final isDebt = [
          'activationdebt',
          'debtactivation',
          'oncredit',
          'بدين',
          'دين',
        ].any(text.contains) ||
        item['onDebt'] == true ||
        item['isDebt'] == true ||
        type == 'charge' ||
        type == 'debt';
    if (isDebt) return 'debt';
    final isPaid = [
      'activationpaid',
      'renewalpaid',
      'paidrenewal',
      'واصل',
      'مدفوع',
      'تسديد',
    ].any(text.contains);
    if (isPaid ||
        ['activation', 'activate', 'renewal', 'renew', 'income']
            .contains(type)) {
      return 'paid';
    }
    return null;
  }

  String _eventText(List<Object?> values) {
    for (final value in values) {
      if (value == null) continue;
      if (value is Map) {
        final nested = _eventText([
          value['displayValue'],
          value['name'],
          value['title'],
          value['value'],
        ]);
        if (nested.isNotEmpty) return nested;
      } else if ('$value'.trim().isNotEmpty && '$value' != 'null') {
        return '$value'.trim();
      }
    }
    return '';
  }

  Widget _latestActivations(AppState state) {
    final paid = _latestActivation(state, 'paid');
    final debt = _latestActivation(state, 'debt');
    return Row(children: [
      Expanded(
        child: _activationCard(
          title: 'آخر تفعيل واصل',
          item: paid,
          color: const Color(0xFF22A06B),
          icon: Icons.verified_rounded,
        ),
      ),
      const SizedBox(width: 8),
      Expanded(
        child: _activationCard(
          title: 'آخر تفعيل بدين',
          item: debt,
          color: const Color(0xFFE69A25),
          icon: Icons.credit_card_rounded,
        ),
      ),
    ]);
  }

  Widget _activationCard({
    required String title,
    required Map<String, dynamic>? item,
    required Color color,
    required IconData icon,
  }) {
    final date = item == null ? null : _activationDate(item);
    final amount = item?['amount'];
    final name = _eventText([
      item?['customerName'],
      item?['subscriberName'],
      item?['clientName'],
      item?['customer'],
      item?['name'],
      item?['username'],
    ]);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: item == null
            ? null
            : () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => _ActivationDetailScreen(
                    title: title,
                    item: item,
                    color: color,
                    date: date,
                    name: name,
                  ),
                )),
        child: Container(
          constraints: const BoxConstraints(minHeight: 112),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: color.withOpacity(.09),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: color.withOpacity(.28)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Icon(icon, size: 17, color: color),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: TextStyle(
                          color: color,
                          fontSize: 11,
                          fontWeight: FontWeight.w800)),
                ),
              ]),
              const SizedBox(height: 9),
              Text(
                item == null || name.isEmpty ? 'لا يوجد تفعيل بعد' : name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style:
                    const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 4),
              Text(
                item == null
                    ? ' '
                    : date == null || date.millisecondsSinceEpoch == 0
                        ? ''
                        : _fmt12(date),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontSize: 10),
              ),
              if (amount is num && amount > 0) ...[
                const SizedBox(height: 3),
                Text('${NumberFormat('#,##0', 'en').format(amount)} د.ع',
                    textAlign: TextAlign.right,
                    style: TextStyle(
                        color: color,
                        fontSize: 11,
                        fontWeight: FontWeight.w800)),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String _txType(Map<String, dynamic> t) => _eventText([
        t['type'],
        t['transactionType'],
        t['operationType'],
        t['kind'],
      ]).toLowerCase();

  Map<String, dynamic>? _customerOf(AppState state, Map<String, dynamic> t) {
    final id = '${t['customerId'] ?? ''}';
    if (id.isEmpty) return null;
    for (final c in state.customers) {
      if ('${c['id'] ?? ''}' == id) return c;
    }
    return null;
  }

  List<Map<String, dynamic>> _recentRows(AppState state,
      {required bool paid, int limit = 5}) {
    final txs = state.transactions.where((t) {
      final type = _txType(t);
      final amount = double.tryParse('${t['amount'] ?? 0}') ?? 0;
      if (amount <= 0) return false;
      return paid ? type == 'income' : type == 'charge';
    }).toList()
      ..sort((a, b) => _activationDate(b).compareTo(_activationDate(a)));
    final rows = <Map<String, dynamic>>[];
    final seen = <String>{};
    for (final t in txs) {
      final customer = _customerOf(state, t);
      final key = '${t['customerId'] ?? ''}';
      if (!paid) {
        // الديون: فقط المشتركين اللي بعدهم دين غير مسدد، مرة وحدة لكل مشترك.
        if (customer == null || key.isEmpty || !seen.add(key)) continue;
        double debt = 0;
        for (final x in state.transactions) {
          if ('${x['customerId'] ?? ''}' != key) continue;
          final a = double.tryParse('${x['amount'] ?? 0}') ?? 0;
          final ty = _txType(x);
          if (ty == 'charge') debt += a;
          if (ty == 'income') debt -= a;
        }
        if (debt <= 0) continue;
      }
      rows.add({
        'name': _eventText([
          customer?['name'],
          t['customerName'],
          t['subscriberName'],
          t['name'],
        ]),
        'phone': _eventText([customer?['phone']]),
        'amount': double.tryParse('${t['amount'] ?? 0}') ?? 0,
        'date': _activationDate(t),
      });
      if (limit > 0 && rows.length >= limit) break;
    }
    return rows;
  }

  Widget _recentCard({
    required String title,
    required String subtitle,
    required List<Map<String, dynamic>> rows,
    required Color color,
    required bool showPhone,
    required VoidCallback onAll,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withOpacity(.35),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: scheme.outlineVariant.withOpacity(.5)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          TextButton(onPressed: onAll, child: const Text('عرض الكل')),
          const Spacer(),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(title,
                style:
                    const TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
            Text(subtitle,
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 11)),
          ]),
        ]),
        if (rows.isEmpty)
          const Padding(
            padding: EdgeInsets.all(14),
            child: Text('لا توجد بيانات بعد', textAlign: TextAlign.center),
          ),
        for (final entry in rows.asMap().entries)
          FadeSlideIn(
            index: entry.key + 2,
            child: Builder(builder: (context) {
              final r = entry.value;
              return Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: Row(children: [
              Text('${NumberFormat('#,##0', 'en').format(r['amount'])} د.ع',
                  style: TextStyle(
                      color: color, fontWeight: FontWeight.w900, fontSize: 14)),
              const Spacer(),
              Expanded(
                flex: 4,
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text('${r['name']}'.isEmpty ? 'غير معروف' : '${r['name']}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontWeight: FontWeight.w800, fontSize: 14)),
                      Text(
                        [
                          if (showPhone && '${r['phone']}'.isNotEmpty)
                            '${r['phone']}',
                          DateFormat('yyyy/MM/dd · h:mm a', 'en')
                              .format(r['date'] as DateTime)
                              .replaceAll('AM', 'ص')
                              .replaceAll('PM', 'م'),
                        ].join(' · '),
                        style: TextStyle(
                            color: scheme.onSurfaceVariant, fontSize: 11),
                      ),
                    ]),
              ),
            ]),
          );
            }),
          ),
      ]),
    );
  }

  /// «عرض الكل»: قائمة كاملة بنفس النوع فقط (الواصل أو الديون)
  void _openFullList(AppState state, {required bool paid}) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => _FullRecentScreen(
          title: paid ? 'كل الواصل' : 'كل الديون',
          color: paid ? const Color(0xFF22A06B) : const Color(0xFFE5736B),
          showPhone: !paid,
          rows: _recentRows(state, paid: paid, limit: 0),
        ),
      ),
    );
  }

  String _totalOf(AppState state, {required bool paid}) {
    if (!paid) return NumberFormat('#,##0', 'en').format(state.totalDebt);
    final total = _recentRows(state, paid: paid, limit: 0).fold<double>(
        0, (n, r) => n + ((r['amount'] as num?)?.toDouble() ?? 0));
    return NumberFormat('#,##0', 'en').format(total);
  }

  Widget _recentLists(AppState state) => Column(children: [
        FadeSlideIn(
            index: 1,
            child: _recentCard(
          title: 'آخر الواصل',
          subtitle:
              'المجموع: ${_totalOf(state, paid: true)} د.ع · أحدث الدفعات',
          rows: _recentRows(state, paid: true),
          color: const Color(0xFF22A06B),
          showPhone: false,
          onAll: () => _openFullList(state, paid: true),
        )),
        const SizedBox(height: 12),
        FadeSlideIn(
            index: 2,
            child: _recentCard(
          title: 'آخر الديون',
          subtitle:
              'المجموع: ${_totalOf(state, paid: false)} د.ع · أحدث الديون',
          rows: _recentRows(state, paid: false),
          color: const Color(0xFFE5736B),
          showPhone: true,
          onAll: () => _openFullList(state, paid: false),
        )),
      ]);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: AppState.i,
        builder: (context, _) {
          final state = AppState.i;
          return RefreshIndicator(
            onRefresh: state.refresh,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 128),
              children: [
                if (state.error != null) _errorBanner(state.error!),
                _stat(
                  'المشتركون الكلي',
                  state.total,
                  const [Color(0xFF3283F1), Color(0xFF54A3FF)],
                  Icons.groups_rounded,
                  wide: true,
                  onTap: _openSubscribers,
                ),
                Row(children: [
                  Expanded(
                    child: _stat(
                      'المتصلون',
                      state.connected,
                      const [Color(0xFF21B77A), Color(0xFF49D59A)],
                      Icons.wifi_rounded,
                      onTap: () => _openSubscribers(filter: 'online', sort: 'name'),
                    ),
                  ),
                  Expanded(
                    child: _stat(
                      'غير المتصلين',
                      state.disconnected,
                      const [Color(0xFF8994A3), Color(0xFFADB7C5)],
                      Icons.wifi_off_rounded,
                      onTap: () => _openSubscribers(filter: 'offline', sort: 'name'),
                    ),
                  ),
                ]),
                Row(children: [
                  Expanded(
                    child: _stat(
                      'منتهي الاشتراك',
                      state.expired,
                      const [Color(0xFFEF5365), Color(0xFFFF7C91)],
                      Icons.event_busy_rounded,
                      onTap: () => _openSubscribers(filter: 'expired', sort: 'days'),
                    ),
                  ),
                  Expanded(
                    child: _stat(
                      'قرب الانتهاء',
                      state.nearEnd,
                      const [Color(0xFFF19A32), Color(0xFFFFBD69)],
                      Icons.schedule_rounded,
                      onTap: () => _openSubscribers(filter: 'nearEnd', sort: 'days'),
                    ),
                  ),
                ]),
                const SizedBox(height: 8),
                _briefingCard(),
                const SizedBox(height: 8),
                const BackupWarning(),
                _quickActions(),
                const SizedBox(height: 15),
                Row(children: [
                  const Expanded(
                    child: Text('لوحاتي',
                        textAlign: TextAlign.right,
                        style: TextStyle(
                            fontSize: 20, fontWeight: FontWeight.w900)),
                  ),
                  _smallAction(
                    Icons.tune_rounded,
                    'إدارة',
                    () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const LinkPanelScreen()),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _smallAction(
                      Icons.sync_rounded,
                      'مزامنة',
                      () => Navigator.of(context).push(MaterialPageRoute(
                          builder: (_) => const SyncProgressScreen()))),
                  const SizedBox(width: 5),
                  IconButton.filledTonal(
                    tooltip: _hideBalances ? 'إظهار الأرصدة' : 'إخفاء الأرصدة',
                    onPressed: () =>
                        setState(() => _hideBalances = !_hideBalances),
                    icon: Icon(_hideBalances
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined),
                  ),
                ]),
                const SizedBox(height: 8),
                _debtPanel(state),
                const SizedBox(height: 12),
                _portalPanel(state),
                if (state.unmatchedCustomers.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  _localPanel(state.unmatchedCustomers.length),
                ],
                const SizedBox(height: 12),
                _addPanelButton(),
                const SizedBox(height: 12),
                _latestActivations(state),
                const SizedBox(height: 12),
                _recentLists(state),
              ],
            ),
          );
        },
      );

  Widget _errorBanner(String message) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0x22E5484D),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Text(message, style: const TextStyle(color: Color(0xFFB42332))),
      );

  Widget _stat(
    String label,
    int count,
    List<Color> colors,
    IconData icon, {
    bool wide = false,
    VoidCallback? onTap,
  }) {
    final height = wide ? 142.0 : 124.0;
    return Container(
      height: height,
      margin: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(25),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: colors,
        ),
        boxShadow: [
          BoxShadow(
            color: colors.first.withOpacity(.25),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(25),
          child: Stack(
            clipBehavior: Clip.hardEdge,
            children: [
              Positioned(
                right: 12,
                top: 0,
                bottom: 0,
                child: Center(
                  child: AnimStatIcon(
                      icon: icon,
                      size: wide ? 58 : 52,
                      color: Colors.white.withOpacity(.26)),
                ),
              ),
              Positioned(
                left: -25,
                top: -34,
                child: _circle(105, .08),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 62),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CountUp(
                        value: count,
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w900,
                          fontSize: wide ? 47 : 41,
                          height: 1,
                          shadows: const [
                            Shadow(
                              color: Colors.black26,
                              blurRadius: 8,
                              offset: Offset(0, 2),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 9),
                      Text(
                        label,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _smallAction(IconData icon, String label, VoidCallback onTap) =>
      TextButton.icon(
        style: TextButton.styleFrom(
          backgroundColor:
              Theme.of(context).colorScheme.primary.withOpacity(.11),
          foregroundColor: Theme.of(context).colorScheme.primary,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          visualDensity: VisualDensity.compact,
          shape: const StadiumBorder(),
        ),
        onPressed: onTap,
        icon: Icon(icon, size: 17),
        label: Text(label,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
      );

  Widget _debtPanel(AppState state) {
    final owingCount = state.debtorsCount;
    final overdueCount = state.expiredDebtorsCount;
    return Container(
      height: 204,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF34207C), Color(0xFF6047C8)],
        ),
        boxShadow: const [
          BoxShadow(
              color: Color(0x333B2B9B), blurRadius: 18, offset: Offset(0, 8)),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => _openSubscribers(debtsOnly: true),
          borderRadius: BorderRadius.circular(26),
          child: Stack(
            clipBehavior: Clip.hardEdge,
            children: [
              Positioned(
                right: -25,
                bottom: -54,
                child: Icon(Icons.receipt_long_rounded,
                    size: 180, color: Colors.white.withOpacity(.08)),
              ),
              Positioned(left: -24, top: -45, child: _circle(145, .07)),
              Padding(
                padding: const EdgeInsets.all(17),
                child: Column(
                  children: [
                    Row(children: [
                      const Icon(Icons.chevron_left_rounded,
                          color: Colors.white70, size: 25),
                      const Spacer(),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          const Text('المشتركون المديونون',
                              style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 18,
                                  fontWeight: FontWeight.w900)),
                          Text('متابعون محلياً من داخل التطبيق',
                              style: TextStyle(
                                  color: Colors.white.withOpacity(.75),
                                  fontSize: 12)),
                        ],
                      ),
                      const SizedBox(width: 10),
                      _glassIcon(Icons.edit_note_rounded),
                    ]),
                    const Spacer(),
                    Text('$owingCount',
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 35,
                            fontWeight: FontWeight.w900,
                            height: 1)),
                    const SizedBox(height: 4),
                    Text('عدد المشتركين',
                        style: TextStyle(
                            color: Colors.white.withOpacity(.8), fontSize: 12)),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 7,
                      children: [
                        _statusPill('لا يوجد منتهٍ', overdueCount == 0,
                            const Color(0xFFFF6E79)),
                        _statusPill('لا يوجد قريب', state.nearEnd == 0,
                            const Color(0xFFFFC04D)),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _portalPanel(AppState state) => Container(
        height: 222,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(26),
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF1554A0), Color(0xFF2879D9)],
          ),
          boxShadow: const [
            BoxShadow(
                color: Color(0x332778D1), blurRadius: 18, offset: Offset(0, 8)),
          ],
        ),
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned(
              left: -22,
              bottom: -64,
              child: Icon(Icons.public_rounded,
                  size: 180, color: Colors.white.withOpacity(.09)),
            ),
            Positioned(right: 50, top: -54, child: _circle(130, .06)),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 17, 18, 15),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Row(children: [
                    _glassIcon(Icons.link_rounded, small: true),
                    const Spacer(),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        const Text('المشروع الوطني',
                            style: TextStyle(
                                color: Colors.white,
                                fontSize: 19,
                                fontWeight: FontWeight.w900)),
                        Text('FTTH - Earthlink',
                            style: TextStyle(
                                color: Colors.white.withOpacity(.76),
                                fontSize: 13)),
                      ],
                    ),
                    const SizedBox(width: 9),
                    _glassIcon(Icons.public_rounded, small: true),
                  ]),
                  const Spacer(),
                  Text('الرصيد',
                      style: TextStyle(
                          color: Colors.white.withOpacity(.76), fontSize: 13)),
                  const SizedBox(height: 3),
                  Text(
                    _hideBalances || state.balance == null
                        ? '— د.ع'
                        : '${NumberFormat('#,##0', 'en').format(state.balance)} د.ع',
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 31,
                        fontWeight: FontWeight.w900),
                  ),
                  const SizedBox(height: 7),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding:
                            const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                        decoration: BoxDecoration(
                            color: Colors.white.withOpacity(.18),
                            borderRadius: BorderRadius.circular(18)),
                        child: Text(
                          '${NumberFormat.decimalPattern('en').format(state.subs.length)} مشترك',
                          style: const TextStyle(
                              color: Colors.white, fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (state.pendingExternal.isNotEmpty) ...[
                        const SizedBox(width: 9),
                        GestureDetector(
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                                builder: (_) =>
                                    const ExternalActivationsScreen()),
                          ),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 5),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF0A24B),
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(
                                  color: Colors.white.withOpacity(.85),
                                  width: 1.4),
                            ),
                            child: Row(mainAxisSize: MainAxisSize.min, children: [
                              Text(
                                '${state.pendingExternal.length} تفعيل خارجي',
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w900),
                              ),
                              const SizedBox(width: 6),
                              const Icon(Icons.cell_tower_rounded,
                                  color: Colors.white, size: 17),
                            ]),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      );

  Widget _localPanel(int count) => Container(
        height: 108,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(22),
          color: Theme.of(context).colorScheme.surface,
          border: Border.all(
              color: Theme.of(context).colorScheme.primary.withOpacity(.38),
              width: 1.4),
        ),
        child: Row(children: [
          Icon(Icons.chevron_left_rounded,
              color: Theme.of(context).colorScheme.primary, size: 27),
          const Spacer(),
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              const Text('المشتركون اليدويون',
                  style: TextStyle(fontWeight: FontWeight.w900, fontSize: 17)),
              Text('محفوظون محلياً · $count',
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                      fontSize: 12)),
            ],
          ),
          const SizedBox(width: 10),
          _glassIcon(Icons.people_alt_rounded,
              color: Theme.of(context).colorScheme.primary, small: true),
        ]),
      );

  Widget _addPanelButton() => OutlinedButton(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size.fromHeight(68),
          side: BorderSide(
              color: Theme.of(context).colorScheme.primary.withOpacity(.55)),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        ),
        onPressed: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const LinkPanelScreen()),
        ),
        child: Row(children: [
          Icon(Icons.add_rounded,
              color: Theme.of(context).colorScheme.primary, size: 29),
          const Spacer(),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              const Text('ربط لوحة جديدة',
                  style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
              Text('المشروع الوطني أو بوابة أخرى',
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                      fontSize: 12)),
            ],
          ),
          const SizedBox(width: 10),
        ]),
      );

  Widget _glassIcon(IconData icon, {bool small = false, Color? color}) =>
      Container(
        width: small ? 38 : 44,
        height: small ? 38 : 44,
        decoration: BoxDecoration(
          color: color == null
              ? Colors.white.withOpacity(.18)
              : color.withOpacity(.12),
          borderRadius: BorderRadius.circular(small ? 13 : 15),
        ),
        child: Icon(icon, color: color ?? Colors.white, size: small ? 21 : 25),
      );

  Widget _circle(double size, double opacity) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.white.withOpacity(opacity),
        ),
      );

  Widget _statusPill(String label, bool okay, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
            color: Colors.white.withOpacity(.17),
            borderRadius: BorderRadius.circular(20)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Text(label,
              style: const TextStyle(color: Colors.white, fontSize: 11)),
          const SizedBox(width: 4),
          Icon(okay ? Icons.check_circle : Icons.error,
              color: okay ? Colors.greenAccent : color, size: 13),
        ]),
      );
}

class _ActivationDetailScreen extends StatelessWidget {
  const _ActivationDetailScreen({
    required this.title,
    required this.item,
    required this.color,
    required this.date,
    required this.name,
  });

  final String title;
  final Map<String, dynamic> item;
  final Color color;
  final DateTime? date;
  final String name;

  String _value(List<Object?> candidates) {
    for (final candidate in candidates) {
      if (candidate == null) continue;
      if (candidate is Map) {
        for (final key in ['displayValue', 'name', 'title', 'value']) {
          final nested = candidate[key];
          if (nested != null && '$nested'.trim().isNotEmpty) {
            return '$nested'.trim();
          }
        }
      } else if ('$candidate'.trim().isNotEmpty && '$candidate' != 'null') {
        return '$candidate'.trim();
      }
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final amountValue = item['amount'];
    final amount = amountValue is num
        ? amountValue.toDouble()
        : double.tryParse(
              '$amountValue'.replaceAll(',', '').replaceAll('.', ''),
            ) ??
            0;
    final receivedFrom = _value([
      item['receivedFrom'],
      item['payerName'],
      item['paidBy'],
      item['payer'],
      item['receivedFromName'],
      item['customerName'],
      item['subscriberName'],
    ]);
    final collectedBy = _value([
      item['collectedBy'],
      item['agentName'],
      item['collectorName'],
      item['receivedBy'],
      item['receivedByName'],
      item['employeeName'],
      item['staffName'],
      item['cashierName'],
      item['createdBy'],
      item['operatorName'],
    ]);
    final formattedDate = date == null || date!.millisecondsSinceEpoch == 0
        ? _value([item['date'], item['createdAt'], item['timestamp']])
        : _fmt12(date!);
    final fields = <(String, String)>[
      ('اسم المشترك', name.isEmpty ? 'غير محفوظ' : name),
      (
        'اليوزر',
        _value([item['username'], item['user'], AppState.i.usernameForTx(item)])
                .isEmpty
            ? 'غير محفوظ'
            : _value(
                [item['username'], item['user'], AppState.i.usernameForTx(item)])
      ),
      ('المبلغ', '${NumberFormat('#,##0', 'en').format(amount)} د.ع'),
      ('التاريخ', formattedDate.isEmpty ? 'غير محفوظ' : formattedDate),
      (
        'استلمت من',
        receivedFrom.isEmpty ? 'غير محفوظ في النسخة القديمة' : receivedFrom
      ),
      (
        'بواسطة',
        collectedBy.isEmpty ? 'غير محفوظ في النسخة القديمة' : collectedBy
      ),
      if (_value([item['description'], item['note'], item['details']])
          .isNotEmpty)
        (
          'الملاحظات',
          _value([item['description'], item['note'], item['details']])
        ),
    ];
    return Scaffold(
      appBar: AppBar(title: Text(title), centerTitle: true),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: color.withOpacity(.12),
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: color.withOpacity(.45)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(title,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                        color: color,
                        fontSize: 18,
                        fontWeight: FontWeight.w900)),
                const SizedBox(height: 8),
                Text(name.isEmpty ? 'المشترك غير معروف' : name,
                    textAlign: TextAlign.right,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text('${NumberFormat('#,##0', 'en').format(amount)} د.ع',
                    textAlign: TextAlign.right,
                    style: TextStyle(
                        color: color,
                        fontSize: 20,
                        fontWeight: FontWeight.w900)),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (var index = 0; index < fields.length; index++) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 15, vertical: 14),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(fields[index].$2,
                              textAlign: TextAlign.left,
                              style: const TextStyle(
                                  fontSize: 14, fontWeight: FontWeight.w600)),
                        ),
                        const SizedBox(width: 12),
                        Text(fields[index].$1,
                            textAlign: TextAlign.right,
                            style: TextStyle(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                                fontSize: 13,
                                fontWeight: FontWeight.w700)),
                      ],
                    ),
                  ),
                  if (index != fields.length - 1)
                    const Divider(height: 1, indent: 14, endIndent: 14),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}


class _FullRecentScreen extends StatelessWidget {
  final String title;
  final Color color;
  final bool showPhone;
  final List<Map<String, dynamic>> rows;
  const _FullRecentScreen({
    required this.title,
    required this.color,
    required this.showPhone,
    required this.rows,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final total =
        rows.fold<double>(0, (n, r) => n + ((r['amount'] as num?)?.toDouble() ?? 0));
    return Scaffold(
      appBar: AppBar(title: Text('$title (${rows.length})')),
      body: rows.isEmpty
          ? const Center(child: Text('لا توجد بيانات بعد'))
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    'المجموع: ${NumberFormat('#,##0', 'en').format(total)} د.ع',
                    style: TextStyle(
                        color: color, fontWeight: FontWeight.w900),
                  ),
                ),
                for (final r in rows)
                  Card(
                    child: ListTile(
                      title: Text(
                        '${r['name']}'.isEmpty ? 'غير معروف' : '${r['name']}',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                      subtitle: Text(
                        [
                          if (showPhone && '${r['phone']}'.isNotEmpty)
                            '${r['phone']}',
                          DateFormat('yyyy/MM/dd · h:mm a', 'en')
                              .format(r['date'] as DateTime)
                              .replaceAll('AM', 'ص')
                              .replaceAll('PM', 'م'),
                        ].join(' · '),
                        style: TextStyle(
                            color: scheme.onSurfaceVariant, fontSize: 11),
                      ),
                      trailing: Text(
                        '${NumberFormat('#,##0', 'en').format(r['amount'])} د.ع',
                        style: TextStyle(
                            color: color, fontWeight: FontWeight.w900),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}

String _fmt12(DateTime d) {
  final l = d.toLocal();
  final h = l.hour % 12 == 0 ? 12 : l.hour % 12;
  final m = l.minute.toString().padLeft(2, '0');
  return '${DateFormat('yyyy/MM/dd', 'en').format(l)} · $h:$m ${l.hour < 12 ? 'ص' : 'م'}';
}
