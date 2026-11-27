import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../services/app_state.dart';

Map<String, dynamic> _m(Map<String, dynamic> t) =>
    t['model'] is Map ? Map<String, dynamic>.from(t['model']) : t;

String _dv(dynamic v) => v is Map ? '${v['displayValue'] ?? ''}' : (v == null ? '' : '$v');

String _date(dynamic v) {
  final d = DateTime.tryParse('${v ?? ''}')?.toLocal();
  return d == null ? '' : DateFormat('yyyy/MM/dd').format(d);
}

String _statusAr(String s) {
  switch (s.toLowerCase()) {
    case 'closed':
      return 'مغلق';
    case 'waiting for response':
      return 'بانتظار الرد';
    case 'open':
    case 'new':
      return 'مفتوح';
    case 'in progress':
      return 'قيد المعالجة';
    case 'resolved':
      return 'تم الحل';
  }
  return s;
}

/// شاشة الصيانة: تذاكر الدعم من بوابة المشروع الوطني (قراءة)
class TicketsScreen extends StatefulWidget {
  const TicketsScreen({super.key});
  @override
  State<TicketsScreen> createState() => _TicketsScreenState();
}

class _TicketsScreenState extends State<TicketsScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 3, vsync: this);
  final _items = <int, List<Map<String, dynamic>>>{0: [], 1: [], 2: []};
  final _total = <int, int>{0: 0, 1: 0, 2: 0};
  final _loading = <int, bool>{0: false, 1: false, 2: false};
  final _error = <int, String?>{};
  final _loaded = <int>{};

  @override
  void initState() {
    super.initState();
    _tabs.addListener(() {
      if (!_tabs.indexIsChanging && !_loaded.contains(_tabs.index)) {
        _load(_tabs.index, reset: true);
      }
    });
    _load(0, reset: true);
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _load(int tab, {bool reset = false}) async {
    if (_loading[tab] == true) return;
    setState(() {
      _loading[tab] = true;
      _error[tab] = null;
      if (reset) _items[tab] = [];
    });
    try {
      final page = (_items[tab]!.length ~/ 12) + 1;
      final r = await AppState.i.api.tickets(tab: tab, page: page);
      _items[tab]!.addAll(r.items);
      _total[tab] = r.total;
      _loaded.add(tab);
    } catch (e) {
      _error[tab] = 'تعذر تحميل التذاكر. تأكد من ربط حساب البوابة.';
    } finally {
      if (mounted) setState(() => _loading[tab] = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('الصيانة'),
        bottom: TabBar(controller: _tabs, tabs: const [
          Tab(text: 'مشتركيني'),
          Tab(text: 'معيّنة لي'),
          Tab(text: 'أنشأتها'),
        ]),
      ),
      body: TabBarView(
        controller: _tabs,
        children: [for (var i = 0; i < 3; i++) _list(i)],
      ),
    );
  }

  Widget _list(int tab) {
    final items = _items[tab]!;
    if (_loading[tab] == true && items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error[tab] != null && items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(_error[tab]!, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            OutlinedButton(
                onPressed: () => _load(tab, reset: true),
                child: const Text('إعادة المحاولة')),
          ]),
        ),
      );
    }
    if (items.isEmpty) {
      return const Center(child: Text('لا توجد تذاكر'));
    }
    return RefreshIndicator(
      onRefresh: () => _load(tab, reset: true),
      child: ListView.builder(
        padding: const EdgeInsets.all(12),
        itemCount: items.length + (items.length < _total[tab]! ? 1 : 0),
        itemBuilder: (context, i) {
          if (i == items.length) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: OutlinedButton(
                onPressed: _loading[tab] == true ? null : () => _load(tab),
                child: Text(_loading[tab] == true ? '...' : 'عرض المزيد'),
              ),
            );
          }
          return _card(items[i]);
        },
      ),
    );
  }

  Widget _card(Map<String, dynamic> raw) {
    final t = _m(raw);
    final cs = Theme.of(context).colorScheme;
    final status = '${t['status'] ?? ''}';
    final closed = status.toLowerCase() == 'closed';
    final title = _dv(t['self']).isNotEmpty ? _dv(t['self']) : _dv(t['category']);
    final id = '${(t['self'] is Map ? t['self']['id'] : t['id']) ?? ''}';
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: id.isEmpty
            ? null
            : () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => TicketDetailScreen(id: id, preview: t))),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                  child: Text(title,
                      style: const TextStyle(
                          fontWeight: FontWeight.w700, fontSize: 15))),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                decoration: BoxDecoration(
                  color: closed
                      ? cs.surfaceContainerHighest
                      : const Color(0x33E9AC18),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(_statusAr(status),
                    style: TextStyle(
                        fontSize: 12,
                        color: closed ? cs.onSurfaceVariant : const Color(0xFFB07A00))),
              ),
            ]),
            if ('${t['details'] ?? ''}'.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text('${t['details']}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
            ],
            const SizedBox(height: 8),
            Wrap(spacing: 14, runSpacing: 4, children: [
              if (_dv(t['customer']).isNotEmpty)
                _meta(Icons.person_outline, _dv(t['customer'])),
              if (_dv(t['zone']).isNotEmpty)
                _meta(Icons.place_outlined, _dv(t['zone'])),
              if (_date(t['createdAt']).isNotEmpty)
                _meta(Icons.event_outlined, _date(t['createdAt'])),
            ]),
          ]),
        ),
      ),
    );
  }

  Widget _meta(IconData i, String s) => Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(i, size: 14, color: Theme.of(context).colorScheme.onSurfaceVariant),
        const SizedBox(width: 4),
        Text(s,
            style: TextStyle(
                fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
      ]);
}

