import 'dart:ui' as ui;

import 'debt_control_screen.dart';
import 'desktop/subscriber_columns.dart';
import '../services/smart/signal_cache.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/optical_signal.dart';
import '../core/status_palette.dart';
import '../core/theme.dart';
import '../models/subscriber.dart';
import '../services/app_state.dart';
import '../widgets/reminder_sheet.dart';
import '../widgets/rx_sync_strip.dart';
import '../services/message_templates.dart';
import '../services/reminder_log.dart';
import '../services/smart/smart_engine.dart';
import '../services/smart/smart_groups.dart';
import '../services/smart/smart_index.dart';
import '../services/smart/smart_query.dart';
import '../widgets/fx.dart';
import 'external_activations_screen.dart';
import 'receipt_screen.dart';
import 'subscriber_detail_screen.dart';

/// حالة الاتصال والاشتراك والدين: ثلاثة فلاتر مستقلة تُجمع دون تعارض.
enum _Conn { all, online, offline, unknown }

enum _SubF { all, active, nearEnd, expired }

/// أوضاع مساحة العمل الذكية.
enum _Mode { all, priority, subscriptions, finance, network }

enum _Period { all, today, twoDays, week, month }

enum _Sort {
  auto,
  name,
  days,
  start,
  debt,
  price,
  phone,
  expired,
  nearEnd,
  smart
}

const _modeNames = {
  _Mode.all: 'الكل',
  _Mode.priority: 'الأولوية',
  _Mode.subscriptions: 'الاشتراكات',
  _Mode.finance: 'المالية',
  _Mode.network: 'الشبكة',
};

class SubscribersScreen extends StatefulWidget {
  final bool debtsOnly;
  final String? initialFilter;
  final String? initialSort;
  final ValueChanged<int>? onNavigate;
  final bool payMode;

  /// قائمة مفلترة بمشتركين محددين (إشعار مجمّع مثل عطل فات).
  final Set<String>? onlyIds;

  /// القائمة مفتوحة من إشعار: نطاق مستقل. لا تقرأ وضع العرض المحفوظ للتبويب الرئيسي (يبدأ «الكل»
  /// حتى لا يُخفي وضعٌ محفوظ بعض مشتركي الإشعار)، ولا تكتب شيئاً فوق فلاتر التبويب الرئيسي.
  final bool notifScope;

  /// للاختبارات فقط: حالة بديلة بدل AppState.i.
  @visibleForTesting
  final AppState? state;
  const SubscribersScreen({
    super.key,
    this.state,
    this.payMode = false,
    this.onlyIds,
    this.notifScope = false,
    this.debtsOnly = false,
    this.initialFilter,
    this.initialSort,
    this.openAdvancedFilters = false,
    this.fiberMonitor = false,
    this.onNavigate,
  });
  final bool openAdvancedFilters;
  final bool fiberMonitor;

  @override
  State<SubscribersScreen> createState() => _SubscribersScreenState();
}

class _SubscribersScreenState extends State<SubscribersScreen> {
  AppState get _state => widget.state ?? AppState.i;
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  _Conn _conn = _Conn.all;
  _SubF _sub = _SubF.all;
  bool _debtOnly = false;
  _Mode _mode = _Mode.all;
  _Sort _sort = _Sort.auto;
  _Period _period = _Period.all;
  String? _groupId;
  bool _detailed = false;
  bool _selecting = false;
  final Set<String> _selected = <String>{};

  SubscriberColumnLayout _columns = SubscriberColumnLayout.standard;
  String? _detailId;
  final _detailWidth = ValueNotifier<double>(420);

  Future<void> _loadColumns() async {
    try {
      final layout = await SubscriberColumnLayout.load();
      if (mounted) setState(() => _columns = layout);
    } on MissingPluginException {
      // The standard layout stays usable when preferences are unavailable.
    } on PlatformException {
      // The standard layout stays usable when preferences are unavailable.
    }
  }

  Future<void> _editColumns() async {
    final chosen = await showDialog<SubscriberColumnLayout>(
      context: context,
      builder: (_) => SubscriberColumnsDialog(layout: _columns),
    );
    if (chosen == null || !mounted) return;
    try {
      if (await chosen.save()) {
        if (mounted) setState(() => _columns = chosen);
        return;
      }
    } on MissingPluginException {
      // Keep the last saved layout.
    } on PlatformException {
      // Keep the last saved layout.
    }
    if (mounted) _toast('تعذّر حفظ تفضيلات الأعمدة');
  }

  String _viewKey = '';
  _View _viewCache = _View.empty;

