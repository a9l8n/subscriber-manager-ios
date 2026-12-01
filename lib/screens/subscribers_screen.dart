import 'dart:ui' as ui;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/theme.dart';
import '../models/subscriber.dart';
import '../services/app_state.dart';
import '../services/message_templates.dart';
import '../services/reminder_log.dart';
import '../widgets/fx.dart';
import 'external_activations_screen.dart';
import 'subscriber_detail_screen.dart';

enum _Filter {
  all,
  online,
  offline,
  nearEnd,
  expired,
  onlineActive,
  offlineActive
}

enum _Period { all, today, twoDays, week, month }

enum _Panel { all, portal }

enum _Sort { name, days, start, debt, price, phone, expired, nearEnd }

class SubscribersScreen extends StatefulWidget {
  final bool debtsOnly;
  final String? initialFilter;
  final String? initialSort;
  final ValueChanged<int>? onNavigate;
  final bool payMode;
  const SubscribersScreen({
    super.key,
    this.payMode = false,
    this.debtsOnly = false,
    this.initialFilter,
    this.initialSort,
    this.onNavigate,
  });
  @override
  State<SubscribersScreen> createState() => _SubscribersScreenState();
}

class _SubscribersScreenState extends State<SubscribersScreen> {
  final _search = TextEditingController();
  _Filter _filter = _Filter.all;
  _Sort _sort = _Sort.name;
  _Panel _panel = _Panel.all;
  _Period _period = _Period.all;