class TicketDetailScreen extends StatefulWidget {
  final String id;
  final Map<String, dynamic> preview;
  const TicketDetailScreen({super.key, required this.id, required this.preview});
  @override
  State<TicketDetailScreen> createState() => _TicketDetailScreenState();
}

class _TicketDetailScreenState extends State<TicketDetailScreen> {
  Map<String, dynamic>? _t;
  List<Map<String, dynamic>> _comments = [];
  String? _error;

  @override
  void initState() {
    super.initState();
    _t = widget.preview;
    _load();
  }

  Future<void> _load() async {
    try {
      final t = await AppState.i.api.ticketDetails(widget.id);
      final c = await AppState.i.api.ticketComments(widget.id);
      if (mounted) setState(() { _t = t; _comments = c; _error = null; });
    } catch (_) {
      if (mounted) setState(() => _error = 'تعذر تحديث التفاصيل');
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = _m(_t ?? {});
    final cs = Theme.of(context).colorScheme;
    Widget row(String k, String v) => v.isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(
                  width: 92,
                  child: Text(k,
                      style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13))),
              Expanded(child: SelectableText(v, style: const TextStyle(fontSize: 14))),
            ]),
          );
    return Scaffold(
      appBar: AppBar(
        title: Text(_dv(t['self']).isEmpty ? 'تذكرة' : _dv(t['self'])),
        actions: [IconButton(onPressed: _load, icon: const Icon(Icons.refresh))],
      ),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        if (_error != null)
          Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(_error!, style: TextStyle(color: cs.error))),
        Text('${t['details'] ?? ''}', style: const TextStyle(fontSize: 15, height: 1.6)),
        const Divider(height: 28),
        row('الحالة', _statusAr('${t['status'] ?? ''}')),
        row('رقم التذكرة', '${t['displayId'] ?? ''}'),
        row('المشترك', _dv(t['customer'])),
        row('الهاتف', _dv(t['caller'] is Map ? t['caller']['phoneNumber'] : '')),
        row('المنطقة', _dv(t['zone'])),
        row('النوع', _dv(t['category'])),
        row('المشكلة', _dv(t['issue'])),
        row('الإنشاء', _date(t['createdAt'])),
        row('آخر تحديث', _date(t['updatedAt'])),
        row('موعد الزيارة', _date(t['scheduleDate'])),
        row('الإغلاق', _date(t['closedAt'])),
        const Divider(height: 28),
        Text('التعليقات (${_comments.length})',
            style: const TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        if (_comments.isEmpty)
          Text('لا توجد تعليقات', style: TextStyle(color: cs.onSurfaceVariant)),
        for (final c in _comments)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${c['text'] ?? c['comment'] ?? c['body'] ?? c['content'] ?? ''}'),
                const SizedBox(height: 4),
                Text(_date(c['createdAt']),
                    style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
              ]),
            ),
          ),
      ]),
    );
  }
}