  @override
  void initState() {
    super.initState();
    _debtOnly = widget.debtsOnly;
    if (defaultTargetPlatform == TargetPlatform.windows) {
      if (widget.fiberMonitor) {
        _columns = SubscriberColumnLayout.fiber;
      } else {
        _loadColumns();
      }
    }
    if (widget.openAdvancedFilters) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ModalRoute.of(context)?.isCurrent == true) {
          _advancedFilters();
        }
      });
    }
    final ui = _state.settings['subscribersUi'];
    if (ui is Map) {
      _detailed = ui['card'] == 'detailed';
      if (!widget.notifScope) {
        final m = '${ui['mode'] ?? ''}';
        for (final v in _Mode.values) {
          if (v.name == m) _mode = v;
        }
      }
    }
    switch (widget.initialFilter) {
      case 'online':
        _conn = _Conn.online;
      case 'offline':
        _conn = _Conn.offline;
      case 'onlineActive':
        _conn = _Conn.online;
        _sub = _SubF.active;
      case 'offlineActive':
        _conn = _Conn.offline;
        _sub = _SubF.active;
      case 'nearEnd':
        _sub = _SubF.nearEnd;
      case 'expired':
        _sub = _SubF.expired;
      case 'debtors':
        _debtOnly = true;
      case 'priority':
        _mode = _Mode.priority;
      case 'remind':
      case 'weak':
      case 'network':
      case 'renew':
      case 'overdue':
      case 'promise':
      case 'suspended':
      case 'fav':
      case 'offlineGroup':
        _groupId = widget.initialFilter == 'offlineGroup'
            ? 'offline'
            : widget.initialFilter;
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
            'name' => _Sort.name,
            _ => _Sort.auto,
          };
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    _detailWidth.dispose();
    super.dispose();
  }

  void _savePrefs() {
    // بنطاق الإشعار نحفظ شكل البطاقة فقط، ونُبقي الوضع المحفوظ للتبويب الرئيسي كما هو.
    var mode = _mode.name;
    if (widget.notifScope) {
      final ui = _state.settings['subscribersUi'];
      mode = ui is Map && ui['mode'] != null ? '${ui['mode']}' : _Mode.all.name;
    }
    _state.setSetting('subscribersUi',
        {'mode': mode, 'card': _detailed ? 'detailed' : 'compact'});
  }

  // ---------------------------------------------------------------- الفلترة

  bool _connOk(SmartRow r, _Conn c) => switch (c) {
        _Conn.all => true,
        _Conn.online => r.online,
        _Conn.offline => r.offline,
        // حالة الاتصال مجهولة: لا متصل ولا مؤكد انقطاعه (موقوف، منتهٍ، أو بلا بيانات من البوابة)
        _Conn.unknown => !r.online && !r.offline,
      };

  bool _subOk(Subscriber s, _SubF v) => switch (v) {
        _SubF.all => true,
        _SubF.active => s.status == SubStatus.active,
        _SubF.nearEnd => s.status == SubStatus.nearEnd,
        _SubF.expired => s.status == SubStatus.expired,
      };

  bool _modeOk(SmartRow r, _Mode m) {
    final v = r.verdict;
    final s = r.sub;
    return switch (m) {
      _Mode.all => true,
      _Mode.priority => v.inPriority,
      _Mode.subscriptions => s.status != SubStatus.active || v.needsReminder,
      _Mode.finance => s.debt > 0 || v.promiseDue,
      _Mode.network => v.offline || v.weakSignal || s.suspended,
    };
  }

  SmartGroup? _group(String? id) {
    if (id == null) return null;
    for (final g in SmartGroups.builtIn) {
      if (g.id == id) return g;
    }
    for (final g in SmartGroups.customFrom(_state.settings['smartGroups'])) {
      if (g.id == id) return g;
    }
    return null;
  }

  Comparator<SmartRow> _comparator(_Sort sort) {
    int tie(SmartRow a, SmartRow b) {
      final n = a.sub.name.compareTo(b.sub.name);
      return n != 0 ? n : a.sub.id.compareTo(b.sub.id);
    }

    int by(int c, SmartRow a, SmartRow b) => c != 0 ? c : tie(a, b);
    final effective = sort != _Sort.auto
        ? sort
        : switch (_mode) {
            _Mode.all => _Sort.name,
            _Mode.priority => _Sort.smart,
            _Mode.subscriptions => _Sort.days,
            _Mode.finance => _Sort.debt,
            _Mode.network => _Sort.smart,
          };
    return switch (effective) {
      _Sort.smart => (a, b) =>
          by(b.verdict.score.compareTo(a.verdict.score), a, b),
      _Sort.days => (a, b) =>
          by(a.sub.daysLeft.compareTo(b.sub.daysLeft), a, b),
      _Sort.start => (a, b) => by(b.sub.start.compareTo(a.sub.start), a, b),
      _Sort.debt => (a, b) => by(b.sub.debt.compareTo(a.sub.debt), a, b),
      _Sort.price => (a, b) => by(b.sub.price.compareTo(a.sub.price), a, b),
      _Sort.phone => (a, b) => by(a.sub.phone.compareTo(b.sub.phone), a, b),
      _Sort.expired => (a, b) {
          final ea = a.sub.status == SubStatus.expired ? 0 : 1;
          final eb = b.sub.status == SubStatus.expired ? 0 : 1;
          return by(
              ea != eb ? ea.compareTo(eb) : b.sub.daysLeft.compareTo(a.sub.daysLeft),
              a,
              b);
        },
      _Sort.nearEnd => (a, b) {
          final ea = a.sub.status == SubStatus.nearEnd ? 0 : 1;
          final eb = b.sub.status == SubStatus.nearEnd ? 0 : 1;
          return by(
              ea != eb ? ea.compareTo(eb) : a.sub.daysLeft.compareTo(b.sub.daysLeft),
              a,
              b);
        },
      _ => (a, b) => tie(a, b),
    };
  }

  /// القائمة المفلترة والمرتبة + أعداد الإحصائيات، تُحسب مرة واحدة لكل تغيير.
  /// عدّاد كل فلتر يُحسب مع تطبيق الفلاتر الأخرى، فيطابق عدد الصفوف الذي يظهر عند الضغط عليه.
  _View _view(AppState state) {
    final t = DateTime.now();
    final key = '${state.revision}|${_rxAffectsView ? state.rxRevision : 0}|${t.day}|${_search.text}|${_conn.index}|'
        '${_sub.index}|$_debtOnly|${_mode.index}|${_period.index}|'
        '${_sort.index}|$_groupId|${widget.onlyIds?.length}';
    if (key == _viewKey) return _viewCache;
    final index = SmartIndex.of(state, now: t);
    final q = SmartQuery.parse(_search.text);
    final fatQ = RegExp(r'^(?:fat|فات)\s*0*(\d+)$')
        .firstMatch(_search.text.trim().toLowerCase());
    final group = _group(_groupId);
    final items = <SmartRow>[];
    final connN = List<int>.filled(_Conn.values.length, 0);
    final subN = List<int>.filled(_SubF.values.length, 0);
    final modeN = List<int>.filled(_Mode.values.length, 0);
    var debtN = 0;
    for (final r in index.rows) {
      final s = r.sub;
      final only = widget.onlyIds;
      if (only != null && !only.contains(s.portalId) && !only.contains(s.id)) continue;
      if (fatQ != null) {
        if (!state.fatMatches(s.portalId, fatQ.group(1)!)) continue;
      } else {
        if (!q.accepts(s, r.verdict)) continue;
        if (!q.textMatches(r.haystack, r.phoneDigits)) continue;
      }
      if (group != null && !group.test(s, r.verdict, r.favorite)) continue;
      final left = s.daysLeft;
      final live = s.status != SubStatus.expired;
      final inPeriod = switch (_period) {
        _Period.all => true,
        _Period.today => left <= 1 && live,
        _Period.twoDays => left == 2 && live,
        _Period.week => left <= 7 && live,
        _Period.month => left <= 30 && live,
      };
      if (!inPeriod) continue;
      final cOk = _connOk(r, _conn);
      final sOk = _subOk(s, _sub);
      final dOk = !_debtOnly || s.debt > 0;
      final mOk = _modeOk(r, _mode);
      if (sOk && dOk && mOk) {
        for (final c in _Conn.values) {
          if (_connOk(r, c)) connN[c.index]++;
        }
      }
      if (cOk && dOk && mOk) {
        for (final v in _SubF.values) {
          if (_subOk(s, v)) subN[v.index]++;
        }
      }
      if (cOk && sOk && mOk && s.debt > 0) debtN++;
      if (cOk && sOk && dOk) {
        for (final m in _Mode.values) {
          if (_modeOk(r, m)) modeN[m.index]++;
        }
      }
      if (cOk && sOk && dOk && mOk) items.add(r);
    }
    items.sort(_comparator(_sort));
    _viewKey = key;
    return _viewCache = _View(
      items: items,
      connCount: connN,
      subCount: subN,
      modeCount: modeN,
      debtCount: debtN,
      query: q,
    );
  }

  // ------------------------------------------------------------------ بناء

  /// بيانات التطبيق + نبضة قراءات الإشارة فقط (القراءة الجديدة تحدّث المؤشرات والفلاتر
  /// المعتمدة على الإشارة بلا إعادة بناء الفهرس ولا إعادة حساب الديون).
  late final Listenable _listen = Listenable.merge([_state, _state.rxTick]);
  bool get _rxAffectsView => _mode == _Mode.network || _mode == _Mode.priority ||
      _groupId == 'weak' || _groupId == 'network' ||
      SmartQuery.parse(_search.text).hasStructured;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _rxAffectsView ? _listen : _state,
        builder: (context, _) {
          final state = _state;
          final view = _view(state);
          final items = view.items;
          final desktop = defaultTargetPlatform == TargetPlatform.windows;
          final width = MediaQuery.sizeOf(context).width;
          final desktopTable = desktop && width >= 900;
          final sideBySide = desktopTable && width >= 1180;
          final detail = sideBySide && _detailId != null
              ? SmartIndex.of(state).rows
                  .where((row) => row.sub.id == _detailId)
                  .firstOrNull?.sub
              : null;
          // الظاهرون أولاً بمزامنة الباور (حقل عادي؛ لا يُعيد البناء)
          if (widget.onlyIds == null) {
            state.rxVisible = {
              for (final r in items.take(40)) r.sub.username
            };
          }
          final inset = MediaQuery.paddingOf(context);
          final indexOf = <String, int>{
            for (var i = 0; i < items.length; i++) items[i].sub.id: i,
          };
          final Widget body;
          if (state.loading && items.isEmpty) {
            body = SliverList.list(children: [
              for (var i = 0; i < 6; i++) const Shimmer(height: 78),
            ]);
          } else if (state.error != null && items.isEmpty) {
            body = SliverToBoxAdapter(
                child: _empty(Icons.cloud_off_outlined, state.error!));
          } else if (items.isEmpty) {
            body = SliverToBoxAdapter(
                child: _empty(
                    Icons.people_outline_rounded, 'ماكو اشتراكات مطابقة'));
          } else {
            body = SliverList.builder(
              itemCount: items.length,
              findChildIndexCallback: (key) {
                if (key is ValueKey<String>) return indexOf[key.value];
                return null;
              },
              itemBuilder: (context, i) => KeyedSubtree(
                key: ValueKey<String>(items[i].sub.id),
                child: RepaintBoundary(child: _SignalSubscriberCard(
                  state: state, row: items[i],
                  builder: (context, row) => desktopTable
                      ? _desktopRow(context, row: row, openInPanel: sideBySide)
                      : _card(context, row),
                )),
              ),
            );
          }
          final content = Stack(children: [
            RefreshIndicator(
              onRefresh: state.refresh,
              edgeOffset: inset.top,
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: desktopTable ? 1600 : 720),
                  child: CustomScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: [
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(14, inset.top + 6, 14, 0),
                        sliver: SliverToBoxAdapter(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                              if (widget.fiberMonitor)
                                ListTile(
                                  title: const Text('MILANO Fiber Monitor'),
                                  subtitle: const Text('قراءات RX المحفوظة، وقت القياس واتجاه الإشارة. اختر مشتركاً لفحصه أو عرض سجله.'),
                                  trailing: ListenableBuilder(
                                    listenable: state.rxSync.progress,
                                    builder: (context, _) => state.rxSync.running
                                        ? OutlinedButton(
                                            onPressed: state.cancelRxSync,
                                            child: const Text('إلغاء الجولة'),
                                          )
                                        : OutlinedButton.icon(
                                            onPressed: state.partnerId == null || items.isEmpty
                                                ? null
                                                : () => state.syncRx(visible: {
                                                      for (final row in (_selected.isEmpty
                                                          ? items.take(40)
                                                          : items.where((row) => _selected.contains(row.sub.id))))
                                                        row.sub.username,
                                                    }),
                                            icon: const Icon(Icons.refresh),
                                            label: const Text('تحديث الإشارات'),
                                          ),
                                  ),
                                ),
                              _header(state, view),
                              if (desktopTable && !widget.fiberMonitor)
                                Align(
                                  alignment: AlignmentDirectional.centerEnd,
                                  child: TextButton.icon(
                                    onPressed: _editColumns,
                                    icon: const Icon(Icons.view_column_outlined),
                                    label: const Text('تخصيص الأعمدة'),
                                  ),
                                ),
                              RxSyncStrip(queue: state.rxSync),
                              if (desktopTable && items.isNotEmpty)
                                _desktopRow(context),
                            ])),
                      ),
                      SliverPadding(
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        sliver: body,
                      ),
                      // الشريط السفلي عائم: مساحة كاملة تحت آخر مشترك
                      SliverToBoxAdapter(
                          child: SizedBox(
                              height: inset.bottom + (_selecting ? 170 : 20))),
                    ],
                  ),
                ),
              ),
            ),
            if (_selecting) _selectionBar(view, inset.bottom),
          ]);
          if (defaultTargetPlatform != TargetPlatform.windows) return content;
          return CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                  _searchFocus.requestFocus,
              if (detail != null)
                const SingleActivator(LogicalKeyboardKey.escape):
                    () => setState(() => _detailId = null),
            },
            child: Focus(
              autofocus: true,
              child: Row(children: [
                Expanded(child: content),
                if (detail != null) ...[
                  MouseRegion(
                    cursor: SystemMouseCursors.resizeColumn,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onHorizontalDragUpdate: (event) {
                        final rtl = Directionality.of(context) == ui.TextDirection.rtl;
                        final delta = rtl ? event.delta.dx : -event.delta.dx;
                        _detailWidth.value =
                            (_detailWidth.value + delta).clamp(360, width - 720);
                      },
                      child: const VerticalDivider(width: 12),
                    ),
                  ),
                  ValueListenableBuilder<double>(
                    valueListenable: _detailWidth,
                    builder: (context, value, child) => SizedBox(
                      width: value.clamp(360, width - 720),
                      child: child,
                    ),
                    child: SubscriberDetailScreen(
                      key: ValueKey(detail.id),
                      sub: detail,
                      state: state,
                      onNavigate: widget.onNavigate,
                      onClosePanel: () => setState(() => _detailId = null),
                    ),
                  ),
                ],
              ]),
            ),
          );
        },
      );

  bool get _filtersActive =>
      _conn != _Conn.all ||
      _sub != _SubF.all ||
      _debtOnly ||
      _period != _Period.all ||
      _groupId != null ||
      _search.text.trim().isNotEmpty;

  String _ago(DateTime? t) {
    if (t == null) return 'بعد ما صارت مزامنة';
    final m = DateTime.now().difference(t).inMinutes;
    if (m < 1) return 'آخر مزامنة: هسه';
    if (m < 60) return 'آخر مزامنة: قبل $m دقيقة';
    final h = m ~/ 60;
    if (h < 24) return 'آخر مزامنة: قبل $h ساعة';
    return 'آخر مزامنة: قبل ${h ~/ 24} يوم';
  }

  Widget _header(AppState state, _View view) {
    final cs = Theme.of(context).colorScheme;
    final hasDrawer = Scaffold.maybeOf(context)?.hasDrawer ?? false;
    final shown = view.items.length;
    final total = view.connCount[_Conn.all.index];
    final title = widget.debtsOnly ? 'المدينون' : 'المشتركون';
    final count = _filtersActive
        ? '$shown نتيجة'
        : (widget.debtsOnly ? '$shown مدين' : 'إدارة $shown مشترك');
    // بنطاق الإشعار كل العدّادات (الأولوية والمالية والإحصائيات) تخص مشتركي الإشعار فقط.
    final scope = widget.onlyIds?.length;
    final subtitle = scope != null
        ? 'من الإشعار: $shown من $scope مشترك'
        : '$count · المشروع الوطني';
    Widget square(IconData icon, String tip, VoidCallback? onTap,
            {bool dot = false}) =>
        SizedBox(
          width: 42,
          height: 42,
          child: onTap == null
              ? null
              : Material(
                  color: cs.surface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(color: cs.outlineVariant),
                  ),
                  child: Stack(alignment: Alignment.center, children: [
                    IconButton(
                      tooltip: tip,
                      onPressed: onTap,
                      icon: Icon(icon, size: 21),
                    ),
                    if (dot)
                      PositionedDirectional(
                        top: 8,
                        end: 9,
                        child: Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                                color: cs.primary, shape: BoxShape.circle)),
                      ),
                  ]),
                ),
        );
    final syncing = state.loading;
    final failed = state.lastSyncFailed && !syncing;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        square(Icons.menu_rounded, 'القائمة',
            hasDrawer ? () => Scaffold.of(context).openDrawer() : null),
        Expanded(
          child: Column(children: [
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Flexible(
                child: Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 21, fontWeight: FontWeight.w900)),
              ),
              const SizedBox(width: 8),
              Icon(Icons.groups_rounded, color: cs.primary, size: 23),
            ]),
            Text(subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          ]),
        ),
        square(Icons.sync_rounded, 'مزامنة', syncing ? null : state.refresh),
        const SizedBox(width: 6),
        square(Icons.tune_rounded, 'فلاتر متقدمة', _advancedFilters,
            dot: _period != _Period.all || _groupId != null),
        const SizedBox(width: 6),
        square(Icons.swap_vert_rounded, 'ترتيب', _chooseSort,
            dot: _sort != _Sort.auto),
      ]),
      Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          if (syncing)
            const SizedBox(
                width: 11,
                height: 11,
                child: CircularProgressIndicator(strokeWidth: 1.6))
          else
            Icon(failed ? Icons.sync_problem_rounded : Icons.sync_rounded,
                size: 13,
                color: failed ? cs.error : cs.onSurfaceVariant),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
                syncing
                    ? 'دا يزامن…'
                    : failed
                        ? 'آخر مزامنة ما نجحت — اسحب للتحديث'
                        : _ago(state.lastRefreshAt),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 11.5,
                    color: failed ? cs.error : cs.onSurfaceVariant)),
          ),
        ]),
      ),
      const SizedBox(height: 10),
      _searchRow(),
      if (view.query.hasStructured) ...[
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 4, children: [
          for (final c in view.query.chips)
            Chip(
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              avatar: Icon(Icons.auto_awesome_rounded,
                  size: 14, color: cs.primary),
              label: Text(c, style: const TextStyle(fontSize: 11.5)),
            ),
        ]),
      ],
      if (state.fatLoading) ...[
        const SizedBox(height: 8),
        LinearProgressIndicator(
            value: state.fatTotal == 0 ? null : state.fatDone / state.fatTotal),
        const SizedBox(height: 4),
        Text('دا يحمّل بيانات الـ FAT: ${state.fatDone}/${state.fatTotal}',
            style: const TextStyle(fontSize: 12)),
      ],
      const SizedBox(height: 10),
      Row(children: [
        _statTile('الكل', total, StatusKind.active, () => setState(() {
          _sub = _SubF.all;
          _debtOnly = widget.debtsOnly;
        }), _sub == _SubF.all && !_debtOnly),
        _statTile(
            'قرب الانتهاء',
            view.subCount[_SubF.nearEnd.index],
            StatusKind.nearEnd,
            () => setState(() =>
                _sub = _sub == _SubF.nearEnd ? _SubF.all : _SubF.nearEnd),
            _sub == _SubF.nearEnd),
        _statTile(
            'منتهي',
            view.subCount[_SubF.expired.index],
            StatusKind.expired,
            () => setState(() =>
                _sub = _sub == _SubF.expired ? _SubF.all : _SubF.expired),
            _sub == _SubF.expired),
        _statTile('مدينون', view.debtCount, StatusKind.debt,
            () => setState(() => _debtOnly = !_debtOnly), _debtOnly),
      ]),
      const SizedBox(height: 8),
      if (state.pendingExternal.isNotEmpty) ...[
        const SizedBox(height: 8),
        _externalBanner(state),
      ],
      const SizedBox(height: 10),
    ]);
  }

  Widget _modeBar(_View view, void Function(VoidCallback) change) {
    final cs = Theme.of(context).colorScheme;
    return SizedBox(
      height: 36,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          for (final m in _Mode.values)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 6),
              child: ChoiceChip(
                visualDensity: VisualDensity.compact,
                selected: _mode == m,
                showCheckmark: false,
                label: Text(
                    m == _Mode.all
                        ? _modeNames[m]!
                        : '${_modeNames[m]} ${view.modeCount[m.index]}',
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: _mode == m ? cs.onPrimary : cs.onSurface)),
                selectedColor: cs.primary,
                backgroundColor: cs.surface,
                side: BorderSide(
                    color: _mode == m ? cs.primary : cs.outlineVariant),
                onSelected: (_) {
                  change(() => _mode = m);
                  _savePrefs();
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _groupsBar(void Function(VoidCallback) change) {
    final cs = Theme.of(context).colorScheme;
    final custom = SmartGroups.customFrom(_state.settings['smartGroups']);
    Widget chip(SmartGroup g) => Padding(
          padding: const EdgeInsetsDirectional.only(end: 6),
          child: GestureDetector(
            onLongPress: g.builtIn ? null : () => _deleteGroup(g),
            child: FilterChip(
              visualDensity: VisualDensity.compact,
              selected: _groupId == g.id,
              showCheckmark: false,
              avatar: g.builtIn
                  ? null
                  : Icon(Icons.bookmark_rounded, size: 15, color: cs.primary),
              label: Text(g.name, style: const TextStyle(fontSize: 12)),
              onSelected: (v) => change(() => _groupId = v ? g.id : null),
            ),
          ),
        );
    return SizedBox(
      height: 34,
      child: ListView(scrollDirection: Axis.horizontal, children: [
        Padding(
          padding: const EdgeInsetsDirectional.only(end: 6),
          child: ActionChip(
            visualDensity: VisualDensity.compact,
            avatar: Icon(Icons.add_rounded, size: 16, color: cs.primary),
            label: const Text('حفظ كمجموعة', style: TextStyle(fontSize: 12)),
            onPressed: _saveGroup,
          ),
        ),
        for (final g in custom) chip(g),
        for (final g in SmartGroups.builtIn) chip(g),
      ]),
    );
  }


  Widget _statTile(String label, int count, StatusKind kind,
      VoidCallback onTap, bool selected) {
    final cs = Theme.of(context).colorScheme;
    final tone = StatusPalette.of(cs, kind, boost: selected ? 1.7 : 1);
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 3),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: tone.bg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
                color: selected ? tone.bar : cs.outlineVariant.withOpacity(.5),
                width: selected ? 1.6 : 1),
          ),
          child: Column(children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text('$count',
                    style: TextStyle(
                        color: tone.fg,
                        fontSize: 19,
                        fontWeight: FontWeight.w900)),
                const SizedBox(width: 4),
                Icon(tone.icon, size: 16, color: tone.fg),
              ]),
            ),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(label,
                  maxLines: 1,
                  style: TextStyle(fontSize: 11, color: tone.fg)),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _externalBanner(AppState state) {
    final cs = Theme.of(context).colorScheme;
    final tone = StatusPalette.of(cs, StatusKind.nearEnd, boost: 1.4);
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
            builder: (_) => const ExternalActivationsScreen()),
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: tone.bg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: tone.bar.withOpacity(.6)),
        ),
        child: Row(children: [
          Icon(Icons.cell_tower_rounded, color: tone.fg, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                      '${state.pendingExternal.length} تفعيل خارجي بانتظار المراجعة',
                      style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          color: tone.fg)),
                  Text('تجديد تمّ من موقع اللوحة — راجِعه وأضِف الدين',
                      style: TextStyle(
                          fontSize: 11.5,
                          color: tone.fg.withOpacity(.85))),
                ]),
          ),
          Icon(Icons.chevron_left_rounded, color: tone.fg),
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
      focusNode: _searchFocus,
      onChanged: (v) {
        if (RegExp(r'^\s*(fat|فات)', caseSensitive: false).hasMatch(v)) {
          _state.loadFats();
        }
        _debounceSearch();
      },
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: 'ابحث بالاسم، الهاتف، FAT، IP، MAC… أو اكتب: المدينين غير المتصلين',
        hintStyle: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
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

  DateTime _lastKey = DateTime.fromMillisecondsSinceEpoch(0);

  /// تأخير قصير: لا نعيد حساب القائمة عند كل حرف أثناء الكتابة السريعة.
  void _debounceSearch() {
    final stamp = DateTime.now();
    _lastKey = stamp;
    Future<void>.delayed(const Duration(milliseconds: 180), () {
      if (mounted && identical(_lastKey, stamp)) setState(() {});
    });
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

  // ----------------------------------------------------------------- الإجراءات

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

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _whatsapp(Subscriber item) async {
    await _ensurePhone(item);
    if (!mounted) return;
    var p = item.phone.replaceAll(RegExp(r'[^0-9]'), '');
    if (p.startsWith('00')) p = p.substring(2);
    if (p.startsWith('0')) p = '964${p.substring(1)}';
    if (p.length < 8) {
      _toast('رقم الهاتف غير محفوظ لهذا المشترك');
      return;
    }
    await launchUrl(Uri.parse('https://wa.me/$p'),
        mode: LaunchMode.externalApplication);
  }

  /// «دز تذكير»: نافذة التذكير (قالب، تعديل، واتساب، ثم تأكيد الإرسال). لا تسجيل بمجرد فتح واتساب.
  Future<bool> _sendTemplate(Subscriber item, String key) async {
    bool eligible(String template) {
      if (template == MessageTemplates.debtReminder) {
        return _state.debtFor(item.portalId.isEmpty ? item.id : item.portalId,
            username: item.username) > 0;
      }
      final live = SmartIndex.of(_state).rows
          .where((row) => row.sub.id == item.id).firstOrNull?.sub;
      final verified = _state.lastRefreshAt;
      return live != null && live.status == SubStatus.nearEnd && live.end.isAfter(DateTime.now()) &&
          verified != null && !_state.lastSyncFailed &&
          DateTime.now().difference(verified) < const Duration(hours: 6);
    }
    if (!eligible(key)) {
      _toast('أهلية التذكير تغيّرت. تحقق من الاستحقاق والبيانات الحالية');
      return false;
    }
    final sent = await showReminderSheet(context,
        sub: item, templateKey: key, ensurePhone: () => _ensurePhone(item),
        stillEligible: eligible);
    if (sent && mounted) {
      _toast('تم تسجيل التذكير');
      setState(() {});
    }
    return sent;
  }

  Future<void> _call(Subscriber item) async {
    await _ensurePhone(item);
    if (!mounted) return;
    final p = item.phone.replaceAll(RegExp(r'[^0-9+]'), '');
    if (p.length < 8) {
      _toast('رقم الهاتف غير محفوظ لهذا المشترك');
      return;
    }
    final ok = await launchUrl(Uri(scheme: 'tel', path: p));
    if (!ok) _toast('ما نجح فتح الاتصال على هذا الجهاز');
  }

  void _openDetail(Subscriber item,
      {bool renew = false, bool pay = false, bool suspendToggle = false}) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => SubscriberDetailScreen(
        sub: item,
        state: _state,
        onNavigate: widget.onNavigate,
        autoRenew: renew,
        autoPayment: pay || widget.payMode,
        autoSuspendToggle: suspendToggle,
      ),
    ));
  }

  String _reminderTemplate(SmartRow r) => reminderTemplateFor(r.sub);

  /// ينفّذ الإجراء الذكي المقترح (كل مسار يمرّ بنوافذ التأكيد الحالية، لا تنفيذ تلقائي).
  void _runSmartAction(SmartRow r) {
    switch (r.verdict.action) {
      case SmartActionKind.renew:
        _openDetail(r.sub, renew: true);
      case SmartActionKind.pay:
      case SmartActionKind.followPromise:
        _openDetail(r.sub, pay: true);
      case SmartActionKind.remind:
      case SmartActionKind.followRenewal:
        _sendTemplate(r.sub, _reminderTemplate(r));
      case SmartActionKind.resume:
        _openDetail(r.sub, suspendToggle: true);
      case SmartActionKind.checkSignal:
      case SmartActionKind.checkConnection:
      case SmartActionKind.details:
        _openDetail(r.sub);
    }
  }

  IconData _actionIcon(SmartActionKind k) => switch (k) {
        SmartActionKind.renew => Icons.autorenew_rounded,
        SmartActionKind.remind => Icons.notifications_active_outlined,
        SmartActionKind.followRenewal => Icons.update_rounded,
        SmartActionKind.pay => Icons.south_rounded,
        SmartActionKind.followPromise => Icons.event_available_rounded,
        SmartActionKind.checkSignal => Icons.network_check_rounded,
        SmartActionKind.checkConnection => Icons.wifi_find_rounded,
        SmartActionKind.resume => Icons.play_circle_outline_rounded,
        SmartActionKind.details => Icons.chevron_left_rounded,
      };

  void _toggleFavorite(SmartRow r) {
    final favs = SmartIndex.favoritesOf(_state);
    if (!favs.remove(r.sub.id)) favs.add(r.sub.id);
    _state.setSetting('favoriteSubscribers', favs.toList()..sort());
  }

  // ------------------------------------------------------------------- البطاقة

  String _daysText(Subscriber s) {
    if (s.status == SubStatus.expired) return 'منتهي';
    if (s.daysLeft <= 0) return 'اليوم';
    return '${s.daysLeft} يوم';
  }

  Widget _desktopRow(BuildContext context, {
    SmartRow? row,
    bool openInPanel = false,
  }) {
    final sub = row?.sub;
    final colors = Theme.of(context).colorScheme;
    final textStyle = sub == null
        ? Theme.of(context).textTheme.labelMedium
        : Theme.of(context).textTheme.bodyMedium;
    final reading = sub == null ? null : SignalCache.of(sub.username);
    final visible = _columns.visible;
    String value(SubscriberColumn column) {
      if (sub == null) return column.label;
      final displayed = switch (column) {
        SubscriberColumn.name => sub.name,
        SubscriberColumn.phone => sub.phone,
        SubscriberColumn.username => sub.username,
        SubscriberColumn.plan => sub.planType,
        SubscriberColumn.expiry => _daysText(sub),
        SubscriberColumn.expiryDate => DateFormat('yyyy-MM-dd', 'en').format(sub.end),
        SubscriberColumn.connection => sub.connected ? 'متصل'
            : sub.panelId == null ? 'غير محدد' : 'غير متصل',
        SubscriberColumn.service => sub.suspended ? 'موقوفة' : 'مفعّلة',
        SubscriberColumn.debt => sub.debt > 0
            ? NumberFormat('#,##0', 'en').format(sub.debt) : '—',
        SubscriberColumn.rx => row?.rxDbm?.toStringAsFixed(1) ?? '—',
        SubscriberColumn.rxTime => reading == null || !SignalCache.validRx(reading.rxDbm)
            ? '—' : DateFormat('dd/MM HH:mm', 'en').format(reading.at.toLocal()),
        SubscriberColumn.rxAge => OpticalSignal.ageLabel(OpticalSignal.ageOf(
            reading != null && SignalCache.validRx(reading.rxDbm) ? reading.at : null)),
        SubscriberColumn.rxTrend => reading == null || !SignalCache.validRx(reading.rxDbm)
            ? '—' : (reading.trend == TrendState.degraded ? 'متدهورة' : 'مستقرة'),
      };
      return displayed.isEmpty ? '—' : displayed;
    }
    final cells = Row(children: [
      if (_selecting)
        SizedBox(
          width: 48,
          child: sub == null
              ? null
              : Checkbox(
                  value: _selected.contains(sub.id),
                  onChanged: (selected) => setState(() {
                    if (selected == true) {
                      _selected.add(sub.id);
                    } else {
                      _selected.remove(sub.id);
                    }
                  }),
                ),
        ),
      for (final column in visible)
        Expanded(
          flex: _columns.weightOf(column),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Text(
              value(column),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textStyle,
            ),
          ),
        ),
      SizedBox(
        width: 48,
        child: row == null
            ? null
            : IconButton(
                tooltip: 'إجراءات ${row.sub.name}',
                onPressed: () => _actionsSheet(row),
                icon: const Icon(Icons.more_horiz),
              ),
      ),
    ]);
    if (row == null || sub == null) {
      return ColoredBox(
        color: colors.surfaceContainerHighest,
        child: SizedBox(height: 38, child: cells),
      );
    }
    return Material(
      color: _detailId == sub.id && openInPanel
          ? colors.secondaryContainer : colors.surface,
      child: InkWell(
        onTap: () {
          if (!_selecting) {
            if (openInPanel) {
              setState(() => _detailId = sub.id);
            } else {
              _openDetail(sub);
            }
            return;
          }
          setState(() {
            if (!_selected.remove(sub.id)) _selected.add(sub.id);
          });
        },
        onSecondaryTap: () => _actionsSheet(row),
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: colors.outlineVariant)),
          ),
          child: SizedBox(height: 48, child: cells),
        ),
      ),
    );
  }

  Widget _card(BuildContext context, SmartRow r) {
    final cs = Theme.of(context).colorScheme;
    final settings = _state.settings;
    final showDebt = settings['showDebtOnCards'] != false;
    final showDate = settings['showDateTime'] != false;
    final showBadge = settings['showDebtReminderBadge'] != false;
    final s = r.sub;
    final v = r.verdict;
    final tone = StatusPalette.of(cs, v.primary);
    final background = _detailed ? tone.bg : cs.surface;
    final narrow = MediaQuery.sizeOf(context).width < 390;
    final checked = _selected.contains(s.id);
    Color on(Color c) => AppTheme.legible(c, background);
    final muted = on(cs.onSurfaceVariant);
    final conn = StatusPalette.connection(cs, online: r.online);
    final connColor = on(r.online ? conn.fg : cs.onSurfaceVariant);
    final connText = s.suspended
        ? 'مقطوع'
        : r.online
            ? 'متصل'
            : s.panelId == null ? 'اتصال غير محدد' : 'غير متصل';
    final hasDebt = s.debt > 0;
    final debtTone = StatusPalette.of(cs, StatusKind.debt);
    final debtColor = on(debtTone.fg);
    final fat = _state.fatFor(s.portalId);
    final fmt = NumberFormat('#,###', 'en');

    Widget chip(IconData icon, String text, Color color,
        {VoidCallback? onTap}) {
      final row = Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 3),
        Flexible(
          child: Text(text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 11.5, fontWeight: FontWeight.w700, color: color)),
        ),
      ]);
      if (onTap == null) return row;
      // إجراء قابل للضغط: يظهر كزر (حدّ وحشوة) لا كنص معلومة
      return Semantics(
        button: true,
        label: text,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: color.withOpacity(.55)),
            ),
            child: row,
          ),
        ),
      );
    }

    final metas = <Widget>[
      chip(r.online ? Icons.wifi_rounded : Icons.wifi_off_rounded, connText,
          connColor),
      if (showDebt)
        if (hasDebt)
          chip(Icons.account_balance_wallet_rounded,
              'دين ${fmt.format(s.debt)} د.ع', debtColor,
              onTap: showBadge
                  ? () => _sendTemplate(s, MessageTemplates.debtReminder)
                  : null),
      if (r.rxDbm case final double rx)
        chip(Icons.network_check_rounded, 'RX ${rx.toStringAsFixed(1)} dBm',
            on(StatusPalette.of(cs, StatusKind.technical).fg)),
      if (fat.isNotEmpty) chip(Icons.hub_outlined, fat, muted),
      if (v.needsReminder)
        chip(Icons.notifications_active_outlined, 'دز تذكير',
            on(StatusPalette.of(cs, StatusKind.nearEnd).fg),
            onTap: () => _sendTemplate(s, _reminderTemplate(r)))
      else if (_detailed && r.lastReminder != null)
        chip(Icons.done_all_rounded, ReminderLog.label(s.id), muted),
      if (_detailed && v.technicalNote != null)
        chip(Icons.network_check_rounded, v.technicalNote!,
            on(StatusPalette.of(cs, StatusKind.technical).fg)),
    ];

    final secondary = <Widget>[
      for (final k in v.secondary)
        Tooltip(
          message: StatusPalette.labelOf(k),
          child: Padding(
            padding: const EdgeInsetsDirectional.only(start: 4),
            child: Icon(StatusPalette.iconOf(k),
                size: 15, color: on(StatusPalette.of(cs, k).fg)),
          ),
        ),
    ];

    final head = Row(children: [
      if (_selecting)
        Padding(
          padding: const EdgeInsetsDirectional.only(end: 8),
          child: Icon(
              checked
                  ? Icons.check_circle_rounded
                  : Icons.radio_button_unchecked_rounded,
              color: checked ? cs.primary : muted,
              size: 24),
        )
      else if (!narrow)
        Container(
          width: 36,
          height: 36,
          margin: const EdgeInsetsDirectional.only(end: 10),
          decoration: BoxDecoration(
              color: tone.fg.withOpacity(.14), shape: BoxShape.circle),
          child: Icon(tone.icon, size: 20, color: on(tone.fg)),
        ),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Flexible(
              child: Text(s.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: cs.onSurface)),
            ),
            if (r.favorite)
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 4),
                child: Icon(Icons.star_rounded, size: 16, color: on(tone.fg)),
              ),
          ]),
          if (secondary.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Wrap(spacing: 4, runSpacing: 3, children: secondary),
            ),
          const SizedBox(height: 2),
          Text('${StatusPalette.labelOf(v.primary)} · ${v.statusLine}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: on(tone.fg))),
        ]),
      ),
      const SizedBox(width: 6),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: tone.fg.withOpacity(.12),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: tone.bar.withOpacity(.55)),
        ),
        child: Text(_daysText(s),
            style: TextStyle(
                fontSize: 12.5, fontWeight: FontWeight.w800, color: on(tone.fg))),
      ),
      if (!_selecting)
        IconButton(
          tooltip: 'إجراءات',
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 34, minHeight: 40),
          icon: Icon(Icons.more_vert_rounded, size: 20, color: cs.onSurface),
          onPressed: () => _actionsSheet(r),
        ),
    ]);

    final body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          head,
          const SizedBox(height: 6),
          Wrap(spacing: 12, runSpacing: 3, children: metas),
          if (_detailed) ...[
            if (showDate)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(
                    'ينتهي ${DateFormat('yyyy/MM/dd HH:mm', 'en').format(s.end.toLocal())}',
                    style: TextStyle(fontSize: 11, color: muted)),
              ),
            if (r.promiseDay != null && hasDebt)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                    'وعد التسديد: ${DateFormat('yyyy/MM/dd', 'en').format(r.promiseDay!)}',
                    style: TextStyle(fontSize: 11, color: muted)),
              ),
          ],
          if (_detailed)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(children: [
                Expanded(
                  child: Text(v.reason,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: muted)),
                ),
                const SizedBox(width: 8),
                Flexible(
                  flex: 0,
                  child: SizedBox(
                  height: 32,
                  child: FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      visualDensity: VisualDensity.compact,
                      backgroundColor: tone.fg.withOpacity(.16),
                      foregroundColor: on(tone.fg),
                    ),
                    onPressed: () => _runSmartAction(r),
                    icon: Icon(_actionIcon(v.action), size: 16),
                    label: Text(v.actionLabel,
                        style: const TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w800)),
                  ),
                )),
              ]),
            ),
        ]);

    final card = Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: background,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
              color: checked ? cs.primary : cs.outlineVariant.withOpacity(.6),
              width: checked ? 1.6 : 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            if (_selecting) {
              setState(() {
                if (!_selected.remove(s.id)) _selected.add(s.id);
              });
            } else {
              _openDetail(s);
            }
          },
          onLongPress: _selecting ? null : () => _actionsSheet(r),
          child: Stack(children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(12, 5, 4, 5),
              child: body,
            ),
            PositionedDirectional(
              start: 0,
              top: 0,
              bottom: 0,
              child: Container(width: 4, color: tone.bar),
            ),
          ]),
        ),
      ),
    );
    if (_selecting) return card;
    return Dismissible(
      key: ValueKey<String>('dismiss-${s.id}'),
      confirmDismiss: (dir) async {
        if (dir == DismissDirection.startToEnd) {
          _openDetail(s, renew: true);
        } else if (r.verdict.needsReminder) {
          _sendTemplate(s, _reminderTemplate(r));
        }
        return false;
      },
      background: _swipeBg(cs.primary, cs.onPrimary, Icons.autorenew_rounded,
          'تجديد', AlignmentDirectional.centerStart),
      secondaryBackground: _swipeBg(const Color(0xFF1E9E6A), Colors.white,
          Icons.chat_rounded, 'تذكير واتساب', AlignmentDirectional.centerEnd),
      child: card,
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

  // ------------------------------------------------------ قائمة الإجراءات (Sheet)

  Future<void> _actionsSheet(SmartRow r) async {
    final s = r.sub;
    final v = r.verdict;
    final changes = SmartIndex.changesFor(s.id);
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) {
        final cs = Theme.of(sheetContext).colorScheme;
        final tone = StatusPalette.of(cs, v.primary);
        void act(VoidCallback f) {
          Navigator.pop(sheetContext);
          f();
        }

        Widget tile(IconData icon, String label, VoidCallback onTap,
                {bool primary = false}) =>
            SizedBox(
              width: 98,
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => act(onTap),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
                  decoration: BoxDecoration(
                    color: primary ? tone.bg : cs.surfaceContainerHighest.withOpacity(.5),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                        color: primary ? tone.bar : Colors.transparent),
                  ),
                  child: Column(children: [
                    Icon(icon,
                        size: 22, color: primary ? tone.fg : cs.primary),
                    const SizedBox(height: 4),
                    Text(label,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        style: const TextStyle(
                            fontSize: 11.5, fontWeight: FontWeight.w700)),
                  ]),
                ),
              ),
            );
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(children: [
                    Icon(tone.icon, color: tone.fg),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(s.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 17, fontWeight: FontWeight.w900)),
                    ),
                    IconButton(
                      tooltip: r.favorite ? 'إزالة من المفضلة' : 'إضافة للمفضلة',
                      onPressed: () => act(() => _toggleFavorite(r)),
                      icon: Icon(
                          r.favorite
                              ? Icons.star_rounded
                              : Icons.star_border_rounded,
                          color: tone.fg),
                    ),
                  ]),
                  Text('${v.statusLine} · ${v.reason}',
                      style: TextStyle(
                          fontSize: 12.5, color: cs.onSurfaceVariant)),
                  const SizedBox(height: 12),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    tile(_actionIcon(v.action), 'مقترح: ${v.actionLabel}',
                        () => _runSmartAction(r),
                        primary: true),
                    tile(Icons.autorenew_rounded, 'التجديد',
                        () => _openDetail(s, renew: true)),
                    tile(Icons.south_rounded, 'التسديد',
                        () => _openDetail(s, pay: true)),
                    tile(Icons.call_rounded, 'اتصال', () => _call(s)),
                    tile(Icons.chat_rounded, 'واتساب', () => _whatsapp(s)),
                    tile(Icons.notifications_active_outlined, 'تذكير',
                        () => _sendTemplate(s, _reminderTemplate(r))),
                    tile(Icons.receipt_long_rounded, 'كشف الحساب',
                        () => Navigator.of(context).push(MaterialPageRoute<void>(
                            builder: (_) => ReceiptScreen(sub: s)))),
                    tile(Icons.person_search_rounded, 'التفاصيل',
                        () => _openDetail(s)),
                    // قطع واستئناف: خيار واحد فعّال حسب الحالة الفعلية
                    if (s.suspended)
                      tile(Icons.play_circle_outline_rounded, 'استئناف الخدمة',
                          () => _openDetail(s, suspendToggle: true))
                    else
                      tile(Icons.pause_circle_outline_rounded, 'قطع الخدمة',
                          () => _openDetail(s, suspendToggle: true)),
                  ]),
                  const SizedBox(height: 12),
                  Text(
                      changes.isEmpty
                          ? 'لا تغييرات ظاهرة منذ آخر مزامنة'
                          : 'تغيّر منذ آخر مزامنة:',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: cs.onSurfaceVariant)),
                  for (final c in changes)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Row(children: [
                        Icon(Icons.history_rounded,
                            size: 14, color: cs.onSurfaceVariant),
                        const SizedBox(width: 6),
                        Expanded(
                            child: Text(c, style: const TextStyle(fontSize: 12))),
                      ]),
                    ),
                  const SizedBox(height: 4),
                  Text(
                      'قطع الخدمة واستئنافها يمرّان بنافذة التأكيد والتحقق من الخادم نفسها في صفحة التفاصيل.',
                      style: TextStyle(
                          fontSize: 10.5, color: cs.onSurfaceVariant)),
                ]),
          ),
        );
      },
    );
  }

  // ---------------------------------------------- ترتيب، فلاتر متقدمة، مجموعات

  Future<void> _chooseSort() async {
    final chosen = await showModalBottomSheet<_Sort>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 4, 20, 6),
              child: Text('ترتيب المشتركين',
                  textAlign: TextAlign.right,
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            ),
            for (final option in const [
              (_Sort.auto, 'حسب الوضع الحالي', Icons.auto_awesome_rounded),
              (_Sort.smart, 'الأولوية الذكية', Icons.bolt_rounded),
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
                        size: 28,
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

  Future<void> _advancedFilters() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setS) {
          final cs = Theme.of(sheetContext).colorScheme;
          void change(VoidCallback f) {
            setState(f);
            setS(() {});
          }

          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('فلاتر متقدمة',
                        style:
                            TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                    _modeBar(_view(_state), change),
                    _groupsBar(change),
                    Wrap(spacing: 8, children: [
                      for (final (value, label) in [
                        (_Conn.all, 'كل حالات الاتصال'),
                        (_Conn.online, 'متصل'),
                        (_Conn.offline, 'غير متصل'),
                        (_Conn.unknown, 'غير محدد'),
                      ])
                        ChoiceChip(label: Text(label), selected: _conn == value,
                          onSelected: (_) => change(() => _conn = value)),
                      FilterChip(label: const Text('الاشتراكات السارية'),
                        selected: _sub == _SubF.active,
                        onSelected: (on) => change(() => _sub = on ? _SubF.active : _SubF.all)),
                    ]),
                    ListTile(title: const Text('إدارة المديونين'),
                      onTap: () {
                        Navigator.pop(sheetContext);
                        Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const DebtControlScreen()));
                      }),
                    const SizedBox(height: 12),
                    Text('مدة الاشتراك المتبقية',
                        style: TextStyle(color: cs.onSurfaceVariant)),
                    const SizedBox(height: 6),
                    Wrap(spacing: 8, children: [
                      for (final p in const [
                        (_Period.all, 'الكل'),
                        (_Period.today, 'اليوم/باچر'),
                        (_Period.twoDays, 'بعد يومين'),
                        (_Period.week, 'خلال أسبوع'),
                        (_Period.month, 'خلال شهر'),
                      ])
                        ChoiceChip(
                          label: Text(p.$2),
                          selected: _period == p.$1,
                          onSelected: (_) => change(() => _period = p.$1),
                        ),
                    ]),
                    const SizedBox(height: 14),
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(
                            value: false,
                            label: Text('بطاقة مختصرة'),
                            icon: Icon(Icons.view_agenda_outlined)),
                        ButtonSegment(
                            value: true,
                            label: Text('بطاقة تفصيلية'),
                            icon: Icon(Icons.view_list_rounded)),
                      ],
                      selected: {_detailed},
                      onSelectionChanged: (v) {
                        change(() => _detailed = v.first);
                        _savePrefs();
                      },
                    ),
                    const SizedBox(height: 10),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.rule_rounded),
                      title: const Text('قواعد الذكاء والأولوية'),
                      subtitle: const Text(
                          'ما يدخل وضع الأولوية، ترتيب الألوان، فاصل التذكير'),
                      onTap: () {
                        Navigator.pop(sheetContext);
                        _rulesSheet();
                      },
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.checklist_rtl_rounded),
                      title: const Text('تحديد متعدد للتذكير'),
                      subtitle: const Text('اختر عدة مشتركين وأرسل تذكيراتهم'),
                      onTap: () {
                        Navigator.pop(sheetContext);
                        setState(() {
                          _selecting = true;
                          _selected.clear();
                        });
                      },
                    ),
                    if (_filtersActive)
                      TextButton.icon(
                        onPressed: () {
                          change(() {
                            _conn = _Conn.all;
                            _sub = _SubF.all;
                            _debtOnly = widget.debtsOnly;
                            _period = _Period.all;
                            _groupId = null;
                            _search.clear();
                          });
                        },
                        icon: const Icon(Icons.filter_alt_off_rounded),
                        label: const Text('مسح كل الفلاتر'),
                      ),
                  ]),
            ),
          );
        },
      ),
    );
  }

  Future<void> _rulesSheet() async {
    var rules = SmartIndex.rulesOf(_state);
    Future<void> save(SmartRules r) async {
      rules = r;
      await _state.setSetting('smartRules', r.toJson());
    }

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setS) {
          Future<void> apply(SmartRules r) async {
            await save(r);
            setS(() {});
          }

          const kindNames = {
            StatusKind.expired: 'منتهي',
            StatusKind.nearEnd: 'قرب الانتهاء',
            StatusKind.debt: 'مدين',
            StatusKind.technical: 'تنبيه فني / غير متصل',
            StatusKind.suspended: 'مقطوع إدارياً',
          };
          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('قواعد الذكاء والأولوية',
                        style:
                            TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 6),
                    const Text('من يدخل وضع «الأولوية»:'),
                    for (final e in kindNames.entries)
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(e.value),
                        value: rules.priorityKinds.contains(e.key),
                        onChanged: (v) {
                          final set = {...rules.priorityKinds};
                          if (v == true) {
                            set.add(e.key);
                          } else {
                            set.remove(e.key);
                          }
                          if (set.isNotEmpty) {
                            apply(rules.copyWith(priorityKinds: set));
                          }
                        },
                      ),
                    const SizedBox(height: 6),
                    Text('أقل دين يُدخل المشترك: ${NumberFormat('#,###', 'en').format(rules.priorityMinDebt)} د.ع'),
                    Wrap(spacing: 8, children: [
                      for (final d in const [1.0, 25000.0, 50000.0, 100000.0])
                        ChoiceChip(
                          label: Text(NumberFormat('#,###', 'en').format(d)),
                          selected: rules.priorityMinDebt == d,
                          onSelected: (_) =>
                              apply(rules.copyWith(priorityMinDebt: d)),
                        ),
                    ]),
                    const SizedBox(height: 10),
                    Text('أيام الانتظار بين تذكيرين: ${rules.reminderGapDays}'),
                    Slider(
                      min: 1,
                      max: 14,
                      divisions: 13,
                      value: rules.reminderGapDays.toDouble(),
                      label: '${rules.reminderGapDays}',
                      onChanged: (v) =>
                          apply(rules.copyWith(reminderGapDays: v.round())),
                    ),
                    const SizedBox(height: 4),
                    const Text('أولوية لون الحالة عند تعدد الحالات (اسحب لإعادة الترتيب):'),
                    SizedBox(
                      height: 6 * 48.0,
                      child: ReorderableListView(
                        physics: const NeverScrollableScrollPhysics(),
                        buildDefaultDragHandles: true,
                        onReorder: (a, b) {
                          final list = [...rules.kindOrder];
                          if (b > a) b--;
                          list.insert(b, list.removeAt(a));
                          apply(rules.copyWith(kindOrder: list));
                        },
                        children: [
                          for (final k in rules.kindOrder)
                            ListTile(
                              key: ValueKey<StatusKind>(k),
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(StatusPalette.iconOf(k),
                                  color: StatusPalette.of(
                                          Theme.of(sheetContext).colorScheme, k)
                                      .fg),
                              title: Text(StatusPalette.labelOf(k)),
                            ),
                        ],
                      ),
                    ),
                    TextButton(
                      onPressed: () => apply(SmartRules.defaults),
                      child: const Text('استعادة الافتراضي'),
                    ),
                    Text(
                        'ملاحظة: التنبيه الفني يعتمد على آخر قراءة ضوئية جُلبت فعلياً من المشروع الوطني (تُحدَّث تدريجياً بالخلفية وعند فتح التفاصيل)، ولا تُخترع قراءات.',
                        style: TextStyle(
                            fontSize: 11,
                            color: Theme.of(sheetContext)
                                .colorScheme
                                .onSurfaceVariant)),
                  ]),
            ),
          );
        },
      ),
    );
  }

  String _describeFilters() {
    final parts = <String>[
      if (_conn == _Conn.online) 'متصلين',
      if (_conn == _Conn.offline) 'غير متصلين',
      if (_conn == _Conn.unknown) 'حالة اتصالهم غير محددة',
      if (_sub == _SubF.active) 'ساري',
      if (_sub == _SubF.nearEnd) 'قرب الانتهاء',
      if (_sub == _SubF.expired) 'منتهين',
      if (_debtOnly) 'مدينين',
      if (_search.text.trim().isNotEmpty) _search.text.trim(),
    ];
    return parts.join(' ');
  }

  Future<void> _saveGroup() async {
    final q = _describeFilters();
    if (q.isEmpty) {
      _toast('اختر فلتراً أو اكتب بحثاً أولاً ثم احفظه كمجموعة');
      return;
    }
    final ctl = TextEditingController(text: q);
    final name = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('حفظ كمجموعة ذكية'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('الشرط: $q', style: const TextStyle(fontSize: 12.5)),
          const SizedBox(height: 10),
          TextField(
              controller: ctl,
              decoration: const InputDecoration(labelText: 'اسم المجموعة')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('إلغاء')),
          FilledButton(
              onPressed: () => Navigator.pop(c, ctl.text.trim()),
              child: const Text('حفظ')),
        ],
      ),
    );
    ctl.dispose();
    if (name == null || name.isEmpty) return;
    final list = [
      for (final e in (_state.settings['smartGroups'] is List
          ? _state.settings['smartGroups'] as List
          : const []))
        if (e is Map) Map<String, dynamic>.from(e)
    ]..add({
        'id': 'g${DateTime.now().millisecondsSinceEpoch}',
        'name': name,
        'q': q,
      });
    await _state.setSetting('smartGroups', list);
    _toast('حُفظت المجموعة «$name» وتتحدّث تلقائياً');
  }

  Future<void> _deleteGroup(SmartGroup g) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('حذف المجموعة «${g.name}»؟'),
        content: const Text('تُحذف المجموعة فقط، ولا يتأثر أي مشترك.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('إلغاء')),
          FilledButton(
              onPressed: () => Navigator.pop(c, true), child: const Text('حذف')),
        ],
      ),
    );
    if (ok != true) return;
    final raw = _state.settings['smartGroups'];
    final list = [
      for (final e in (raw is List ? raw : const []))
        if (e is Map && '${e['id']}' != g.id) Map<String, dynamic>.from(e)
    ];
    if (_groupId == g.id) setState(() => _groupId = null);
    await _state.setSetting('smartGroups', list);
  }

  // ------------------------------------------------------- تذكير جماعي

  Widget _selectionBar(_View view, double bottomInset) {
    final cs = Theme.of(context).colorScheme;
    final needing = [for (final r in view.items) if (r.verdict.needsReminder) r];
    return PositionedDirectional(
      start: 12,
      end: 12,
      bottom: bottomInset + 82,
      child: Material(
        elevation: 2,
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(children: [
            Expanded(
              child: Wrap(spacing: 6, runSpacing: 4, children: [
                Text('محدد: ${_selected.length}',
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w800)),
                TextButton(
                    style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        minimumSize: const Size(10, 24),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                    onPressed: () => setState(() {
                          _selected
                            ..clear()
                            ..addAll([for (final r in needing) r.sub.id]);
                        }),
                    child: Text('يحتاجون تذكيراً (${needing.length})',
                        style: const TextStyle(fontSize: 12))),
              ]),
            ),
            IconButton(
              tooltip: 'إلغاء التحديد',
              onPressed: () => setState(() {
                _selecting = false;
                _selected.clear();
              }),
              icon: const Icon(Icons.close_rounded),
            ),
            FilledButton.icon(
              onPressed: _selected.isEmpty ? null : () => _bulkReminders(view),
              icon: const Icon(Icons.notifications_active_outlined, size: 18),
              label: const Text('تذكير'),
            ),
          ]),
        ),
      ),
    );
  }

  Future<void> _bulkReminders(_View view) async {
    final candidates = [
      for (final row in view.items)
        if (_selected.contains(row.sub.id) && row.verdict.needsReminder) row,
    ];
    var filter = 'all';
    if (candidates.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('لا يوجد مؤهلون للتذكير ضمن المحددين')));
      return;
    }
    final done = <String>{};
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setS) {
          final picked = candidates.where((row) => switch (filter) {
            'expiry' => row.sub.status == SubStatus.nearEnd && row.sub.end.isAfter(DateTime.now()),
            'debt' => row.sub.debt > 0,
            _ => true,
          }).toList();
          final cs = Theme.of(sheetContext).colorScheme;
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(sheetContext).height * .75),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 6),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text('تذكير ${picked.length} مشترك',
                        style: const TextStyle(
                            fontSize: 17, fontWeight: FontWeight.w800)),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                  child: Text(
                      'يُفتح واتساب برسالة جاهزة لكل مشترك، والإرسال يدوي منك. من أُرسل له يُسجَّل «تم تذكيره» فلا يتكرر تلقائياً.',
                      style: TextStyle(
                          fontSize: 12, color: cs.onSurfaceVariant)),
                ),
                Wrap(spacing: 4, children: [
                  for (final (id, label) in [('all','جميع المؤهلين'), ('expiry','قرب انتهاء الاشتراك'), ('debt','تذكير المديونين')])
                    ChoiceChip(label: Text(label), selected: filter == id,
                      onSelected: (_) => setS(() => filter = id)),
                ]),
                Flexible(
                  child: ListView(shrinkWrap: true, children: [
                    for (final r in picked)
                      ListTile(
                        dense: true,
                        leading: Icon(
                            done.contains(r.sub.id)
                                ? Icons.check_circle_rounded
                                : (r.verdict.needsReminder
                                    ? Icons.notifications_active_outlined
                                    : Icons.history_rounded),
                            color: done.contains(r.sub.id)
                                ? const Color(0xFF1E9E6A)
                                : null),
                        title: Text(r.sub.name,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(r.verdict.needsReminder
                            ? r.verdict.reason
                            : ReminderLog.label(r.sub.id)),
                        trailing: TextButton(
                          onPressed: done.contains(r.sub.id)
                              ? null
                              : () async {
                                  final ok = await _sendTemplate(
                                      r.sub, filter == 'expiry' ? MessageTemplates.expiryReminder : _reminderTemplate(r));
                                  if (ok && sheetContext.mounted) setS(() => done.add(r.sub.id));
                                },
                          child: Text(done.contains(r.sub.id) ? 'تم' : 'فتح واتساب'),
                        ),
                      ),
                  ]),
                ),
              ]),
            ),
          );
        },
      ),
    );
  }
}

