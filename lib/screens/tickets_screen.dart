import 'dart:convert';
import '../core/i18n.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';

import '../services/app_state.dart';
import '../services/sync_coordinator.dart';
import '../core/semantic_colors.dart';

Map<String, dynamic> _m(Map<String, dynamic> t) =>
    t['model'] is Map ? Map<String, dynamic>.from(t['model']) : t;

String _dv(dynamic v) => v is Map ? '${v['displayValue'] ?? ''}' : (v == null ? '' : '$v');

String _optId(Map<String, dynamic> o) {
  final m = o['model'] is Map ? Map<String, dynamic>.from(o['model']) : o;
  final self = m['self'];
  if (self is Map && self['id'] != null) return '${self['id']}';
  return '${m['id'] ?? m['value'] ?? ''}';
}

String _optName(Map<String, dynamic> o) {
  final m = o['model'] is Map ? Map<String, dynamic>.from(o['model']) : o;
  final self = m['self'];
  for (final v in [
    if (self is Map) self['displayValue'],
    m['displayValue'],
    m['name'],
    m['title'],
    m['label'],
    m['code'],
    m['text'],
  ]) {
    final s = v is Map ? '${v['displayValue'] ?? v['name'] ?? ''}' : '${v ?? ''}';
    if (s.isNotEmpty && s != 'null') return s;
  }
  final out = <String>[];
  _collectStrings(m, out);
  return out.isEmpty ? _optId(o) : out.first;
}

bool _isClosed(dynamic status) {
  final x = '$status'.toLowerCase();
  return x == 'closed' || x == 'resolved';
}

void _collectStrings(dynamic v, List<String> out, [int depth = 0]) {
  if (depth > 5) return;
  if (v is String) {
    if (!RegExp(r'^[0-9a-fA-F-]{30,}$').hasMatch(v) &&
        !RegExp(r'^\d{4}-\d\d-\d\d').hasMatch(v) &&
        !RegExp(r'^[\d.\s]+$').hasMatch(v) &&
        v.trim().isNotEmpty) {
      out.add(v);
    }
  } else if (v is Map) {
    v.forEach((k, x) {
      _collectStrings(x, out, depth + 1);
    });
  } else if (v is List) {
    for (final x in v) {
      _collectStrings(x, out, depth + 1);
    }
  }
}

String _commentText(Map<String, dynamic> c) {
  for (final k in ['body', 'text', 'comment', 'message', 'content', 'note', 'description']) {
    final v = c[k];
    if (v is String && v.trim().isNotEmpty) return v;
  }
  final found = <String>[];
  c.forEach((k, v) {
    if (['createdBy', 'author', 'user', 'sender', 'owner', 'createdAt', 'updatedAt'].contains(k)) return;
    _collectStrings(v, found);
  });
  found.sort((a, b) => b.length.compareTo(a.length));
  return found.isEmpty ? '' : found.first;
}

