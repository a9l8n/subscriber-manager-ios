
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

/// حالة الاتصال (الصفوف العليا) وحالة الاشتراك/الدين (البطاقات): فلتران مستقلان.
enum _Conn { all, online, offline }

enum _Sub { all, active, nearEnd, expired, debtors }

enum _Period { all, today, twoDays, week, month }

enum _Panel { all, portal }

enum _Sort { name, days, start, debt, price, phone, expired, nearEnd }

class SubscribersScreen extends StatefulWidget {
  final bool debtsOnly;
  final String? initialFilter;
  final String? initialSort;
  final ValueChanged<int>? onNavigate;
  final bool payMode;

  /// للاختبارات فقط: حالة بديلة بدل AppState.i.
  @visibleForTesting
  final AppState? state;
  const SubscribersScreen({
    super.key,
    this.state,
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
  AppState get _state => widget.state ?? AppState.i;
  final _search = TextEditingController();
  _Conn _conn = _Conn.all;
  _Sub _sub = _Sub.all;
  _Sort _sort = _Sort.name;
  _Panel _panel = _Panel.all;
  _Period _period = _Period.all;

  @override
  void initState() {
    super.initState();
    switch (widget.initialFilter) {
      case 'online':
        _conn = _Conn.online;
      case 'offline':
        _conn = _Conn.offline;
      case 'onlineActive':
        _conn = _Conn.online;
        _sub = _Sub.active;
      case 'offlineActive':
        _conn = _Conn.offline;
        _sub = _Sub.active;
      case 'nearEnd':
        _sub = _Sub.nearEnd;
      case 'expired':
        _sub = _Sub.expired;
    }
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
    return Subscriber(
      id: 'local:$customerId',
      name: '${customer['name'] ?? 'مشترك محلي'}',
      phone: '${customer['phone'] ?? customer['line'] ?? ''}',
      username:
          '${customer['username'] ?? customer['user'] ?? customer['profile'] ?? ''}',
      planType: '${customer['subscriptionName'] ?? customer['package'] ?? ''}',
      price: _number(customer['price']),
      debt: state.debtForCustomer(customer),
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

  List<Subscriber> _allCache = const [];
  String _allKey = '';
  String _viewKey = '';
  _View _viewCache = _View.empty;

  /// كل المشتركين (حساب الدين لكل واحد) يُعاد فقط عند تغيّر بيانات AppState أو اليوم.
  List<Subscriber> _allSubs(AppState state) {
    final key = '${state.revision}|${DateTime.now().day}';
    if (key != _allKey) {
      _allKey = key;
      _allCache = <Subscriber>[
        for (final row in state.subs) _portalSubscriber(row, state),
        for (final customer in state.unmatchedCustomers)
          _legacySubscriber(customer, state),
      ];
    }
    return _allCache;
  }

  bool _connOk(Subscriber s, _Conn c) => switch (c) {
        _Conn.all => true,
        _Conn.online => _isOnline(s),
        _Conn.offline => _isOffline(s),
      };

  bool _subOk(Subscriber s, _Sub v) => switch (v) {
        _Sub.all => true,
        _Sub.active => s.status == SubStatus.active,
        _Sub.nearEnd => s.status == SubStatus.nearEnd,
        _Sub.expired => s.status == SubStatus.expired,
        _Sub.debtors => s.debt > 0,
      };

  /// القائمة المفلترة والمرتبة + أعداد الإحصائيات، تُحسب مرة واحدة لكل تغيير.
  /// أعداد الأقراص تحسب مع فلتر الاشتراك الحالي، وأعداد البطاقات مع فلتر الاتصال
  /// الحالي، فيطابق كل رقم عدد الصفوف التي تظهر عند الضغط عليه.
  _View _view(AppState state) {
    final key = '${state.revision}|${DateTime.now().day}|${_search.text}|'
        '${_conn.index}|${_sub.index}|${_panel.index}|${_period.index}|'
        '${_sort.index}|${widget.debtsOnly}';
    if (key == _viewKey) return _viewCache;
    final all = _allSubs(state);
    final smart = _SmartQuery.parse(_search.text);
    final query = smart.text;
    final fatQ = RegExp(r'^(?:fat|فات)\s*0*(\d+)$').firstMatch(query.trim());
    final items = <Subscriber>[];
    final connN = List<int>.filled(_Conn.values.length, 0);
    final subN = List<int>.filled(_Sub.values.length, 0);
    for (final item in all) {
      if (widget.debtsOnly && item.debt <= 0) continue;
      if (_panel == _Panel.portal && item.raw['_localOnly'] == true) continue;
      if (fatQ != null) {
        if (!state.fatMatches(item.portalId, fatQ.group(1)!)) continue;
      } else if (query.isNotEmpty &&
          !'${item.name} ${item.phone} ${item.username} ${state.fatFor(item.portalId)}'
              .toLowerCase()
              .contains(query)) {
        continue;
      }
      if (!smart.accepts(item)) continue;
      final left = item.daysLeft;
      final inPeriod = switch (_period) {
        _Period.all => true,
        _Period.today => left <= 1 && item.status != SubStatus.expired,
        _Period.twoDays => left == 2 && item.status != SubStatus.expired,
        _Period.week => left <= 7 && item.status != SubStatus.expired,
        _Period.month => left <= 30 && item.status != SubStatus.expired,
      };
      if (!inPeriod) continue;
      final cOk = _connOk(item, _conn);
      final sOk = _subOk(item, _sub);
      if (sOk) {
        for (final c in _Conn.values) {
          if (_connOk(item, c)) connN[c.index]++;
        }
      }
      if (cOk) {
        for (final v in _Sub.values) {
          if (_subOk(item, v)) subN[v.index]++;
        }
      }
      if (cOk && sOk) items.add(item);
    }
    switch (_sort) {
      case _Sort.name:
        items.sort((a, b) => a.name.compareTo(b.name));
      case _Sort.days:
        items.sort((a, b) => a.daysLeft.compareTo(b.daysLeft));
      case _Sort.start:
        items.sort((a, b) => b.start.compareTo(a.start));
      case _Sort.debt:
        items.sort((a, b) => b.debt.compareTo(a.debt));
      case _Sort.price:
        items.sort((a, b) => b.price.compareTo(a.price));
      case _Sort.phone:
        items.sort((a, b) => a.phone.compareTo(b.phone));
      case _Sort.expired:
        items.sort((a, b) {
          final ea = a.status == SubStatus.expired ? 0 : 1;
          final eb = b.status == SubStatus.expired ? 0 : 1;
          return ea != eb ? ea.compareTo(eb) : b.daysLeft.compareTo(a.daysLeft);
        });
      case _Sort.nearEnd:
        items.sort((a, b) {
          final ea = a.status == SubStatus.nearEnd ? 0 : 1;
          final eb = b.status == SubStatus.nearEnd ? 0 : 1;
          return ea != eb ? ea.compareTo(eb) : a.daysLeft.compareTo(b.daysLeft);
        });
    }
    _viewKey = key;
    return _viewCache = _View(
      items: items,
      connCount: connN,
      subCount: subN,
    );
  }

  Color _color(SubStatus status) => switch (status) {
        SubStatus.active => AppTheme.active,
        SubStatus.nearEnd => AppTheme.nearEnd,
        SubStatus.expired => AppTheme.expired,
      };

  bool _isOnline(Subscriber s) => s.connected && !s.suspended;
  bool _isOffline(Subscriber s) =>
      s.panelId != null && !_isOnline(s) && s.status != SubStatus.expired;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _state,
        builder: (context, _) {
          final state = _state;
          final view = _view(state);
          final items = view.items;
          final inset = MediaQuery.paddingOf(context);
          final indexOf = <String, int>{
            for (var i = 0; i < items.length; i++) items[i].id: i,
          };
          final Widget body;
          if (state.loading && items.isEmpty) {
            body = SliverList.list(children: [
              for (var i = 0; i < 6; i++) const Shimmer(height: 68),
            ]);
          } else if (state.error != null && items.isEmpty) {
            body = SliverToBoxAdapter(
                child: _empty(Icons.cloud_off_outlined, state.error!));
          } else if (items.isEmpty) {
            body = SliverToBoxAdapter(
                child: _empty(
                    Icons.people_outline_rounded, 'لا توجد اشتراكات مطابقة'));
          } else {
            body = SliverList.builder(
              itemCount: items.length,
              findChildIndexCallback: (key) {
                if (key is ValueKey<String>) return indexOf[key.value];
                return null;
              },
              itemBuilder: (context, i) => KeyedSubtree(
                key: ValueKey<String>(items[i].id),
                child: _card(context, items[i]),
              ),
            );
          }
          return RefreshIndicator(
            onRefresh: state.refresh,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: CustomScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(14, inset.top + 6, 14, 0),
                      sliver: SliverToBoxAdapter(
                          child: _header(state, view)),
                    ),
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      sliver: body,
                    ),
                    // الشريط السفلي عائم: مساحة كاملة تحت آخر مشترك
                    SliverToBoxAdapter(
                        child: SizedBox(height: inset.bottom + 124)),
                  ],
                ),
              ),
            ),
          );
        },
      );

  String get _subLabel => switch (_sub) {
        _Sub.all => 'الحالة',
        _Sub.active => 'ساري',
        _Sub.nearEnd => 'قريب الانتهاء',
        _Sub.expired => 'منتهي',
        _Sub.debtors => 'مدينون',
      };

  String get _sortLabel => switch (_sort) {
        _Sort.name => 'الاسم',
        _Sort.days => 'الأيام المتبقية',
        _Sort.start => 'تاريخ البدء',
        _Sort.debt => 'الدين',
        _Sort.price => 'السعر',
        _Sort.phone => 'الهاتف',
        _Sort.expired => 'المنتهية أولاً',
        _Sort.nearEnd => 'قرب الانتهاء',
      };

  Widget _header(AppState state, _View view) {
    final cs = Theme.of(context).colorScheme;
    final hasDrawer = Scaffold.maybeOf(context)?.hasDrawer ?? false;
    final shown = view.items.length;
    final total = view.connCount[_Conn.all.index];
    final unfiltered = _conn == _Conn.all &&
        _sub == _Sub.all &&
        _search.text.trim().isEmpty &&
        _panel == _Panel.all;
    final title = widget.debtsOnly ? 'المدينون' : 'المشتركون';
    final count = unfiltered
        ? (widget.debtsOnly ? '$shown مدين' : 'إدارة $shown مشترك')
        : '$shown نتيجة';
    final sub = [
      count,
      'الترتيب: $_sortLabel',
      if (_panel == _Panel.portal) 'المشروع الوطني فقط',
    ].join(' · ');
    Widget square(IconData icon, String tip, VoidCallback? onTap) => SizedBox(
          width: 44,
          height: 44,
          child: onTap == null
              ? null
              : Material(
                  color: cs.surface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(color: cs.outlineVariant),
                  ),
                  child: IconButton(
                    tooltip: tip,
                    onPressed: onTap,
                    icon: Icon(icon, size: 22),
                  ),
                ),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        square(Icons.menu_rounded, 'القائمة',
            hasDrawer ? () => Scaffold.of(context).openDrawer() : null),
        Expanded(
          child: Column(children: [
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Text(title,
                  style: const TextStyle(
                      fontSize: 22, fontWeight: FontWeight.w900)),
              const SizedBox(width: 8),
              Icon(Icons.groups_rounded, color: cs.primary, size: 24),
            ]),
            Text(sub,
                style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
          ]),
        ),
        square(Icons.tune_rounded, 'ترتيب وخيارات', _chooseSort),
      ]),
      const SizedBox(height: 12),
      _searchRow(),
      if (state.fatLoading) ...[
        const SizedBox(height: 8),
        LinearProgressIndicator(
            value: state.fatTotal == 0 ? null : state.fatDone / state.fatTotal),
        const SizedBox(height: 4),
        Text('جاري تحميل بيانات الـ FAT: ${state.fatDone}/${state.fatTotal}',
            style: const TextStyle(fontSize: 12)),
      ],
      const SizedBox(height: 10),
      // حالة الاتصال
      Row(children: [
        _connPill('الكل', total, _Conn.all, null),
        const SizedBox(width: 6),
        _connPill('متصل', view.connCount[_Conn.online.index], _Conn.online,
            AppTheme.active),
        const SizedBox(width: 6),
        _connPill('غير متصل', view.connCount[_Conn.offline.index],
            _Conn.offline, cs.onSurfaceVariant),
        const SizedBox(width: 6),
        _statusMenu(),
      ]),
      const SizedBox(height: 10),
      // حالة الاشتراك والديون
      Row(children: [
        _statTile('ساري', view.subCount[_Sub.active.index],
            Icons.verified_outlined, AppTheme.active, _Sub.active),
        _statTile('قريب الانتهاء', view.subCount[_Sub.nearEnd.index],
            Icons.schedule_rounded, AppTheme.nearEnd, _Sub.nearEnd),
        _statTile('منتهي', view.subCount[_Sub.expired.index],
            Icons.event_busy_rounded, AppTheme.expired, _Sub.expired),
        _statTile('مدينون', view.subCount[_Sub.debtors.index],
            Icons.payments_outlined, AppTheme.expired, _Sub.debtors),
      ]),
      if (state.pendingExternal.isNotEmpty) ...[
        const SizedBox(height: 8),
        _externalBanner(state),
      ],
      const SizedBox(height: 12),
    ]);
  }

  Widget _connPill(String label, int count, _Conn value, Color? dot) {
    final cs = Theme.of(context).colorScheme;
    final selected = _conn == value;
    final fg = selected ? cs.onPrimary : cs.onSurface;
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => setState(() => _conn = value),
        child: Container(
          height: 38,
          decoration: BoxDecoration(
            color: selected ? cs.primary : cs.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
                color: selected ? cs.primary : cs.outlineVariant, width: 1),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (dot != null) ...[
                Container(
                    width: 8,
                    height: 8,
                    decoration:
                        BoxDecoration(color: dot, shape: BoxShape.circle)),
                const SizedBox(width: 5),
              ],
              Text(label,
                  style: TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w700, color: fg)),
              const SizedBox(width: 6),
              Text('$count',
                  style: TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w900, color: fg)),
            ]),
          ),
        ),
      ),
    );
  }

  /// قائمة «الحالة»: نفس فلتر بطاقات الاشتراك (مرآة لها، لا فلتر ثانٍ).
  Widget _statusMenu() {
    final cs = Theme.of(context).colorScheme;
    final on = _sub != _Sub.all;
    return PopupMenuButton<_Sub>(
      tooltip: 'حالة الاشتراك',
      color: cs.surface,
      onSelected: (v) => setState(() => _sub = v),
      itemBuilder: (_) => const [
        PopupMenuItem(value: _Sub.all, child: Text('كل الحالات')),
        PopupMenuItem(value: _Sub.active, child: Text('ساري')),
        PopupMenuItem(value: _Sub.nearEnd, child: Text('قريب الانتهاء')),
        PopupMenuItem(value: _Sub.expired, child: Text('منتهي')),
        PopupMenuItem(value: _Sub.debtors, child: Text('مدينون')),
      ],
      child: Container(
        height: 38,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: on ? cs.primary.withOpacity(.12) : cs.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
              color: on ? cs.primary : cs.outlineVariant, width: 1),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(_subLabel,
              style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: on ? cs.primary : cs.onSurface)),
          Icon(Icons.keyboard_arrow_down_rounded,
              size: 18, color: on ? cs.primary : cs.onSurfaceVariant),
        ]),
      ),
    );
  }

  Widget _externalBanner(AppState state) {
    final cs = Theme.of(context).colorScheme;
    const c = AppTheme.nearEnd;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
            builder: (_) => const ExternalActivationsScreen()),
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: c.withOpacity(.12),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: c.withOpacity(.6)),
        ),
        child: Row(children: [
          Icon(Icons.cell_tower_rounded,
              color: AppTheme.legible(c, cs.surface), size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${state.pendingExternal.length} تفعيل خارجي بانتظار المراجعة',
                      style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          color: cs.onSurface)),
                  Text('تجديد تمّ من موقع اللوحة — راجِعه وأضِف الدين',
                      style:
                          TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                ]),
          ),
          Icon(Icons.chevron_left_rounded, color: cs.onSurfaceVariant),
        ]),
      ),
    );
  }

  Widget _searchRow() {
    final cs = Theme.of(context).colorScheme;
    OutlineInputBorder border() => OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: cs.outlineVariant),
        );
    return TextField(
      controller: _search,
      onChanged: (v) {
        if (RegExp(r'^\s*(fat|فات)', caseSensitive: false).hasMatch(v)) {
          _state.loadFats();
        }
        setState(() {});
      },
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: 'ابحث بالاسم، اليوزر، الهاتف أو FAT …',
        hintStyle: TextStyle(fontSize: 13.5, color: cs.onSurfaceVariant),
        filled: true,
        fillColor: cs.surface,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(vertical: 14),
        prefixIcon: Icon(Icons.search_rounded, color: cs.onSurface),
        suffixIcon: _search.text.isEmpty
            ? null
            : IconButton(
                onPressed: () {
                  _search.clear();
                  setState(() {});
                },
                icon: const Icon(Icons.close_rounded)),
        border: border(),
        enabledBorder: border(),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: cs.primary, width: 1.4),
        ),
      ),
    );
  }

  /// بطاقة إحصاء قابلة للضغط (حالة الاشتراك/الدين). الضغط مرة ثانية يلغي الفلتر.
  Widget _statTile(
      String label, int count, IconData icon, Color color, _Sub value) {
    final cs = Theme.of(context).colorScheme;
    final selected = _sub == value;
    final c = AppTheme.legible(color, cs.surface);
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => setState(() => _sub = selected ? _Sub.all : value),
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 3),
          padding: const EdgeInsets.symmetric(vertical: 9),
          decoration: BoxDecoration(
            color: color.withOpacity(selected ? .16 : .08),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
                color: color.withOpacity(selected ? .9 : .4), width: 1),
          ),
          child: Column(children: [
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Text('$count',
                  style: TextStyle(
                      color: c, fontSize: 19, fontWeight: FontWeight.w900)),
              const SizedBox(width: 4),
              Icon(icon, size: 16, color: c),
            ]),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(label,
                  maxLines: 1,
                  style: TextStyle(fontSize: 11, color: cs.onSurface)),
            ),
          ]),
        ),
      ),
    );
  }

  Future<void> _ensurePhone(Subscriber item) async {
    if (item.phone.replaceAll(RegExp(r'[^0-9]'), '').length >= 8) return;
    final got = await _state.fetchPhoneFor(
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

  Future<void> _call(Subscriber item) async {
    await _ensurePhone(item);
    if (!mounted) return;
    final p = item.phone.replaceAll(RegExp(r'[^0-9+]'), '');
    if (p.length < 8) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('رقم الهاتف غير محفوظ لهذا المشترك')));
      return;
    }
    final ok = await launchUrl(Uri(scheme: 'tel', path: p));
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تعذر فتح الاتصال على هذا الجهاز')));
    }
  }

  void _openDetail(Subscriber item,
      {bool renew = false, bool pay = false}) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => SubscriberDetailScreen(
        sub: item,
        onNavigate: widget.onNavigate,
        autoRenew: renew,
        autoPayment: pay || widget.payMode,
      ),
    ));
  }

  Widget _card(BuildContext context, Subscriber item) {
    final cs = Theme.of(context).colorScheme;
    final settings = _state.settings;
    final showDebt = settings['showDebtOnCards'] != false;
    final showDate = settings['showDateTime'] != false;
    final showBadge = settings['showDebtReminderBadge'] != false;
    final expired = item.status == SubStatus.expired;
    final local = item.panelId == null;
    // الشاشات الضيقة: نخفي الأفاتار ليبقى مكان كافٍ للاسم والمبلغ
    final narrow = MediaQuery.sizeOf(context).width < 390;
    // ألوان النصوص تُضبط لتبقى مقروءة فوق سطح البطاقة بكل الثيمات
    Color tone(Color c) => AppTheme.legible(c, cs.surface);
    final dotColor = item.suspended
        ? AppTheme.nearEnd
        : item.connected
            ? AppTheme.active
            : cs.onSurfaceVariant;
    final connColor = tone(dotColor);
    final statusColor = tone(_color(item.status));
    final connText = local
        ? 'محلي'
        : item.suspended
            ? 'معلّق'
            : item.connected
                ? 'متصل'
                : 'غير متصل';
    final days = item.daysLeft;
    final daysText = expired
        ? 'منتهي'
        : days <= 0
            ? 'اليوم'
            : '$days يوم';
    final fat = _state.fatFor(item.portalId);
    final pendingExt = item.portalId.isNotEmpty &&
        _state.pendingExternal.any(
            (e) => '${(e['self'] as Map?)?['id'] ?? ''}' == item.portalId);
    final hasDebt = item.debt > 0;
    final debtColor = tone(AppTheme.expired);
    final okColor = tone(AppTheme.active);
    return Dismissible(
      key: ValueKey('sw_${item.id}'),
      direction: DismissDirection.horizontal,
      background: _swipeBg(cs.primary, cs.onPrimary, Icons.refresh_rounded,
          'جدّد', AlignmentDirectional.centerStart),
      secondaryBackground: _swipeBg(AppTheme.active, Colors.white,
          Icons.chat_rounded, 'تذكير واتساب', AlignmentDirectional.centerEnd),
      confirmDismiss: (dir) async {
        // السحب لا يحذف الصف: يفتح الإجراء فقط
        if (dir == DismissDirection.startToEnd) {
          _openDetail(item, renew: true);
        } else {
          _sendTemplate(
              item,
              hasDebt && !expired
                  ? MessageTemplates.debtReminder
                  : MessageTemplates.expiryReminder);
        }
        return false;
      },
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Material(
          color: cs.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: cs.outlineVariant),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => _openDetail(item),
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(10, 8, 0, 8),
              child: Row(children: [
                if (!narrow) ...[
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                        color: cs.primary.withOpacity(.14),
                        shape: BoxShape.circle),
                    child: Icon(Icons.person_rounded,
                        size: 22, color: cs.primary),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(item.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w800,
                                color: cs.onSurface)),
                        const SizedBox(height: 2),
                        Row(children: [
                          Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                  color: dotColor, shape: BoxShape.circle)),
                          const SizedBox(width: 4),
                          Flexible(
                            flex: 2,
                            child: Text(connText,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: connColor)),
                          ),
                          if (fat.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            Container(
                                width: 1,
                                height: 11,
                                color: cs.outlineVariant),
                            const SizedBox(width: 6),
                            Flexible(
                              flex: 3,
                              child: Text(fat,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 11.5,
                                      color: cs.onSurfaceVariant)),
                            ),
                          ],
                        ]),
                        if (showDate || pendingExt)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Wrap(spacing: 6, children: [
                              if (showDate)
                                Text(
                                    DateFormat('yyyy/MM/dd', 'en')
                                        .format(item.start.toLocal()),
                                    style: TextStyle(
                                        fontSize: 10.5,
                                        color: cs.onSurfaceVariant)),
                              if (pendingExt) ...[
                                GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () => Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                        builder: (_) =>
                                            const ExternalActivationsScreen()),
                                  ),
                                  child: Text('تفعيل خارجي ›',
                                      style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w800,
                                          color: tone(AppTheme.nearEnd))),
                                ),
                              ],
                            ]),
                          ),
                      ]),
                ),
                const SizedBox(width: 6),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: _color(item.status).withOpacity(.1),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                        color: _color(item.status).withOpacity(.7)),
                  ),
                  child: Text(daysText,
                      style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          color: statusColor)),
                ),
                if (showDebt) ...[
                  const SizedBox(width: 8),
                  Flexible(
                    flex: 0,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 112),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: hasDebt
                            ? Row(mainAxisSize: MainAxisSize.min, children: [
                                if (showBadge)
                                  GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () => _sendTemplate(
                                        item, MessageTemplates.debtReminder),
                                    child: Icon(Icons.paid_outlined,
                                        size: 17, color: debtColor),
                                  ),
                                if (showBadge) const SizedBox(width: 4),
                                Text(
                                    'دين ${NumberFormat('#,###', 'en').format(item.debt)} د.ع',
                                    style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w800,
                                        color: debtColor)),
                              ])
                            : Row(mainAxisSize: MainAxisSize.min, children: [
                                Icon(Icons.check_circle_outline_rounded,
                                    size: 16, color: okColor),
                                const SizedBox(width: 4),
                                Text('لا يوجد دين',
                                    style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: okColor)),
                              ]),
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 2),
                Container(width: 1, height: 28, color: cs.outlineVariant),
                PopupMenuButton<String>(
                  tooltip: 'إجراءات',
                  padding: EdgeInsets.zero,
                  icon: Icon(Icons.more_vert_rounded,
                      size: 20, color: cs.onSurface),
                  color: cs.surface,
                  onSelected: (v) {
                    switch (v) {
                      case 'renew':
                        _openDetail(item, renew: true);
                      case 'pay':
                        _openDetail(item, pay: true);
                      case 'call':
                        _call(item);
                      case 'wa':
                        _whatsapp(item);
                      case 'remind':
                        _sendTemplate(
                            item,
                            hasDebt && !expired
                                ? MessageTemplates.debtReminder
                                : MessageTemplates.expiryReminder);
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                        value: 'renew',
                        child: ListTile(
                            dense: true,
                            leading: Icon(Icons.autorenew_rounded),
                            title: Text('تجديد'))),
                    PopupMenuItem(
                        value: 'pay',
                        child: ListTile(
                            dense: true,
                            leading: Icon(Icons.south_rounded),
                            title: Text('تسديد'))),
                    PopupMenuItem(
                        value: 'call',
                        child: ListTile(
                            dense: true,
                            leading: Icon(Icons.call_rounded),
                            title: Text('اتصال'))),
                    PopupMenuItem(
                        value: 'wa',
                        child: ListTile(
                            dense: true,
                            leading: Icon(Icons.chat_rounded),
                            title: Text('واتساب'))),
                    PopupMenuItem(
                        value: 'remind',
                        child: ListTile(
                            dense: true,
                            leading: Icon(Icons.notifications_active_outlined),
                            title: Text('تذكير واتساب'))),
                  ],
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _swipeBg(Color c, Color fg, IconData icon, String label,
      AlignmentGeometry a) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 20),
      alignment: a,
      decoration: BoxDecoration(
        color: c,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, color: fg),
        const SizedBox(width: 8),
        Text(label, style: TextStyle(color: fg, fontWeight: FontWeight.w800)),
      ]),
    );
  }

  Future<void> _chooseSort() async {
    final chosen = await showModalBottomSheet<_Sort>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setS) => SafeArea(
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
            SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 22),
              secondary: const Icon(Icons.public_rounded),
              title: const Text('المشروع الوطني فقط',
                  textAlign: TextAlign.right),
              subtitle: const Text('إخفاء المشتركين المحليين بلا اشتراك بوابة',
                  textAlign: TextAlign.right),
              value: _panel == _Panel.portal,
              onChanged: (v) {
                setState(() => _panel = v ? _Panel.portal : _Panel.all);
                setS(() {});
              },
            ),
            const Divider(height: 1),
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
      ),
    );
    if (chosen != null && mounted) setState(() => _sort = chosen);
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

/// نتيجة الفلترة المخزّنة: الصفوف المعروضة + أعداد الإحصائيات.
class _View {
  final List<Subscriber> items;
  final List<int> connCount; // بترتيب _Conn
  final List<int> subCount; // بترتيب _Sub
  const _View({
    required this.items,
    required this.connCount,
    required this.subCount,
  });
  static const empty = _View(
      items: [], connCount: [0, 0, 0], subCount: [0, 0, 0, 0, 0]);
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