/// نتيجة الفلترة المخزّنة: الصفوف المعروضة + أعداد الإحصائيات.
/// RX notifications change only the visible card whose source received a reading.
class _SignalSubscriberCard extends StatefulWidget {
  const _SignalSubscriberCard({required this.state, required this.row, required this.builder});
  final AppState state;
  final SmartRow row;
  final Widget Function(BuildContext, SmartRow) builder;

  @override
  State<_SignalSubscriberCard> createState() => _SignalSubscriberCardState();
}

class _SignalSubscriberCardState extends State<_SignalSubscriberCard> {
  late SmartRow row = widget.row;

  @override
  void initState() {
    super.initState();
    widget.state.rxTick.addListener(_onReading);
  }

  void _onReading() {
    if (!widget.state.rxChangedUsers.contains(row.sub.username.trim().toLowerCase())) return;
    final updated = SmartIndex.of(widget.state).rows
        .where((value) => value.sub.id == row.sub.id).firstOrNull;
    if (updated != null && !identical(updated, row)) setState(() => row = updated);
  }

  @override
  void didUpdateWidget(covariant _SignalSubscriberCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.state, widget.state)) {
      oldWidget.state.rxTick.removeListener(_onReading);
      widget.state.rxTick.addListener(_onReading);
    }
    if (!identical(oldWidget.row, widget.row)) row = widget.row;
  }

  @override
  void dispose() {
    widget.state.rxTick.removeListener(_onReading);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, row);
}

class _View {
  final List<SmartRow> items;
  final List<int> connCount; // بترتيب _Conn
  final List<int> subCount; // بترتيب _SubF
  final List<int> modeCount; // بترتيب _Mode
  final int debtCount;
  final SmartQuery query;
  const _View({
    required this.items,
    required this.connCount,
    required this.subCount,
    required this.modeCount,
    required this.debtCount,
    required this.query,
  });
  static const empty = _View(
      items: [],
      connCount: [0, 0, 0, 0],
      subCount: [0, 0, 0, 0],
      modeCount: [0, 0, 0, 0, 0],
      debtCount: 0,
      query: SmartQuery());
}