  @override
  void initState() {
    super.initState();
    _filter = switch (widget.initialFilter) {
      'online' => _Filter.online,
      'offline' => _Filter.offline,
      'onlineActive' => _Filter.onlineActive,
      'offlineActive' => _Filter.offlineActive,
      'nearEnd' => _Filter.nearEnd,
      'expired' => _Filter.expired,
      _ => _Filter.all,
    };
    _sort = widget.initialFilter == 'expired'
        ? _Sort.expired
        : switch (widget.initialSort) {
      'days' => _Sort.days,
      'start' => _Sort.start,
      'debt' => _Sort.debt,
      'price' => _Sort.price,
      'phone' => _Sort.phone,
      'expired' => _Sort.expired,
      'nearEnd' => _Sort.nearEnd,
      _ => _Sort.name,
    };
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  double _number(Object? value) =>
      value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

  Subscriber _legacySubscriber(Map<String, dynamic> customer, AppState state) {
    final start = DateTime.tryParse(
          '${customer['activationDate'] ?? customer['startDate'] ?? ''}',
        ) ??
        DateTime.now();
    final end = DateTime.tryParse(
          '${customer['renewalDate'] ?? customer['expiryDate'] ?? ''}',
        ) ??
        DateTime.now();
    final customerId = '${customer['id'] ?? ''}';
    final related = state.transactions.where(
      (t) => '${t['customerId'] ?? ''}' == customerId,
    );
    final charges = related
        .where((t) => t['type'] == 'charge')
        .fold<double>(0, (sum, t) => sum + _number(t['amount']));
    final paid = related
        .where((t) => t['type'] == 'income' || t['type'] == 'waiver')
        .fold<double>(0, (sum, t) => sum + _number(t['amount']));
    final calculated = _number(customer['openingDebt']) + charges - paid;
    return Subscriber(
      id: 'local:$customerId',
      name: '${customer['name'] ?? 'مشترك محلي'}',
      phone: '${customer['phone'] ?? customer['line'] ?? ''}',
      username:
          '${customer['username'] ?? customer['user'] ?? customer['profile'] ?? ''}',
      planType: '${customer['subscriptionName'] ?? customer['package'] ?? ''}',
      price: _number(customer['price']),
      debt: calculated <= 0 ? _number(customer['debt']) : calculated,
      start: start,
      end: end,
      panelId: null,
      raw: {'_localOnly': true, '_legacy': customer},
    );
  }

  Subscriber _portalSubscriber(Map<String, dynamic> row, AppState state) {
    final item = Subscriber.fromPortal(
      row,
      suspended: state.subscriptionSuspended(
        '${(row['self'] as Map?)?['id'] ?? ''}',
      ),
      debt: state.debtFor(
        '${(row['self'] as Map?)?['id'] ?? ''}',
        username: '${row['username'] ?? ''}',
      ),
    );
    final bundle = row['bundle'];
    final plan = bundle is Map
        ? '${bundle['displayValue'] ?? bundle['name'] ?? ''}'.trim()
        : '${bundle ?? ''}'.trim();
    final saved = state.settings['prices'];
    if (saved is Map && saved[plan] != null) {
      item.price = _number(saved[plan]);
    }
    return item;
  }

  List<Subscriber> _items(AppState state) {
    final all = <Subscriber>[
      for (final row in state.subs) _portalSubscriber(row, state),
      for (final customer in state.unmatchedCustomers)
        _legacySubscriber(customer, state),
    ];
    final smart = _SmartQuery.parse(_search.text);
    final query = smart.text;
    final fatQ = RegExp(r'^(?:fat|فات)\s*0*(\d+)$').firstMatch(query.trim());
    final list = all.where((item) {
      if (widget.debtsOnly && item.debt <= 0) return false;
      if (_panel == _Panel.portal && item.raw['_localOnly'] == true) {
        return false;
      }
      if (fatQ != null) {
        if (!state.fatMatches(item.portalId, fatQ.group(1)!)) return false;
      } else if (query.isNotEmpty &&
          !'${item.name} ${item.phone} ${item.username} ${state.fatFor(item.portalId)}'
              .toLowerCase()
              .contains(query)) {
        return false;
      }
      if (!smart.accepts(item)) return false;
      final left = item.daysLeft;
      final inPeriod = switch (_period) {
        _Period.all => true,
        _Period.today => left <= 1 && item.status != SubStatus.expired,
        _Period.twoDays => left == 2 && item.status != SubStatus.expired,
        _Period.week => left <= 7 && item.status != SubStatus.expired,
        _Period.month => left <= 30 && item.status != SubStatus.expired,
      };
      if (!inPeriod) return false;
      return switch (_filter) {
        _Filter.all => true,
        _Filter.online => item.connected && !item.suspended,
        _Filter.offline => item.panelId != null &&
            (!item.connected || item.suspended) &&
            item.status != SubStatus.expired,
        _Filter.nearEnd => item.status == SubStatus.nearEnd,
        _Filter.expired => item.status == SubStatus.expired,
        _Filter.onlineActive => item.connected &&
            !item.suspended &&
            item.status == SubStatus.active,
        _Filter.offlineActive => item.panelId != null &&
            (!item.connected || item.suspended) &&
            item.status == SubStatus.active,
      };
    }).toList();
    switch (_sort) {
      case _Sort.name:
        list.sort((a, b) => a.name.compareTo(b.name));
      case _Sort.days:
        list.sort((a, b) => a.daysLeft.compareTo(b.daysLeft));
      case _Sort.start:
        list.sort((a, b) => b.start.compareTo(a.start));
      case _Sort.debt:
        list.sort((a, b) => b.debt.compareTo(a.debt));
      case _Sort.price:
        list.sort((a, b) => b.price.compareTo(a.price));
      case _Sort.phone:
        list.sort((a, b) => a.phone.compareTo(b.phone));
      case _Sort.expired:
        list.sort((a, b) {
          final ea = a.status == SubStatus.expired ? 0 : 1;
          final eb = b.status == SubStatus.expired ? 0 : 1;
          return ea != eb ? ea.compareTo(eb) : b.daysLeft.compareTo(a.daysLeft);
        });
      case _Sort.nearEnd:
        list.sort((a, b) {
          final ea = a.status == SubStatus.nearEnd ? 0 : 1;
          final eb = b.status == SubStatus.nearEnd ? 0 : 1;
          return ea != eb ? ea.compareTo(eb) : a.daysLeft.compareTo(b.daysLeft);
        });
    }
    return list;
  }

  Color _color(SubStatus status) => switch (status) {
        SubStatus.active => AppTheme.active,
        SubStatus.nearEnd => AppTheme.nearEnd,
        SubStatus.expired => AppTheme.expired,
      };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: AppState.i,
        builder: (context, _) {
          final state = AppState.i;
          final items = _items(state);
          return RefreshIndicator(
            onRefresh: state.refresh,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 128),
              children: [
                _panelPills(state),
                const SizedBox(height: 12),
                Row(
                  children: [
                    _statTile('الكل', state.total, Icons.groups_rounded,
                        Theme.of(context).colorScheme.primary, _Filter.all),
                    _statTile('أونلاين', state.connected, Icons.wifi_rounded,
                        const Color(0xFF2FB36B), _Filter.online),
                    _statTile('أوفلاين', state.disconnected,
                        Icons.wifi_off_rounded, const Color(0xFFE5484D),
                        _Filter.offline),
                    _statTile('قرب الانتهاء', state.nearEnd,
                        Icons.schedule_rounded, const Color(0xFFF2A03D),
                        _Filter.nearEnd),
                    _statTile('منتهية', state.expired, Icons.event_busy_rounded,
                        const Color(0xFFE5484D), _Filter.expired),
                  ],
                ),
                if (state.pendingExternal.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  _externalBanner(state),
                ],
                const SizedBox(height: 12),
                _searchRow(),
                if (state.fatLoading) ...[
                  const SizedBox(height: 10),
                  LinearProgressIndicator(
                      value: state.fatTotal == 0
                          ? null
                          : state.fatDone / state.fatTotal),
                  const SizedBox(height: 4),
                  Text(
                      'جاري تحميل بيانات الـ FAT: ${state.fatDone}/${state.fatTotal}',
                      style: const TextStyle(fontSize: 12)),
                ],
                const SizedBox(height: 12),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    'عدد المشتركين: ${items.length}',
                    style: const TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w800),
                  ),
                ),
                const SizedBox(height: 12),
                if (state.loading && items.isEmpty)
                  Column(children: [
                    for (var i = 0; i < 6; i++) const Shimmer(height: 84),
                  ])
                else if (state.error != null && items.isEmpty)
                  _empty(Icons.cloud_off_outlined, state.error!)
                else if (items.isEmpty)
                  _empty(
                      Icons.people_outline_rounded, 'لا توجد اشتراكات مطابقة')
                else
                  ...items.asMap().entries.map((e) => FadeSlideIn(
                        index: e.key < 8 ? e.key : 8,
                        child: SwipeActions(
                          itemKey: e.value.id,
                          startLabel: 'تفاصيل',
                          endLabel: 'واتساب',
                          startIcon: Icons.open_in_new_rounded,
                          endIcon: Icons.chat_rounded,
                          onStart: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => SubscriberDetailScreen(
                                sub: e.value,
                                onNavigate: widget.onNavigate,
                              ),
                            ),
                          ),
                          onEnd: () => _whatsapp(e.value),
                          child: _card(context, e.value),
                        ),
                      )),
              ],
            ),
          );
        },
      );

  Widget _panelPills(AppState state) {
    final cs = Theme.of(context).colorScheme;
    Widget pill(String label, int n, IconData icon, bool selected,
        VoidCallback onTap) {
      final fg = selected ? Theme.of(context).colorScheme.onPrimary : cs.onSurface;
      return GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          decoration: BoxDecoration(
            color: selected ? Theme.of(context).colorScheme.primary : cs.surface,
            borderRadius: BorderRadius.circular(26),
            border: Border.all(
                color: selected
                    ? Theme.of(context).colorScheme.primary
                    : cs.outlineVariant.withOpacity(.7),
                width: 1.3),
            boxShadow: selected
                ? [
                    BoxShadow(
                        color: Theme.of(context).colorScheme.primary.withOpacity(.35),
                        blurRadius: 12,
                        offset: const Offset(0, 4))
                  ]
                : null,
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              decoration: BoxDecoration(
                color: selected
                    ? Theme.of(context).colorScheme.onPrimary.withOpacity(.22)
                    : cs.primaryContainer.withOpacity(.6),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text('$n',
                  style: TextStyle(
                      color: selected ? Theme.of(context).colorScheme.onPrimary : Theme.of(context).colorScheme.primary,
                      fontWeight: FontWeight.w900,
                      fontSize: 15)),
            ),
            const SizedBox(width: 8),
            Text(label,
                style: TextStyle(
                    color: fg, fontWeight: FontWeight.w800, fontSize: 16)),
            const SizedBox(width: 7),
            Icon(icon,
                size: 22,
                color: selected ? Theme.of(context).colorScheme.onPrimary : Theme.of(context).colorScheme.primary),
          ]),
        ),
      );
    }

    final all = state.subs.length + state.unmatchedCustomers.length;
    return Row(children: [
      pill('الكل', all, Icons.groups_rounded, _panel == _Panel.all,
          () => setState(() => _panel = _Panel.all)),
      const SizedBox(width: 10),
      pill('المشروع الوطني', state.subs.length, Icons.public_rounded,
          _panel == _Panel.portal,
          () => setState(() => _panel = _Panel.portal)),
    ]);
  }

  Widget _externalBanner(AppState state) => GestureDetector(
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
              builder: (_) => const ExternalActivationsScreen()),
        ),
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
                colors: [Color(0xFFE8832E), Color(0xFFF0A24B)]),
            borderRadius: BorderRadius.circular(26),
            boxShadow: [
              BoxShadow(
                  color: const Color(0xFFE8832E).withOpacity(.35),
                  blurRadius: 16,
                  offset: const Offset(0, 6)),
            ],
          ),
          child: Row(children: [
            Container(
              padding: const EdgeInsets.fromLTRB(8, 5, 8, 5),
              decoration: BoxDecoration(
                  color: Colors.white, borderRadius: BorderRadius.circular(20)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text('${state.pendingExternal.length}',
                    style: const TextStyle(
                        color: Color(0xFFE8832E),
                        fontWeight: FontWeight.w900,
                        fontSize: 17)),
                const Icon(Icons.chevron_left_rounded,
                    color: Color(0xFFE8832E)),
              ]),
            ),
            const Spacer(),
            Expanded(
              flex: 8,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('تفعيلات خارجية — المشروع الوطني',
                      style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w900,
                          fontSize: 16)),
                  const SizedBox(height: 3),
                  Text('تجديد تمّ من موقع اللوحة — راجِعه وأضِف الدين',
                      style: TextStyle(
                          color: Colors.white.withOpacity(.92),
                          fontSize: 13)),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Container(
              width: 50,
              height: 50,
              decoration: BoxDecoration(
                  color: Colors.white.withOpacity(.25),
                  shape: BoxShape.circle),
              child: const Icon(Icons.cell_tower_rounded,
                  color: Colors.white, size: 26),
            ),
          ]),
        ),
      );

  Widget _searchRow() {
    final cs = Theme.of(context).colorScheme;
    return Row(
      textDirection: ui.TextDirection.ltr,
      children: [
        GestureDetector(
          onTap: _chooseSort,
          child: Container(
            height: 54,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            decoration: BoxDecoration(
              color: cs.surface,
              borderRadius: BorderRadius.circular(26),
              border: Border.all(color: cs.outlineVariant.withOpacity(.7)),
            ),
            child: const Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.sort_rounded, color: Color(0xFF2F6BE8)),
              SizedBox(width: 8),
              Text('ترتيب',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
            ]),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Directionality(
            textDirection: ui.TextDirection.rtl,
            child: TextField(
              controller: _search,
              onChanged: (v) {
                if (RegExp(r'^\s*(fat|فات)', caseSensitive: false)
                    .hasMatch(v)) {
                  AppState.i.loadFats();
                }
                setState(() {});
              },
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'ابحث باسم المشترك أو اليوزر أو FAT',
                filled: true,
                fillColor: cs.surface,
                contentPadding: const EdgeInsets.symmetric(vertical: 16),
                prefixIcon: Container(
                  margin: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: cs.primaryContainer.withOpacity(.7),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: const Icon(Icons.search_rounded,
                      color: Color(0xFF2F6BE8)),
                ),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        onPressed: () {
                          _search.clear();
                          setState(() {});
                        },
                        icon: const Icon(Icons.close_rounded)),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(26),
                  borderSide:
                      BorderSide(color: cs.outlineVariant.withOpacity(.7)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(26),
                  borderSide:
                      BorderSide(color: cs.outlineVariant.withOpacity(.7)),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _statTile(
      String label, int count, IconData icon, Color color, _Filter filter) {
    final selected = _filter == filter;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _filter = filter),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          margin: const EdgeInsets.symmetric(horizontal: 3),
          padding: const EdgeInsets.symmetric(vertical: 9),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF141D31) : Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected ? color : color.withOpacity(.15),
              width: selected ? 2 : 1,
            ),
            boxShadow: [
              BoxShadow(
                  color: color.withOpacity(selected ? .25 : .08),
                  blurRadius: 10,
                  offset: const Offset(0, 3)),
            ],
          ),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 13, color: color),
                  const SizedBox(width: 3),
                  Text('$count',
                      style: TextStyle(
                          color: color,
                          fontSize: 17,
                          fontWeight: FontWeight.w900)),
                ],
              ),
              const SizedBox(height: 2),
              Text(label,
                  maxLines: 1,
                  style: const TextStyle(fontSize: 9.5, color: Colors.grey)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip(String label, _Filter filter, int count) => ChoiceChip(
        label: Text(
          '$label  $count',
          maxLines: 1,
          style: const TextStyle(fontSize: 12, decoration: TextDecoration.none),
        ),
        selected: _filter == filter,
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 7),
        onSelected: (_) => setState(() => _filter = filter),
      );

  Future<void> _ensurePhone(Subscriber item) async {
    if (item.phone.replaceAll(RegExp(r'[^0-9]'), '').length >= 8) return;
    final got = await AppState.i.fetchPhoneFor(
      customerId: item.customerId,
      portalSubscriptionId: item.portalId,
      username: item.username,
      name: item.name,
    );
    if (got.isNotEmpty) item.phone = got;
  }

  Future<void> _whatsapp(Subscriber item) async {
    await _ensurePhone(item);
    if (!mounted) return;
    var p = item.phone.replaceAll(RegExp(r'[^0-9]'), '');
    if (p.startsWith('00')) p = p.substring(2);
    if (p.startsWith('0')) p = '964${p.substring(1)}';
    if (p.length < 8) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('رقم الهاتف غير محفوظ لهذا المشترك')));
      return;
    }
    await launchUrl(Uri.parse('https://wa.me/$p'),
        mode: LaunchMode.externalApplication);
  }

  /// يفتح واتساب برسالة جاهزة من القالب (الإرسال يدوي)
  Future<void> _sendTemplate(Subscriber item, String key) async {
    await _ensurePhone(item);
    if (!mounted) return;
    var p = item.phone.replaceAll(RegExp(r'[^0-9]'), '');
    if (p.startsWith('00')) p = p.substring(2);
    if (p.startsWith('0')) p = '964${p.substring(1)}';
    if (p.length == 10 && p.startsWith('7')) p = '964$p';
    if (p.length < 8) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('رقم الهاتف غير محفوظ لهذا المشترك')));
      return;
    }
    String d(DateTime x) => DateFormat('yyyy/MM/dd', 'en').format(x);
    final days = item.daysLeft;
    final text = MessageTemplates.render(
      key,
      name: item.name,
      phone: item.phone,
      startDate: d(item.start),
      endDate: d(item.end),
      remaining: days < 0 || item.status == SubStatus.expired
          ? 'منتهي'
          : '$days يوم',
      days: days,
      debt: item.debt,
      subscriptionAmount: item.price,
      amount: item.debt,
    );
    final ok = await launchUrl(
      Uri.https('wa.me', '/$p', {'text': text}),
      mode: LaunchMode.externalApplication,
    );
    if (ok) await ReminderLog.record(item.id);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تعذر فتح واتساب على هذا الجهاز')));
    }
  }

  Future<void> _sendExpiryReminder(Subscriber item) =>
      _sendTemplate(item, MessageTemplates.expiryReminder);

  String? _carried(Subscriber item) =>
      AppState.i.carriedDebtFrom(item.id, item.debt);

  String? _suggestion(Subscriber item) {
    if (item.suspended) return null;
    if (item.status == SubStatus.expired && item.debt > 0) {
      return 'منتهي وعليه دين: ذكّره بالتسديد';
    }
    if (item.status == SubStatus.expired) return 'منتهي: جدّد الاشتراك';
    if (item.daysLeft <= 1) return 'ينتهي قريباً: أرسل تذكير تجديد';
    if (item.debt >= 50000) return 'دين كبير: اطلب تسديد';
    return null;
  }

  Widget _card(BuildContext context, Subscriber item) {
    final color =
        item.suspended ? const Color(0xFFE9AC18) : _color(item.status);
    final colors = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final debt = NumberFormat('#,###', 'en').format(item.debt);
    final showDebt = AppState.i.settings['showDebtOnCards'] != false;
    final needsReminder =
        item.status == SubStatus.expired || item.daysLeft <= 1;
    final pendingExt = AppState.i.pendingExternal.any((e) =>
        '${(e['self'] as Map?)?['id'] ?? ''}' == item.portalId &&
        item.portalId.isNotEmpty);
    final status = item.suspended
        ? 'موقوف مؤقتاً'
        : item.status == SubStatus.expired
            ? 'منتهي'
            : item.status == SubStatus.nearEnd
                ? 'قرب الانتهاء'
                : item.connected
                    ? 'متصل'
                    : 'فعال';
    return Dismissible(
      key: ValueKey('sw_${item.id}'),
      direction: DismissDirection.horizontal,
      background: _swipeBg(Theme.of(context).colorScheme.primary, Icons.refresh_rounded,
          'جدّد', Alignment.centerRight),
      secondaryBackground: _swipeBg(const Color(0xFF1D9E75),
          Icons.chat_rounded, 'تذكير واتساب', Alignment.centerLeft),
      confirmDismiss: (dir) async {
        // السحب لا يحذف الصف: يفتح الإجراء فقط
        if (dir == DismissDirection.startToEnd) {
          Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => SubscriberDetailScreen(
              sub: item,
              onNavigate: widget.onNavigate,
              autoRenew: true,
            ),
          ));
        } else {
          _sendTemplate(
              item,
              item.debt > 0 && item.status != SubStatus.expired
                  ? MessageTemplates.debtReminder
                  : MessageTemplates.expiryReminder);
        }
        return false;
      },
      child: Card(
      margin: const EdgeInsets.only(bottom: 9),
      color: Color.alphaBlend(
        color.withOpacity(isDark ? .24 : .22),
        isDark ? const Color(0xFF141D31) : colors.surface,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide.none,
      ),
      elevation: 3,
      shadowColor: color.withOpacity(.25),
      child: InkWell(
        borderRadius: BorderRadius.circular(21),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => SubscriberDetailScreen(
              sub: item,
              onNavigate: widget.onNavigate,
              autoPayment: widget.payMode,
            ),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
          child: Row(
            textDirection: ui.TextDirection.ltr,
            children: [
              Container(
                width: 52,
                height: 54,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: color.withOpacity(.21),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      '${item.start.toLocal().day}',
                      style: TextStyle(
                        color: color.withOpacity(.82),
                        fontWeight: FontWeight.w600,
                        fontSize: 10,
                        height: 1,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      item.status == SubStatus.expired
                          ? '0'
                          : '${item.daysLeft}',
                      style: TextStyle(
                        color: color,
                        fontWeight: FontWeight.w900,
                        fontSize: 19,
                        height: 1,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 9),
              if (pendingExt) ...[
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                        builder: (_) => const ExternalActivationsScreen()),
                  ),
                  child: Container(
                    width: 52,
                    height: 52,
                    decoration: BoxDecoration(
                        color: const Color(0xFF2FB36B).withOpacity(.22),
                        shape: BoxShape.circle),
                    child: const Icon(Icons.check_circle_rounded,
                        color: Color(0xFF2FB36B), size: 34),
                  ),
                ),
                const SizedBox(width: 9),
              ] else if (needsReminder) ...[
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _sendExpiryReminder(item),
                  child: const _PulsingBell(),
                ),
                const SizedBox(width: 9),
              ],
              if (item.debt > 0) ...[
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () =>
                      _sendTemplate(item, MessageTemplates.debtReminder),
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: const Color(0x20E5484D),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    alignment: Alignment.center,
                    child: const Icon(
                      Icons.credit_card_rounded,
                      color: Color(0xFFE5484D),
                      size: 18,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Directionality(
                  textDirection: ui.TextDirection.rtl,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.circle,
                            size: 10,
                            color: item.connected ? Colors.green : color,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              item.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.right,
                              style: TextStyle(
                                color: colors.onSurface,
                                fontSize: 18,
                                fontWeight: FontWeight.w800,
                                decoration: TextDecoration.none,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (showDebt)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            '$debt د.ع',
                            textAlign: TextAlign.right,
                            style: TextStyle(
                              color: item.debt > 0
                                  ? AppTheme.expired
                                  : colors.onSurface,
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                              decoration: TextDecoration.none,
                            ),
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
      ),
    );
  }

  Widget _swipeBg(Color c, IconData icon, String label, Alignment a) {
    final fg = ThemeData.estimateBrightnessForColor(c) == Brightness.dark
        ? Colors.white
        : Colors.black87;
    return Container(
        margin: const EdgeInsets.only(bottom: 9),
        padding: const EdgeInsets.symmetric(horizontal: 22),
        alignment: a,
        decoration: BoxDecoration(
          color: c.withOpacity(.9),
          borderRadius: BorderRadius.circular(24),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: fg),
            const SizedBox(width: 8),
            Text(label,
                style: TextStyle(color: fg, fontWeight: FontWeight.w800)),
          ],
        ),
      );
  }

  Future<void> _chooseSort() async {
    final chosen = await showModalBottomSheet<_Sort>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 4, 20, 10),
              child: Text(
                'ترتيب المشتركين',
                textAlign: TextAlign.right,
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
            ),
            for (final option in const [
              (_Sort.name, 'الاسم (أ-ي)', Icons.sort_by_alpha_rounded),
              (_Sort.days, 'الأيام المتبقية', Icons.timer_outlined),
              (_Sort.start, 'تاريخ البدء', Icons.calendar_month_outlined),
              (_Sort.debt, 'المبلغ المستحق', Icons.payments_outlined),
              (_Sort.price, 'سعر الاشتراك', Icons.price_change_outlined),
              (_Sort.phone, 'رقم الهاتف', Icons.phone_outlined),
              (_Sort.expired, 'المنتهية صلاحيتهم', Icons.warning_amber_rounded),
              (_Sort.nearEnd, 'على وشك الانتهاء', Icons.schedule_rounded),
            ])
              ListTile(
                selected: _sort == option.$1,
                selectedTileColor: Theme.of(sheetContext)
                    .colorScheme
                    .primaryContainer
                    .withOpacity(.55),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18)),
                contentPadding: const EdgeInsets.symmetric(horizontal: 22),
                leading: Icon(option.$3),
                title: Text(option.$2, textAlign: TextAlign.right),
                trailing: _sort == option.$1
                    ? Icon(Icons.check_circle_rounded,
                        size: 30,
                        color: Theme.of(sheetContext).colorScheme.primary)
                    : null,
                onTap: () => Navigator.pop(sheetContext, option.$1),
              ),
          ],
        ),
      ),
    );
    if (chosen != null && mounted) setState(() => _sort = chosen);
  }

  Widget _portalHeader(AppState state) {
    final stats = <(String, String, IconData, Color)>[
      (
        'الرصيد',
        NumberFormat('#,##0', 'en').format(state.balance ?? 0),
        Icons.account_balance_wallet_outlined,
        const Color(0xFFFFD567),
      ),
      (
        'المتصلون',
        '${state.connected}',
        Icons.wifi_rounded,
        const Color(0xFF77F2C2)
      ),
      (
        'غير متصلين',
        '${state.disconnected}',
        Icons.wifi_off_rounded,
        const Color(0xFFFFD567)
      ),
      (
        'قرب الانتهاء',
        '${state.nearEnd}',
        Icons.timer_outlined,
        const Color(0xFFFFD567)
      ),
      (
        'منتهية',
        '${state.expired}',
        Icons.event_busy_outlined,
        const Color(0xFFFF8D9C)
      ),
      ('الإجمالي', '${state.total}', Icons.groups_outlined, Theme.of(context).colorScheme.onPrimary),
    ];
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [
            Color.lerp(Theme.of(context).colorScheme.primary, Colors.black, .3)!,
            Theme.of(context).colorScheme.primary
          ],
        ),
        borderRadius: BorderRadius.circular(22),
        boxShadow: const [
          BoxShadow(
              color: Color(0x332578D1), blurRadius: 16, offset: Offset(0, 6)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'المشروع الوطني',
            textAlign: TextAlign.right,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onPrimary,
              fontSize: 19,
              fontWeight: FontWeight.w900,
              decoration: TextDecoration.none,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            'IP/Host: admin.ftth.iq  ·  اسحب للأسفل للتحديث',
            textAlign: TextAlign.right,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onPrimary.withOpacity(.78),
              fontSize: 11,
              decoration: TextDecoration.none,
            ),
          ),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              final cardWidth = (constraints.maxWidth - 14) / 3;
              return Wrap(
                textDirection: ui.TextDirection.rtl,
                spacing: 7,
                runSpacing: 7,
                children: [
                  for (final item in stats)
                    SizedBox(
                      width: cardWidth,
                      height: 58,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.onPrimary.withOpacity(.14),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: Theme.of(context).colorScheme.onPrimary.withOpacity(.2),
                          ),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(item.$3, size: 15, color: item.$4),
                            Text(
                              item.$2,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: item.$4,
                                fontWeight: FontWeight.w900,
                                fontSize: 13,
                                decoration: TextDecoration.none,
                              ),
                            ),
                            Text(
                              item.$1,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.onPrimary.withOpacity(.86),
                                fontSize: 9,
                                decoration: TextDecoration.none,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _empty(IconData icon, String text) => Padding(
        padding: const EdgeInsets.only(top: 90),
        child: Column(
          children: [
            Icon(icon, size: 54, color: Theme.of(context).colorScheme.outline),
            const SizedBox(height: 12),
            Text(text, textAlign: TextAlign.center),
          ],
        ),
      );
}

class _PulsingBell extends StatefulWidget {
  const _PulsingBell();

  @override
  State<_PulsingBell> createState() => _PulsingBellState();
}

class _PulsingBellState extends State<_PulsingBell>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 760),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _controller,
        child: Container(
          width: 42,
          height: 42,
          decoration: const BoxDecoration(
            color: Color(0x22E5484D),
            shape: BoxShape.circle,
          ),
          child: const Icon(
            Icons.notifications_active_rounded,
            color: Color(0xFFE5484D),
            size: 27,
          ),
        ),
        builder: (context, child) {
          final wave = math.sin(_controller.value * math.pi * 2);
          return Transform.rotate(
            angle: wave * .19,
            child: Transform.scale(
              scale: .96 + wave.abs() * .09,
              child: child,
            ),
          );
        },
      );
}