String _commentAuthor(Map<String, dynamic> c) {
  for (final k in ['createdBy', 'author', 'user', 'sender', 'owner']) {
    final v = _dv(c[k]);
    if (v.isNotEmpty) return v;
  }
  return '';
}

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
  int _filter = 0; // 0 الكل، 1 مفتوحة، 2 مغلقة
  bool _serverFilter = true;
  final _loading = <int, bool>{0: false, 1: false, 2: false};
  final _error = <int, String?>{};
  final _loaded = <int>{};

  @override
  void initState() {
    super.initState();
    _tabs.addListener(() {
      if (_tabs.indexIsChanging) return;
      final idx = _tabs.index;
      if (!_loaded.contains(idx)) {
        _load(idx, reset: true).then((_) => _fill(idx));
      } else {
        _fill(idx);
      }
    });
    _load(0, reset: true).then((_) => _fill(0));
    SyncCoordinator.i.setFocus('tickets');
  }

  @override
  void dispose() {
    SyncCoordinator.i.setFocus('portal');
    _tabs.dispose();
    super.dispose();
  }

  /// عند اختيار «مفتوحة/مغلقة» نحمّل صفحات إضافية تلقائياً حتى نجد تذاكر مطابقة.
  Future<void> _fill(int tab) async {
    if (_filter == 0) {
      // «الكل»: نحمّل حتى ~120 تذكرة حتى تظهر المفتوحة القديمة أيضاً
      var g = 0;
      while (mounted && g++ < 10) {
        if (_items[tab]!.length >= 120 ||
            _items[tab]!.length >= _total[tab]! ||
            _error[tab] != null) break;
        if (_loading[tab] == true) {
          await Future.delayed(const Duration(milliseconds: 300));
          continue;
        }
        await _load(tab);
      }
      return;
    }
    var guard = 0;
    while (mounted && guard++ < 15) {
      final all = _items[tab]!;
      final matched = all.where((e) {
        final closed = _isClosed(_m(e)['status'] ?? '');
        return _filter == 2 ? closed : !closed;
      }).length;
      if (matched >= 12 || all.length >= _total[tab]! || _error[tab] != null) break;
      if (_loading[tab] == true) {
        await Future.delayed(const Duration(milliseconds: 300));
        continue;
      }
      await _load(tab);
    }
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
      final st = (_filter == 0 || !_serverFilter) ? null : _filter;
      ({int total, List<Map<String, dynamic>> items}) r;
      try {
        r = await AppState.i.api.tickets(tab: tab, page: page, status: st);
      } catch (e) {
        if (st == null) rethrow;
        _serverFilter = false; // الخادم رفض الفلتر → نفلتر داخل التطبيق
        r = await AppState.i.api.tickets(tab: tab, page: page);
      }
      _items[tab]!.addAll(r.items);
      _total[tab] = r.total;
      _loaded.add(tab);
    } catch (e) {
      _error[tab] = 'ما نجح تحميل التذاكر. تأكد من ربط حساب البوابة.';
    } finally {
      if (mounted) setState(() => _loading[tab] = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(Tr.t('الصيانة')),
        bottom: TabBar(controller: _tabs, tabs: const [
          Tab(text: 'مشتركيني'),
          Tab(text: 'معيّنة لي'),
          Tab(text: 'أنشأتها'),
        ]),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          final id = await Navigator.push<String>(context,
              MaterialPageRoute(builder: (_) => const CreateTicketScreen()));
          if (id != null) {
            _load(0, reset: true);
            _load(2, reset: true);
          }
        },
        icon: const Icon(Icons.add),
        label: Text(Tr.t('تذكرة جديدة')),
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: Row(children: [
            for (final e in const [(0, 'الكل'), (1, 'مفتوحة'), (2, 'مغلقة')])
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 8),
                child: ChoiceChip(
                  label: Text(e.$2),
                  selected: _filter == e.$1,
                  onSelected: (_) {
                    setState(() {
                      _filter = e.$1;
                      _loaded.clear();
                      for (final k in _items.keys) {
                        _items[k] = [];
                        _total[k] = 0;
                      }
                    });
                    final idx = _tabs.index;
                    _load(idx, reset: true).then((_) => _fill(idx));
                  },
                ),
              ),
          ]),
        ),
        Expanded(
          child: TabBarView(
            controller: _tabs,
            children: [for (var i = 0; i < 3; i++) _list(i)],
          ),
        ),
      ]),
    );
  }

  Widget _list(int tab) {
    final all = _items[tab]!;
    final filtered = _filter == 0
        ? all
        : all.where((e) {
            final closed = _isClosed(_m(e)['status'] ?? '');
            return _filter == 2 ? closed : !closed;
          }).toList();
    bool waiting(Map<String, dynamic> e) =>
        '${_m(e)['status'] ?? ''}'.toLowerCase() == 'waiting for response';
    final wait = filtered.where(waiting).toList();
    final rest = filtered.where((e) => !waiting(e)).toList();
    final items = <dynamic>[
      if (wait.isNotEmpty) Tr.p('بانتظار الرد ({0})', [wait.length]),
      ...wait,
      if (wait.isNotEmpty && rest.isNotEmpty) 'باقي التذاكر',
      ...rest,
    ];
    final hasMore = all.length < _total[tab]!;
    if (_loading[tab] == true && all.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error[tab] != null && all.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(_error[tab]!, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            OutlinedButton(
                onPressed: () => _load(tab, reset: true),
                child: Text(Tr.t('إعادة المحاولة'))),
          ]),
        ),
      );
    }
    if (items.isEmpty && !hasMore) {
      return Center(child: Text(Tr.t('ماكو تذاكر')));
    }
    return RefreshIndicator(
      onRefresh: () => _load(tab, reset: true),
      child: ListView.builder(
        padding: const EdgeInsets.all(12),
        itemCount: items.length + (hasMore ? 1 : 0),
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
          final it = items[i];
          if (it is String) {
            return _header(
                it,
                it.startsWith('بانتظار')
                    ? SemanticColors.of(context).warn
                    : const Color(0xFF9096A3));
          }
          return _card(it as Map<String, dynamic>);
        },
      ),
    );
  }

  Color _stColor(String status) {
    switch (status.toLowerCase()) {
      case 'waiting for response':
        return SemanticColors.of(context).warn;
      case 'open':
      case 'new':
        return const Color(0xFF1E9E6A);
      case 'in progress':
        return const Color(0xFF3B6FE0);
    }
    return const Color(0xFF9096A3);
  }

  Widget _card(Map<String, dynamic> raw) {
    final t = _m(raw);
    final cs = Theme.of(context).colorScheme;
    final status = '${t['status'] ?? ''}';
    final closed = _isClosed(status);
    final col = _stColor(status);
    final title = _dv(t['self']).isNotEmpty ? _dv(t['self']) : _dv(t['category']);
    final id = '${(t['self'] is Map ? t['self']['id'] : t['id']) ?? ''}';
    final cust = _dv(t['customer']);
    final zone = _dv(t['zone']);
    final date = _date(t['createdAt']);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: cs.outlineVariant.withOpacity(0.6)),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withOpacity(0.04),
              blurRadius: 8,
              offset: const Offset(0, 2)),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: id.isEmpty
              ? null
              : () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => TicketDetailScreen(id: id, preview: t))),
          child: IntrinsicHeight(
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Container(width: 5, color: col),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Expanded(
                              child: Text(title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 15,
                                      color: closed
                                          ? cs.onSurfaceVariant
                                          : cs.onSurface))),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: col.withOpacity(0.13),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Row(mainAxisSize: MainAxisSize.min, children: [
                              Container(
                                  width: 7,
                                  height: 7,
                                  decoration: BoxDecoration(
                                      color: col, shape: BoxShape.circle)),
                              const SizedBox(width: 5),
                              Text(_statusAr(status),
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: col)),
                            ]),
                          ),
                        ]),
                        if (cust.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          _meta(Icons.person_outline, cust),
                        ],
                        if ('${t['details'] ?? ''}'.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text('${t['details']}',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 13, color: cs.onSurfaceVariant)),
                        ],
                        const SizedBox(height: 10),
                        Row(children: [
                          if (zone.isNotEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: cs.surfaceContainerHighest,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Row(mainAxisSize: MainAxisSize.min, children: [
                                Icon(Icons.place_outlined,
                                    size: 13, color: cs.onSurfaceVariant),
                                const SizedBox(width: 3),
                                Text(zone,
                                    style: TextStyle(
                                        fontSize: 11.5,
                                        color: cs.onSurfaceVariant)),
                              ]),
                            ),
                          const Spacer(),
                          if (date.isNotEmpty)
                            _meta(Icons.event_outlined, date),
                        ]),
                      ]),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _meta(IconData i, String s) => Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(i, size: 14, color: Theme.of(context).colorScheme.onSurfaceVariant),
        const SizedBox(width: 4),
        Flexible(
          child: Text(s,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 12.5,
                  color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ),
      ]);

  Widget _header(String text, Color c) => Padding(
        padding: const EdgeInsets.fromLTRB(2, 8, 2, 10),
        child: Row(children: [
          Container(
              width: 4,
              height: 18,
              decoration: BoxDecoration(
                  color: c, borderRadius: BorderRadius.circular(4))),
          const SizedBox(width: 8),
          Text(text,
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
        ]),
      );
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
  final _reply = TextEditingController();
  bool _sending = false;
  final _replyPhotos = <File>[];
  String? _locLink;
  bool _locBusy = false;

  Future<void> _getLocation() async {
    if (_locBusy) return;
    setState(() => _locBusy = true);
    String? err;
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        err = 'شغّل خدمة الموقع (GPS)';
      } else {
        var perm = await Geolocator.checkPermission();
        if (perm == LocationPermission.denied) {
          perm = await Geolocator.requestPermission();
        }
        if (perm == LocationPermission.denied ||
            perm == LocationPermission.deniedForever) {
          err = 'ما انسمح بالوصول للموقع';
        } else {
          final p = await Geolocator.getCurrentPosition(
              locationSettings: const LocationSettings(
                  accuracy: LocationAccuracy.high,
                  timeLimit: Duration(seconds: 20)));
          _locLink =
              'https://www.google.com/maps?q=${p.latitude.toStringAsFixed(6)},${p.longitude.toStringAsFixed(6)}';
        }
      }
    } catch (_) {
      err = 'ما نجح تحديد الموقع';
    }
    if (mounted) {
      setState(() => _locBusy = false);
      if (err != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
      }
    }
  }

  Future<void> _pickReply(ImageSource src) async {
    try {
      final x = await ImagePicker().pickImage(source: src, imageQuality: 80, maxWidth: 1800);
      if (x != null) setState(() => _replyPhotos.add(File(x.path)));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(Tr.t('ما نجح فتح الكاميرا/الاستوديو'))));
      }
    }
  }

  void _replyPhotoSheet() {
    showModalBottomSheet(
      context: context,
      builder: (_) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.photo_library_outlined),
            title: Text(Tr.t('من الاستوديو')),
            onTap: () { Navigator.pop(context); _pickReply(ImageSource.gallery); },
          ),
          ListTile(
            leading: const Icon(Icons.photo_camera_outlined),
            title: Text(Tr.t('تصوير بالكاميرا')),
            onTap: () { Navigator.pop(context); _pickReply(ImageSource.camera); },
          ),
        ]),
      ),
    );
  }

  @override
  void dispose() {
    _reply.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final txt = _reply.text.trim();
    if ((txt.isEmpty && _replyPhotos.isEmpty && _locLink == null) || _sending) return;
    setState(() => _sending = true);
    var step = 'الرد';
    try {
      if (txt.isNotEmpty || _locLink != null) {
        final body = [
          if (txt.isNotEmpty) txt,
          if (_locLink != null) Tr.p('📍 الموقع: {0}', [_locLink]),
        ].join('\n');
        await AppState.i.api.postTicketComment(widget.id, body);
        _reply.clear();
        _locLink = null;
      }
      if (_replyPhotos.isNotEmpty) {
        step = 'رفع الصور';
        final ids = <String>[];
        for (final f in _replyPhotos) {
          ids.add(await AppState.i.api.uploadFile(f));
        }
        await AppState.i.api.addTicketAttachments(widget.id, ids);
        _replyPhotos.clear();
      }
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(Tr.p('ما نجح إرسال {0} ({1})', [step, e]))));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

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
      if (mounted) setState(() => _error = 'ما نجح تحديث التفاصيل');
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
      bottomNavigationBar: _isClosed(t['status'] ?? '')
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text(Tr.t('التذكرة مسكّرة — ما تكدر تضيف تعليق'),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: cs.onSurfaceVariant)),
              ),
            )
          : SafeArea(
        child: Padding(
          padding: EdgeInsets.only(
              left: 10,
              right: 10,
              bottom: MediaQuery.of(context).viewInsets.bottom + 6,
              top: 6),
          child: Row(children: [
            IconButton(
              onPressed: (_sending || _locBusy) ? null : _getLocation,
              icon: _locBusy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : Icon(_locLink == null
                      ? Icons.location_on_outlined
                      : Icons.location_on,
                      color: _locLink == null ? null : SemanticColors.of(context).ok),
            ),
            IconButton(
              onPressed: _sending ? null : _replyPhotoSheet,
              icon: Badge(
                isLabelVisible: _replyPhotos.isNotEmpty,
                label: Text('${_replyPhotos.length}'),
                child: const Icon(Icons.add_a_photo_outlined),
              ),
            ),
            Expanded(
              child: TextField(
                controller: _reply,
                minLines: 1,
                maxLines: 4,
                decoration: InputDecoration(
                    hintText: Tr.t('اكتب رد...'), border: OutlineInputBorder()),
              ),
            ),
            const SizedBox(width: 6),
            IconButton.filled(
              onPressed: _sending ? null : _send,
              icon: _sending
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.send),
            ),
          ]),
        ),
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
        Text(Tr.p('التعليقات ({0})', [_comments.length]),
            style: const TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        if (_comments.isEmpty)
          Text(Tr.t('ماكو تعليقات'), style: TextStyle(color: cs.onSurfaceVariant)),
        for (final c in _comments)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (_commentAuthor(c).isNotEmpty)
                  Text(_commentAuthor(c),
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: cs.primary)),
                Text(_commentText(c).isEmpty ? '(تعليق بلا نص)' : _commentText(c)),
                if (_commentText(c).isEmpty)
                  SelectableText(
                      jsonEncode(c).length > 400
                          ? jsonEncode(c).substring(0, 400)
                          : jsonEncode(c),
                      style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant)),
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


/// إنشاء تذكرة صيانة جديدة (مشاكلي: بالمنطقة)
class CreateTicketScreen extends StatefulWidget {
  const CreateTicketScreen({super.key});
  @override
  State<CreateTicketScreen> createState() => _CreateTicketScreenState();
}

class _CreateTicketScreenState extends State<CreateTicketScreen> {
  List<Map<String, dynamic>> _cats = [];
  List<Map<String, dynamic>> _zones = [];
  String? _cat;
  String? _zone;
  final _summary = TextEditingController();
  final _details = TextEditingController();
  final _photos = <File>[];
  bool _loading = true;
  bool _busy = false;
  String? _err;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _summary.dispose();
    _details.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    try {
      final c = await AppState.i.api.ticketCategories();
      final z = await AppState.i.api.zones();
      if (mounted) setState(() { _cats = c; _zones = z; _loading = false; });
    } catch (_) {
      if (mounted) setState(() { _err = 'ما نجح تحميل الأنواع والمناطق'; _loading = false; });
    }
  }

  Future<void> _pick(ImageSource src) async {
    try {
      final x = await ImagePicker().pickImage(source: src, imageQuality: 80, maxWidth: 1800);
      if (x != null) setState(() => _photos.add(File(x.path)));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(Tr.t('ما نجح فتح الكاميرا/الاستوديو'))));
      }
    }
  }

  void _photoSheet() {
    showModalBottomSheet(
      context: context,
      builder: (_) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.photo_library_outlined),
            title: Text(Tr.t('من الاستوديو')),
            onTap: () { Navigator.pop(context); _pick(ImageSource.gallery); },
          ),
          ListTile(
            leading: const Icon(Icons.photo_camera_outlined),
            title: Text(Tr.t('تصوير بالكاميرا')),
            onTap: () { Navigator.pop(context); _pick(ImageSource.camera); },
          ),
        ]),
      ),
    );
  }

  Future<void> _submit() async {
    if (_cat == null || _zone == null || _summary.text.trim().isEmpty) {
      setState(() => _err = 'اختر النوع والمنطقة واكتب العنوان');
      return;
    }
    setState(() { _busy = true; _err = null; });
    try {
      final ids = <String>[];
      for (final f in _photos) {
        ids.add(await AppState.i.api.uploadFile(f));
      }
      final id = await AppState.i.api.createTicket(
        categoryId: _cat!,
        summary: _summary.text.trim(),
        details: _details.text.trim(),
        zoneId: _zone!,
        attachmentsIds: ids,
      );
      if (mounted) Navigator.pop(context, id);
    } catch (e) {
      if (mounted) setState(() { _busy = false; _err = 'ما نجح إنشاء التذكرة'; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(Tr.t('تذكرة جديدة'))),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.all(14), children: [
              DropdownButtonFormField<String>(
                value: _cat,
                isExpanded: true,
                decoration: InputDecoration(labelText: Tr.t('النوع'), border: OutlineInputBorder()),
                items: [
                  for (final c in _cats)
                    DropdownMenuItem(value: _optId(c), child: Text(_optName(c))),
                ],
                onChanged: (v) => setState(() => _cat = v),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: _zone,
                isExpanded: true,
                decoration: InputDecoration(labelText: Tr.t('المنطقة'), border: OutlineInputBorder()),
                items: [
                  for (final z in _zones)
                    DropdownMenuItem(value: _optId(z), child: Text(_optName(z))),
                ],
                onChanged: (v) => setState(() => _zone = v),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _summary,
                decoration: InputDecoration(labelText: Tr.t('العنوان'), border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _details,
                minLines: 4,
                maxLines: 8,
                decoration: InputDecoration(labelText: Tr.t('التفاصيل'), border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (var i = 0; i < _photos.length; i++)
                  Stack(children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.file(_photos[i], width: 80, height: 80, fit: BoxFit.cover),
                    ),
                    Positioned(
                      top: 0,
                      left: 0,
                      child: InkWell(
                        onTap: () => setState(() => _photos.removeAt(i)),
                        child: const CircleAvatar(
                            radius: 10,
                            backgroundColor: Colors.black54,
                            child: Icon(Icons.close, size: 14, color: Colors.white)),
                      ),
                    ),
                  ]),
              ]),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy ? null : _photoSheet,
                icon: const Icon(Icons.add_a_photo_outlined),
                label: Text(Tr.t('إرفاق صورة')),
              ),
              if (_err != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(_err!, style: TextStyle(color: cs.error)),
                ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _busy ? null : _submit,
                child: _busy
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(Tr.t('إنشاء التذكرة')),
              ),
            ]),
    );
  }
}