class _SmartQuery {
  final String text;
  final double? minDebt;
  final bool debtOnly;
  final int? maxDays;
  final bool expiredOnly;
  const _SmartQuery(this.text, this.minDebt, this.debtOnly, this.maxDays,
      this.expiredOnly);

  static _SmartQuery parse(String raw) {
    var t = raw.trim().toLowerCase();
    const ar = '٠١٢٣٤٥٦٧٨٩';
    for (var i = 0; i < 10; i++) {
      t = t.replaceAll(ar[i], '$i');
    }
    double? minDebt;
    var debtOnly = false;
    int? maxDays;
    var expired = false;
    final m = RegExp(r'(?:فوق|اكثر من|أكثر من|اكبر من|أكبر من)\s*(\d+)\s*(الف|ألف|الاف|آلاف)?')
        .firstMatch(t);
    if (m != null && RegExp(r'دين|ديون|مدين|مديون').hasMatch(t)) {
      var v = double.parse(m.group(1)!);
      if (m.group(2) != null) v *= 1000;
      minDebt = v;
      t = t.replaceFirst(m.group(0)!, ' ');
    }
    if (RegExp(r'ديون|دين|مدين|مديون').hasMatch(t)) {
      debtOnly = true;
      t = t.replaceAll(RegExp(r'ديون|دين|مديونين|مديون|مدينين|مدين'), ' ');
    }
    if (RegExp(r'هذا الاسبوع|هذا الأسبوع|ينتهون|ينتهي').hasMatch(t)) {
      maxDays = 7;
      t = t.replaceAll(
          RegExp(r'هذا الاسبوع|هذا الأسبوع|ينتهون|ينتهي'), ' ');
    }
    if (RegExp(r'هذا الشهر').hasMatch(t)) {
      maxDays = 30;
      t = t.replaceAll('هذا الشهر', ' ');
    }
    if (RegExp(r'منتهين|منتهي|منتهية').hasMatch(t)) {
      expired = true;
      t = t.replaceAll(RegExp(r'منتهين|منتهية|منتهي'), ' ');
    }
    return _SmartQuery(t.trim(), minDebt, debtOnly, maxDays, expired);
  }

  bool accepts(Subscriber s) {
    if (debtOnly && s.debt <= 0) return false;
    if (minDebt != null && s.debt <= minDebt!) return false;
    if (expiredOnly && s.status != SubStatus.expired) return false;
    if (maxDays != null &&
        (s.status == SubStatus.expired || s.daysLeft > maxDays!)) {
      return false;
    }
    return true;
  }
}
