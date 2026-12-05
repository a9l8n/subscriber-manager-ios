import '../widgets/transition_dialog.dart';
import '../core/app_version.dart';
import '../services/smart/reminder_eligibility.dart';
import 'debt_control_screen.dart';
import 'desktop/workspace_frame.dart';
import '../services/messaging/milano_connect.dart';
import 'milano/whatsapp_center_screen.dart';
import '../services/messaging/operation_delivery.dart';
import 'dart:async';
import 'dart:ui' as ui;

import 'package:excel/excel.dart' as xl;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../widgets/smart_amount_field.dart';
import '../core/semantic_colors.dart';
import '../widgets/fx.dart';
import '../widgets/debt_retry.dart';
import '../widgets/glass_nav.dart';
import '../widgets/nav_hub.dart';
import '../services/smart/smart_index.dart';
import 'financial_center_screen.dart';
import 'ops_log_screen.dart';
import '../models/subscriber.dart';
import '../services/app_state.dart';
import '../services/finance/finance_engine.dart';
import '../services/finance/finance_ids.dart';
import '../services/finance/finance_time.dart';
import 'finance_detail_screen.dart';
import '../services/message_templates.dart';
import '../services/reminder_log.dart';
import '../services/local_auth.dart';
import 'global_search_screen.dart';
import 'home_screen.dart';
import 'insights_screens.dart';
import 'smart_finance_screen.dart';
import 'tickets_screen.dart';
import '../services/sync_coordinator.dart';
import '../services/notification_center.dart';
import '../services/notification_service.dart';
import 'notification_center_screen.dart';
import 'link_panel_screen.dart';
import 'settings_screen.dart';
import '../widgets/tab_fade.dart';
import 'speed_test_screen.dart';
import 'subscribers_screen.dart';

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

DateTime? _localTransactionDate(Map<String, dynamic> transaction) {
  for (final key in [
    'createdAt',
    'timestamp',
    'operationDate',
    'date',
    'time',
  ]) {
    final raw = '${transaction[key] ?? ''}'.trim();
    if (raw.isEmpty) continue;
    final parsed = DateTime.tryParse(raw);
    if (parsed != null) return parsed.toLocal();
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
        // Try the other historical date formats.
      }
    }
  }
  return null;
}

/// فترات الشاشات المالية بتوقيت بغداد (لا توقيت الجهاز): يومي/أسبوعي(7 أيام)/شهري/الكل.
FinRange _finRangeOfPeriod(String period) => switch (period) {
      'يومي' => FinRange.today(),
      'أسبوعي' => FinRange.week(),
      'شهري' => FinRange.month(),
      _ => FinRange.all,
    };

FinPeriod _finPeriodOf(String period) => switch (period) {
      'يومي' => FinPeriod.today,
      'أسبوعي' => FinPeriod.week,
      'شهري' => FinPeriod.month,
      _ => FinPeriod.all,
    };

DateTime? _wallOfTransaction(Map<String, dynamic> t) {
  for (final k in const ['createdAt', 'timestamp', 'operationDate', 'date', 'time']) {
    final w = BaghdadTime.parse(t[k]);
    if (w != null) return w;
  }
  return null;
}

bool _inLocalPeriod(Map<String, dynamic> transaction, String period) {
  if (period == 'الكل') return true;
  final w = _wallOfTransaction(transaction);
  if (w == null) return false;
  return _finRangeOfPeriod(period).contains(w);
}

double _localAmount(Object? value) =>
    value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

String _localMoney(double amount) =>
    '${NumberFormat('#,##0', 'en').format(amount)} د.ع';

Widget _periodPills({
  required String value,
  required ValueChanged<String> onChanged,
  Color? selectedColor,
  List<String> options = const ['يومي', 'أسبوعي', 'شهري'],
}) =>
    Wrap(
      alignment: WrapAlignment.center,
      spacing: 8,
      children: options
          .map((option) => ChoiceChip(
                label: Text(option),
                selected: option == value,
                onSelected: (_) => onChanged(option),
                selectedColor: selectedColor,
              ))
          .toList(),
    );

class AccountStatsScreen extends StatefulWidget {
  const AccountStatsScreen({super.key});

  @override
  State<AccountStatsScreen> createState() => _AccountStatsScreenState();
}

class _AccountStatsScreenState extends State<AccountStatsScreen> {
  String _period = 'يومي';
  bool _showHelp = true;

  @override
  void initState() {
    super.initState();
    AppState.i.addListener(_refresh);
  }

  @override
  void dispose() {
    AppState.i.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final state = AppState.i;
    final records = state.transactions
        .where((item) => _inLocalPeriod(item, _period))
        .toList();
    // المقبوض من المحرك الموحّد (المخزنان + التجديد النقدي) لنفس الفترة بتوقيت بغداد.
    final paid = state.finance.summarize(_finRangeOfPeriod(_period)).collected;
    final activations = records
        .where((item) =>
            item['type'] == 'activation' ||
            item['type'] == 'renewal' ||
            item['type'] == 'activation_paid' ||
            item['type'] == 'activation_debt')
        .length;
    final blue = Theme.of(context).colorScheme.primary;
    return Scaffold(
      appBar: AppBar(
          title: const Text('حسابي'),
          centerTitle: true),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_showHelp)
            Card(
              elevation: 0,
              color: const Color(0x262D91E8),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                  side: const BorderSide(color: Color(0x662D91E8))),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(children: [
                        Icon(Icons.info_outline, color: Theme.of(context).colorScheme.primary),
                        const SizedBox(width: 8),
                        const Expanded(
                            child: Text('شلون تستخدم هذه الصفحة؟',
                                textAlign: TextAlign.right,
                                style: TextStyle(fontWeight: FontWeight.bold))),
                        IconButton(
                            onPressed: () => setState(() => _showHelp = false),
                            icon: const Icon(Icons.close))
                      ]),
                      const Text(
                          '• اختر الفترة الزمنية (يومي، أسبوعي، شهري) لعرض الإحصائيات.\n• الدين الكلي يعرض إجمالي الديون المستحقة.\n• الدين المسدد يعرض المبالغ اللي انجمعت خلال الفترة.\n• إحصائيات التفعيل تعرض عدد عمليات التفعيل والتجديد المسجلة محلياً.',
                          textAlign: TextAlign.right),
                    ]),
              ),
            ),
          const SizedBox(height: 12),
          Card(
              child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: _periodPills(
                      value: _period,
                      onChanged: (value) => setState(() => _period = value),
                      selectedColor: blue))),
          const SizedBox(height: 12),
          _accountSummaryCard(
              title: 'الإحصائيات المالية',
              icon: Icons.account_balance_wallet_outlined,
              color: blue,
              rows: [
                ('الدين الكلي', _localMoney(state.totalDebt), () => _openDebtors(context)),
                ('المقبوض خلال الفترة', _localMoney(paid), () => FinanceDetailScreen.open(
                    context,
                    title: 'المقبوضات',
                    period: _finPeriodOf(_period),
                    kinds: finIncomeKinds)),
              ]),
          const SizedBox(height: 14),
          _accountSummaryCard(
              title: 'إحصائيات التفعيل',
              icon: Icons.check_circle_outline,
              color: const Color(0xFF368E45),
              rows: [
                ('عدد التفعيلات والتجديدات', '$activations', null),
              ]),
        ],
      ),
      bottomNavigationBar: SafeArea(
          child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 12),
              child: _periodPills(
                  value: _period,
                  onChanged: (value) => setState(() => _period = value),
                  selectedColor: blue))),
    );
  }

  void _openDebtors(BuildContext context) {
    // الدين الكلي رصيد حالي (ليس حركة): يُعرض بقائمة المدينين.
    Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => const DebtorsScreen(mode: DebtorsMode.payment)));
  }

  Widget _accountSummaryCard(
          {required String title,
          required IconData icon,
          required Color color,
          required List<(String, String, VoidCallback?)> rows}) =>
      Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
            gradient: LinearGradient(colors: [
              color,
              Color.lerp(color, const Color(0xFF59A9F4), .35)!
            ]),
            borderRadius: BorderRadius.circular(22),
            boxShadow: [
              BoxShadow(
                  color: color.withOpacity(.2),
                  blurRadius: 15,
                  offset: const Offset(0, 6))
            ]),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            Text(title,
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 19,
                    fontWeight: FontWeight.w800)),
            const SizedBox(width: 8),
            Icon(icon, color: Colors.white)
          ]),
          const SizedBox(height: 16),
          Container(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                  color: Colors.white.withOpacity(.12),
                  borderRadius: BorderRadius.circular(16)),
              child: Column(
                  children: rows
                      .map((row) => InkWell(
                        onTap: row.$3,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          child: Row(children: [
                            Expanded(
                                child: Text(row.$2,
                                    style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 18,
                                        fontWeight: FontWeight.w700))),
                            Text(row.$1,
                                style: const TextStyle(color: Colors.white))
                          ]))))
                      .toList())),
        ]),
      );
}

class NotesScreen extends StatefulWidget {
  const NotesScreen({super.key, this.onNavigate});

  final ValueChanged<int>? onNavigate;

  @override
  State<NotesScreen> createState() => _NotesScreenState();
}

class _NotesScreenState extends State<NotesScreen> {
  static const _purple = Color(0xFF6856D9);
  static const _priorities = ['الكل', 'عالية', 'متوسطة', 'منخفضة'];
  final _search = TextEditingController();
  String _priority = 'الكل';

  List<Map<String, dynamic>> get _notes {
    final value = AppState.i.settings['localNotes'];
    return value is List
        ? value
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList()
        : <Map<String, dynamic>>[];
  }

  List<Map<String, dynamic>> get _filteredNotes {
    final query = _search.text.trim().toLowerCase();
    final result = _notes.where((note) {
      final priorityMatches =
          _priority == 'الكل' || '${note['priority'] ?? 'متوسطة'}' == _priority;
      final content = '${note['content'] ?? note['text'] ?? ''}';
      final title = '${note['title'] ?? ''}';
      return priorityMatches &&
          (query.isEmpty || '$title $content'.toLowerCase().contains(query));
    }).toList();
    result.sort((a, b) => _noteDate(b).compareTo(_noteDate(a)));
    return result;
  }

  DateTime _noteDate(Map<String, dynamic> note) =>
      DateTime.tryParse('${note['updatedAt'] ?? note['createdAt'] ?? ''}') ??
      DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    AppState.i.addListener(_refresh);
    _search.addListener(_refresh);
  }

  @override
  void dispose() {
    AppState.i.removeListener(_refresh);
    _search.removeListener(_refresh);
    _search.dispose();
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Color _priorityColor(String priority) => switch (priority) {
        'عالية' => SemanticColors.of(context).bad,
        'منخفضة' => SemanticColors.of(context).ok,
        _ => SemanticColors.of(context).warn,
      };

  IconData _priorityIcon(String priority) => switch (priority) {
        'عالية' => Icons.priority_high_rounded,
        'منخفضة' => Icons.keyboard_arrow_down_rounded,
        _ => Icons.remove_rounded,
      };

  Future<void> _editNote({Map<String, dynamic>? note}) async {
    final draft = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) => _NoteEditorDialog(note: note),
    );
    if (draft == null || !mounted) return;

    final notes = _notes;
    final now = DateTime.now().toIso8601String();
    if (note == null) {
      notes.add({
        'id': DateTime.now().microsecondsSinceEpoch.toString(),
        'title': draft['title'],
        'content': draft['content'],
        'text': draft['content'],
        'priority': draft['priority'],
        'createdAt': now,
        'updatedAt': now,
      });
    } else {
      final index = notes.indexWhere((item) => _sameNote(item, note));
      if (index < 0) return;
      notes[index] = {
        ...notes[index],
        'title': draft['title'],
        'content': draft['content'],
        'text': draft['content'],
        'priority': draft['priority'],
        'updatedAt': now,
      };
    }
    try {
      await AppState.i.setSetting('localNotes', notes);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('ما نجح حفظ الملاحظة')),
        );
      }
    }
  }

  bool _sameNote(Map<String, dynamic> a, Map<String, dynamic> b) {
    final id = '${b['id'] ?? ''}';
    if (id.isNotEmpty) return '${a['id'] ?? ''}' == id;
    return '${a['createdAt'] ?? ''}' == '${b['createdAt'] ?? ''}' &&
        '${a['title'] ?? ''}' == '${b['title'] ?? ''}' &&
        '${a['content'] ?? a['text'] ?? ''}' ==
            '${b['content'] ?? b['text'] ?? ''}';
  }

  Future<void> _deleteNote(Map<String, dynamic> note) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('حذف الملاحظة'),
        content: const Text('تريد تحذف هذه الملاحظة؟'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('إلغاء'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final notes = _notes;
    final index = notes.indexWhere((item) => _sameNote(item, note));
    if (index < 0) return;
    notes.removeAt(index);
    await AppState.i.setSetting('localNotes', notes);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          centerTitle: true,
          foregroundColor: Colors.white,
          title: const Text('الملاحظات',
              style: TextStyle(fontWeight: FontWeight.w900)),
          flexibleSpace: const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: [Color(0xFF667DE8), Color(0xFF7443A0)],
              ),
            ),
          ),
          actions: [
            IconButton(
              tooltip: 'تحديث',
              onPressed: _refresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        body: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
            child: Container(
              height: 68,
              padding: const EdgeInsetsDirectional.only(start: 8, end: 12),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                borderRadius: BorderRadius.circular(22),
                boxShadow: const [
                  BoxShadow(
                      color: Color(0x12000000),
                      blurRadius: 15,
                      offset: Offset(0, 5)),
                ],
              ),
              child: Row(children: [
                Expanded(
                  child: TextField(
                    controller: _search,
                    textAlign: TextAlign.right,
                    textDirection: ui.TextDirection.rtl,
                    decoration: const InputDecoration(
                      hintText: 'ابحث في ملاحظاتك...',
                      prefixIcon: Icon(Icons.search_rounded),
                      border: InputBorder.none,
                    ),
                  ),
                ),
                IconButton.filled(
                  tooltip: 'بحث',
                  style: IconButton.styleFrom(
                    backgroundColor: _purple,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: _refresh,
                  icon: const Icon(Icons.search_rounded),
                ),
              ]),
            ),
          ),
          SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            scrollDirection: Axis.horizontal,
            reverse: true,
            child: Row(
              children: _priorities.map((priority) {
                final selected = priority == _priority;
                final color =
                    priority == 'الكل' ? _purple : _priorityColor(priority);
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: ChoiceChip(
                    label: Row(mainAxisSize: MainAxisSize.min, children: [
                      if (priority != 'الكل') ...[
                        Icon(_priorityIcon(priority), size: 15, color: color),
                        const SizedBox(width: 3),
                      ],
                      Text(priority == 'الكل' ? 'الكل ∞' : priority),
                    ]),
                    selected: selected,
                    selectedColor: color,
                    backgroundColor: Theme.of(context).colorScheme.surface,
                    labelStyle: TextStyle(
                      color: selected ? Colors.white : color,
                      fontWeight: FontWeight.w800,
                    ),
                    side: BorderSide(color: color.withOpacity(.22)),
                    onSelected: (_) => setState(() => _priority = priority),
                  ),
                );
              }).toList(),
            ),
          ),
          Expanded(
            child: _filteredNotes.isEmpty
                ? _emptyState()
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
                    itemCount: _filteredNotes.length,
                    itemBuilder: (context, index) =>
                        _noteCard(_filteredNotes[index]),
                  ),
          ),
        ]),
        floatingActionButton: FloatingActionButton(
          heroTag: 'add-note-screen',
          backgroundColor: _purple,
          foregroundColor: Colors.white,
          onPressed: () => _editNote(),
          child: const Icon(Icons.note_add_rounded, size: 28),
        ),
        bottomNavigationBar: widget.onNavigate == null ? null : _notesBottomBar(),
      );

  Widget _emptyState() => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 154,
              height: 154,
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                borderRadius: BorderRadius.circular(34),
                boxShadow: const [
                  BoxShadow(
                      color: Color(0x10000000),
                      blurRadius: 22,
                      offset: Offset(0, 8)),
                ],
              ),
              child: const Icon(Icons.note_add_rounded,
                  size: 74, color: Color(0xFFB9BABD)),
            ),
            const SizedBox(height: 28),
            Text(
              _search.text.isEmpty && _priority == 'الكل'
                  ? 'ماكو ملاحظات'
                  : 'ماكو نتائج',
              style: const TextStyle(
                  color: Color(0xFF757575),
                  fontSize: 20,
                  fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 12),
            const Text('اضغط على + لإضافة ملاحظة جديدة',
                style: TextStyle(color: Color(0xFF9A9A9A), fontSize: 15)),
          ]),
        ),
      );

  Widget _noteCard(Map<String, dynamic> note) {
    final priority = '${note['priority'] ?? 'متوسطة'}';
    final color = _priorityColor(priority);
    final title = '${note['title'] ?? ''}'.trim();
    final content = '${note['content'] ?? note['text'] ?? ''}'.trim();
    final date = _noteDate(note);
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      elevation: 2,
      color: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: color.withOpacity(.2)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => _editNote(note: note),
        child: Padding(
          padding: const EdgeInsets.all(15),
          child: Row(children: [
            PopupMenuButton<String>(
              tooltip: 'خيارات الملاحظة',
              onSelected: (value) =>
                  value == 'edit' ? _editNote(note: note) : _deleteNote(note),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'edit', child: Text('تعديل')),
                PopupMenuItem(value: 'delete', child: Text('حذف')),
              ],
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: Icon(Icons.more_vert_rounded,
                    color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Row(children: [
                    Expanded(
                      child: Text(
                        title.isEmpty ? 'ملاحظة' : title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w900),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Icon(Icons.flag_rounded, color: color, size: 19),
                  ]),
                  const SizedBox(height: 7),
                  Text(content,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: const TextStyle(height: 1.4)),
                  const SizedBox(height: 8),
                  Row(children: [
                    Text(
                      date.millisecondsSinceEpoch == 0
                          ? '${note['createdAt'] ?? ''}'
                          : DateFormat('yyyy/MM/dd · HH:mm', 'en').format(date),
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          fontSize: 11.5),
                    ),
                    const Spacer(),
                    Text(priority,
                        style: TextStyle(
                            color: color, fontWeight: FontWeight.w800)),
                  ]),
                ],
              ),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _notesBottomBar() => GlassNavBar(
        order: GlassNavBar.savedOrder(),
        selected: -1,
        onSelect: (index) => widget.onNavigate?.call(index),
      );
}

class _NoteEditorDialog extends StatefulWidget {
  const _NoteEditorDialog({this.note});

  final Map<String, dynamic>? note;

  @override
  State<_NoteEditorDialog> createState() => _NoteEditorDialogState();
}

class _NoteEditorDialogState extends State<_NoteEditorDialog> {
  static const _purple = Color(0xFF6856D9);
  late final TextEditingController _title;
  late final TextEditingController _content;
  late String _priority;

  @override
  void initState() {
    super.initState();
    _title = TextEditingController(text: '${widget.note?['title'] ?? ''}');
    _content = TextEditingController(
        text: '${widget.note?['content'] ?? widget.note?['text'] ?? ''}');
    _priority = '${widget.note?['priority'] ?? 'متوسطة'}';
    if (!['عالية', 'متوسطة', 'منخفضة'].contains(_priority)) {
      _priority = 'متوسطة';
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _content.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 22, vertical: 22),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
        backgroundColor: Theme.of(context).colorScheme.surface,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 480,
            maxHeight: MediaQuery.sizeOf(context).height * .78,
          ),
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 16, 0),
              child: Row(children: [
                IconButton(
                  tooltip: 'إغلاق',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                ),
                const Spacer(),
                Text(
                  widget.note == null ? 'إضافة ملاحظة' : 'تعديل الملاحظة',
                  style: const TextStyle(
                      fontSize: 19, fontWeight: FontWeight.w900),
                ),
              ]),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text('عنوان الملاحظة 📝',
                        textAlign: TextAlign.right,
                        style: TextStyle(fontWeight: FontWeight.w800)),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _title,
                      maxLength: 100,
                      textAlign: TextAlign.right,
                      textDirection: ui.TextDirection.rtl,
                      decoration: InputDecoration(
                        hintText: 'أدخل عنوان الملاحظة...',
                        filled: true,
                        fillColor: Theme.of(context).colorScheme.surface,
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(16),
                            borderSide: BorderSide.none),
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Text('محتوى الملاحظة ⚑',
                        textAlign: TextAlign.right,
                        style: TextStyle(fontWeight: FontWeight.w800)),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _content,
                      minLines: 5,
                      maxLines: 8,
                      maxLength: 1000,
                      textAlign: TextAlign.right,
                      textDirection: ui.TextDirection.rtl,
                      decoration: InputDecoration(
                        hintText: 'اكتب محتوى الملاحظة هنا...',
                        alignLabelWithHint: true,
                        filled: true,
                        fillColor: Theme.of(context).colorScheme.surface,
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(16),
                            borderSide: BorderSide.none),
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Text('أولوية الملاحظة',
                        textAlign: TextAlign.right,
                        style: TextStyle(fontWeight: FontWeight.w800)),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<String>(
                      initialValue: _priority,
                      isExpanded: true,
                      decoration: InputDecoration(
                        filled: true,
                        fillColor: Theme.of(context).colorScheme.surface,
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(16),
                            borderSide: BorderSide.none),
                      ),
                      items: [
                        (
                          'منخفضة',
                          Icons.keyboard_arrow_down_rounded,
                          SemanticColors.of(context).ok
                        ),
                        ('متوسطة', Icons.remove_rounded, SemanticColors.of(context).warn),
                        (
                          'عالية',
                          Icons.priority_high_rounded,
                          SemanticColors.of(context).bad
                        ),
                      ]
                          .map((item) => DropdownMenuItem(
                                value: item.$1,
                                child: Row(children: [
                                  Icon(item.$2, color: item.$3, size: 19),
                                  const SizedBox(width: 8),
                                  Text(item.$1),
                                ]),
                              ))
                          .toList(),
                      onChanged: (value) =>
                          setState(() => _priority = value ?? 'متوسطة'),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
              child: Row(children: [
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: _purple,
                      minimumSize: const Size.fromHeight(54),
                    ),
                    onPressed: () {
                      if (_title.text.trim().isEmpty &&
                          _content.text.trim().isEmpty) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                              content: Text('أدخل عنوان الملاحظة أو محتواها')),
                        );
                        return;
                      }
                      Navigator.pop(context, {
                        'title': _title.text.trim(),
                        'content': _content.text.trim(),
                        'priority': _priority,
                      });
                    },
                    icon: const Icon(Icons.add_rounded),
                    label: Text(widget.note == null
                        ? 'إضافة الملاحظة'
                        : 'حفظ التعديلات'),
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(100, 54),
                    backgroundColor: Theme.of(context).colorScheme.surface,
                  ),
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded, size: 17),
                  label: const Text('إلغاء'),
                ),
              ]),
            ),
          ]),
        ),
      );
}

class ExpenseLedgerScreen extends StatefulWidget {
  /// true: تفتح نافذة تسجيل حركة جديدة فور فتح الشاشة (من زر +).
  final bool openAddOnStart;
  const ExpenseLedgerScreen({super.key, this.openAddOnStart = false});
  @override
  State<ExpenseLedgerScreen> createState() => _ExpenseLedgerScreenState();
}

class _ExpenseLedgerScreenState extends State<ExpenseLedgerScreen> {
  static const _categories = <(String, IconData, Color)>[
    ('نقل', Icons.local_shipping_rounded, Color(0xFF37A9D6)),
    ('كهرباء', Icons.bolt_rounded, Color(0xFFF0AE24)),
    ('إيجار', Icons.apartment_rounded, Color(0xFF568FE0)),
    ('الكل', Icons.apps_rounded, Color(0xFF6654C7)),
    ('أخرى', Icons.more_horiz_rounded, Color(0xFF299C91)),
    ('رواتب', Icons.payments_rounded, Color(0xFFA94FC2)),
    (portalFundingCategory, Icons.add_card_rounded, Color(0xFF208F7E)),
    ('شراء مواد', Icons.shopping_bag_rounded, Color(0xFF59A86D)),
    ('صيانة', Icons.build_circle_rounded, Color(0xFFE68A38)),
    ('وير', Icons.cable_rounded, Color(0xFF7A6FD0)),
    ('راوتر', Icons.router_rounded, Color(0xFF2E9BC4)),
  ];
  String _category = 'الكل';
  String _period = 'الكل';
  bool _sortByDate = true;
  bool _adding = false;
  final Set<String> _deletingExpenses = {};

  @override
  void initState() {
    super.initState();
    AppState.i.addListener(_refresh);
    if (widget.openAddOnStart) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _add();
      });
    }
  }

  @override
  void dispose() {
    AppState.i.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  List<Map<String, dynamic>> get _entries {
    final result = AppState.i.transactions
        .where((item) =>
            (item['type'] == 'expense' ||
                finKindForTransaction(item) == FinKind.portalFunding) &&
            !_deletingExpenses.contains(_expenseKey(item)) &&
            (_category == 'الكل' || _expenseCategory(item) == _category) &&
            _inLocalPeriod(item, _period))
        .toList();
    result.sort((a, b) => _sortByDate
        ? (_localTransactionDate(b) ?? DateTime(0))
            .compareTo(_localTransactionDate(a) ?? DateTime(0))
        : _localAmount(b['amount']).compareTo(_localAmount(a['amount'])));
    return result;
  }

  String _expenseCategory(Map<String, dynamic> item) {
    if (finKindForTransaction(item) == FinKind.portalFunding) {
      return portalFundingCategory;
    }
    final category = '${item['category'] ?? ''}'.trim();
    final description = '${item['description'] ?? ''}'.trim();
    final normalized = '$category $description'.toLowerCase();
    if (normalized.contains('استقطاع') ||
        normalized.contains('راتب') ||
        normalized.contains('salary')) {
      return 'رواتب';
    }
    if (normalized.contains('نقل') ||
        normalized.contains('مواصلات') ||
        normalized.contains('transport')) {
      return 'نقل';
    }
    if (normalized.contains('كهرباء') || normalized.contains('electricity')) {
      return 'كهرباء';
    }
    if (normalized.contains('إيجار') ||
        normalized.contains('اجار') ||
        normalized.contains('rent')) {
      return 'إيجار';
    }
    if (normalized.contains('صيانة') || normalized.contains('maintenance')) {
      return 'صيانة';
    }
    if (normalized.contains('شراء مواد') || normalized.contains('materials')) {
      return 'شراء مواد';
    }
    return category;
  }

  Future<void> _add() async {
    if (_adding) return;
    _adding = true;
    try {
      final result = await showDialog<(String, double, String, FinanceAccount)>(
        context: context,
        builder: (dialogContext) =>
            _ExpenseEntryDialog(initialCategory: _category),
      );
      if (result == null || !mounted) return;
      final opId = FinanceIds.next();
      final saved = await saveConfirmedFinanceOperation(
        context,
        () => AppState.i.addExpense(
          category: result.$1,
          amount: result.$2,
          note: result.$3,
          fundingAccount: result.$4,
          opId: opId,
        ),
      );
      if (saved && mounted) await showSuccessCheck(context, 'تم تسجيل الحركة');
    } finally {
      _adding = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries;
    var expenses = 0.0, funding = 0.0;
    for (final item in entries) {
      final amount = _localAmount(item['amount']);
      if (finKindForTransaction(item) == FinKind.portalFunding) {
        funding += amount;
      } else {
        expenses += amount;
      }
    }
    final fundingOnly = _category == portalFundingCategory;
    return Scaffold(
      appBar:
          AppBar(title: const Text('المصروفات'), centerTitle: true, actions: [
        IconButton(
            tooltip: 'تحديث',
            onPressed: _refresh,
            icon: const Icon(Icons.refresh))
      ]),
      body: Column(children: [
        Expanded(
            child: ListView(
                padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
                children: [
              Container(
                  height: 98,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                      gradient: const LinearGradient(
                          colors: [Color(0xFFD9F0FF), Color(0xFFB3DDFA)]),
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: const [
                        BoxShadow(
                            color: Color(0x22000000),
                            blurRadius: 9,
                            offset: Offset(0, 4))
                      ]),
                  child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                            fundingOnly
                                ? 'إجمالي تعبئة رصيد البوابة $_period'
                                : _category == 'الكل'
                                    ? 'إجمالي المصروفات $_period'
                                    : 'إجمالي مصروفات $_category $_period',
                            style: TextStyle(
                                color: Color(0xFF1A5D9F),
                                fontWeight: FontWeight.bold)),
                        const SizedBox(height: 8),
                        Text(_localMoney(fundingOnly ? funding : expenses),
                            style: TextStyle(
                                fontSize: 27,
                                color: Theme.of(context).colorScheme.primary,
                                fontWeight: FontWeight.w800)),
                        if (!fundingOnly && funding > 0)
                          Text('تعبئة البوابة ${_localMoney(funding)}'),
                      ])),
              const SizedBox(height: 12),
              GridView.count(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  crossAxisCount: 3,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 1.03,
                  children: _categories.map(_categoryTile).toList()),
              const SizedBox(height: 22),
              Row(children: [
                IconButton(
                    tooltip: _sortByDate
                        ? 'الترتيب حسب المبلغ'
                        : 'الترتيب حسب التاريخ',
                    onPressed: () => setState(() => _sortByDate = !_sortByDate),
                    icon: const Icon(Icons.sort_rounded)),
                Text('$_period | ${entries.length} عنصر',
                    style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant)),
                const Spacer(),
                Text(
                    _category == 'الكل'
                        ? 'جميع المصروفات'
                        : 'مصروفات $_category',
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, fontSize: 17))
              ]),
              if (entries.isEmpty)
                SizedBox(
                    height: 225,
                    child: Center(
                        child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: const [
                          Icon(Icons.storefront_outlined,
                              size: 58, color: Color(0xFFB6B7BA)),
                          SizedBox(height: 12),
                          Text('ماكو مصروفات',
                              style:
                                  TextStyle(color: Colors.grey, fontSize: 15))
                        ]))),
              if (entries.isNotEmpty) ...entries.map(_expenseTile),
            ])),
        Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: SafeArea(
                top: false,
                child: Directionality(
                    textDirection: ui.TextDirection.ltr,
                    child: Row(children: [
                      FloatingActionButton.small(
                          heroTag: 'add-expense',
                          onPressed: _add,
                          child: const Icon(Icons.add)),
                      const SizedBox(width: 8),
                      Expanded(
                          child: Directionality(
                              textDirection: ui.TextDirection.rtl,
                              child: SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  reverse: true,
                                  child: _periodBar())))
                    ])))),
      ]),
    );
  }

  Widget _categoryTile((String, IconData, Color) item) {
    final selected = item.$1 == _category;
    return InkWell(
        onTap: () => setState(() => _category = item.$1),
        borderRadius: BorderRadius.circular(16),
        child: Container(
            decoration: BoxDecoration(
                color: item.$3.withOpacity(selected ? .23 : .12),
                border: Border.all(
                    color: item.$3.withOpacity(selected ? .88 : .48),
                    width: selected ? 2 : 1),
                borderRadius: BorderRadius.circular(16)),
            child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 7),
                child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(item.$2, color: item.$3, size: 25),
                      const SizedBox(height: 5),
                      FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(item.$1,
                              maxLines: 1,
                              style: const TextStyle(
                                  fontSize: 12, fontWeight: FontWeight.w700)))
                    ]))));
  }

  String _expenseTitle(Map<String, dynamic> item) {
    final description = '${item['description'] ?? ''}'.trim();
    final category = '${item['category'] ?? ''}'.trim();
    final legacyType = '${item['legacyType'] ?? ''}'.toLowerCase();
    if (_expenseCategory(item) == 'رواتب' &&
        (description.contains('استقط') ||
            description.contains('راتب') ||
            description.contains('salary') ||
            category.contains('استقطاع') ||
            category.contains('راتب') ||
            legacyType.contains('salary') ||
            legacyType.contains('deduct'))) {
      return 'استقطاع';
    }
    if (_expenseCategory(item) == 'رواتب' &&
        '${item['type'] ?? ''}'.toLowerCase().contains('salary')) {
      return 'استقطاع';
    }
    return description.isEmpty ? _expenseCategory(item) : description;
  }

  String _expenseDate(Map<String, dynamic> item) {
    final date = _localTransactionDate(item);
    if (date != null) {
      return DateFormat('a hh:mm - yyyy/MM/dd', 'en').format(date);
    }
    return '${item['date'] ?? ''}';
  }

  String _expenseKey(Map<String, dynamic> item) {
    final id = '${item['id'] ?? ''}'.trim();
    if (id.isNotEmpty) return id;
    return [
      item['category'],
      item['amount'],
      item['date'],
      item['createdAt'],
      item['description'],
    ].map((value) => '$value').join('|');
  }

  Future<bool> _confirmExpenseDelete() async =>
      await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('تأكيد الحذف'),
          content: const Text('متأكد تريد تحذف هذا المصروف؟'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('إلغاء'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('حذف'),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _deleteExpense(Map<String, dynamic> item) async {
    final key = _expenseKey(item);
    setState(() => _deletingExpenses.add(key));
    try {
      final deleted = await AppState.i.deleteExpense(item);
      if (!mounted) return;
      setState(() => _deletingExpenses.remove(key));
      if (deleted) unawaited(showSuccessCheck(context, 'تم حذف الحركة'));
      if (!deleted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('ما نجح العثور على المصروف لحذفه')),
        );
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _deletingExpenses.remove(key));
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('ما نجح حذف المصروف، جرّب مرة ثانية')),
      );
    }
  }

  Widget _expenseTile(Map<String, dynamic> item) {
    final category = _expenseCategory(item);
    final categoryStyle = _categories.where((entry) => entry.$1 == category);
    final color = categoryStyle.isEmpty
        ? const Color(0xFF6253B9)
        : categoryStyle.first.$3;
    final icon = categoryStyle.isEmpty
        ? Icons.receipt_long_outlined
        : categoryStyle.first.$2;
    final card = Card(
        margin: EdgeInsets.zero,
        color: Color.alphaBlend(color.withOpacity(.10),
            Theme.of(context).colorScheme.surface),
        elevation: 0,
        shadowColor: Colors.transparent,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: color.withOpacity(.28))),
        child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
            child: Row(children: [
              Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                      color: color.withOpacity(.18), shape: BoxShape.circle),
                  child: Icon(icon, color: color)),
              const SizedBox(width: 9),
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                    Text(_expenseTitle(item),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style: const TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 3),
                    Text(category == portalFundingCategory
                            ? '$category · ${FinanceAccount.fromField(item['fundingAccount']).label}'
                            : category,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style: TextStyle(
                            color: color,
                            fontSize: 11,
                            fontWeight: FontWeight.w600)),
                  ])),
              const SizedBox(width: 10),
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(_localMoney(_localAmount(item['amount'])),
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                        color: Theme.of(context).colorScheme.primary,
                        fontSize: 13,
                        fontWeight: FontWeight.w800)),
                const SizedBox(height: 3),
                Text(_expenseDate(item),
                    style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        fontSize: 11.5)),
              ])
            ])));
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Dismissible(
        key: ValueKey('expense-${_expenseKey(item)}'),
        direction: DismissDirection.endToStart,
        confirmDismiss: (_) => _confirmExpenseDelete(),
        onDismissed: (_) => _deleteExpense(item),
        secondaryBackground: Container(
          alignment: Alignment.centerLeft,
          padding: const EdgeInsetsDirectional.only(start: 22),
          decoration: BoxDecoration(
            color: SemanticColors.of(context).bad,
            borderRadius: BorderRadius.circular(18),
          ),
          child: const Icon(Icons.delete_outline_rounded,
              color: Colors.white, size: 27),
        ),
        child: card,
      ),
    );
  }

  Widget _periodBar() => SegmentedButton<String>(segments: const [
        ButtonSegment(value: 'الكل', label: Text('الكل')),
        ButtonSegment(value: 'يومي', label: Text('يومي')),
        ButtonSegment(value: 'أسبوعي', label: Text('أسبوعي')),
        ButtonSegment(value: 'شهري', label: Text('شهري'))
      ], selected: {
        _period
      }, onSelectionChanged: (value) => setState(() => _period = value.first));
}

class _ExpenseEntryDialog extends StatefulWidget {
  const _ExpenseEntryDialog({required this.initialCategory});

  final String initialCategory;

  @override
  State<_ExpenseEntryDialog> createState() => _ExpenseEntryDialogState();
}

class _ExpenseEntryDialogState extends State<_ExpenseEntryDialog> {
  final _amount = SmartAmountController(minimum: 1);
  final _note = TextEditingController();
  late String _category;
  FinanceAccount? _fundingAccount;
  bool _missingFundingSource = false;

  @override
  void initState() {
    super.initState();
    _category =
        widget.initialCategory == 'الكل' ? 'نقل' : widget.initialCategory;
  }

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
          title: Text(_category == portalFundingCategory
              ? 'تعبئة رصيد البوابة'
              : 'إضافة مصروف'),
          scrollable: true,
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            DropdownButtonFormField<String>(
                value: _category,
                decoration: const InputDecoration(labelText: 'التصنيف'),
                items: const [
                  'نقل',
                  'كهرباء',
                  'إيجار',
                  'صيانة',
                  'شراء مواد',
                  portalFundingCategory,
                  'رواتب',
                  'وير',
                  'راوتر',
                  'أخرى'
                ]
                    .map((item) =>
                        DropdownMenuItem(value: item, child: Text(item)))
                    .toList(),
                onChanged: (value) =>
                    setState(() => _category = value ?? _category)),
            if (_category == portalFundingCategory)
              DropdownButtonFormField<FinanceAccount>(
                initialValue: _fundingAccount,
                decoration: InputDecoration(labelText: 'مصدر تعبئة الرصيد',
                  errorText: _missingFundingSource ? 'حدد الحساب المصدر' : null),
                items: [
                  for (final account in FinanceAccount.values)
                    DropdownMenuItem(value: account, child: Text(account.label)),
                ],
                onChanged: (account) {
                  if (account != null) setState(() {
                    _fundingAccount = account;
                    _missingFundingSource = false;
                  });
                },
              ),
            SmartAmountField(
                controller: _amount,
                textAlign: TextAlign.right,
                decoration: const InputDecoration(
                    labelText: 'المبلغ بالدينار', suffixText: 'د.ع')),
            TextField(
                controller: _note,
                textAlign: TextAlign.right,
                decoration: const InputDecoration(labelText: 'ملاحظة'))
          ]),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('إلغاء')),
            FilledButton(
                onPressed: () {
                  final amount = _amount.amount;
                  if (amount == null || amount <= 0) return;
                  if (_category == portalFundingCategory && _fundingAccount == null) {
                    setState(() => _missingFundingSource = true);
                    return;
                  }
                  Navigator.pop(context, (_category, amount, _note.text.trim(),
                    _fundingAccount ?? FinanceAccount.cash));
                },
                child: const Text('حفظ'))
          ]);
}

class OperationsLogScreen extends StatefulWidget {
  const OperationsLogScreen({super.key, this.highlightId});

  /// عملية محددة تُعرض وحدها مبرزة (من إشعار)، مع زر لعرض كل العمليات.
  final String? highlightId;
  @override
  State<OperationsLogScreen> createState() => _OperationsLogScreenState();
}

class _OperationsLogScreenState extends State<OperationsLogScreen> {
  final _search = TextEditingController();
  String _period = 'يوم';
  String _kind = 'الكل';
  String? _focus;
  @override
  void initState() {
    super.initState();
    _focus = widget.highlightId;
    if (_focus != null) _period = 'الكل';
    AppState.i.addListener(_refresh);
    _search.addListener(_refresh);
  }

  @override
  void dispose() {
    AppState.i.removeListener(_refresh);
    _search.dispose();
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  bool _periodMatches(Map<String, dynamic> entry) {
    if (_period == 'الكل') return true;
    final normalized = _period == 'يوم'
        ? 'يومي'
        : _period == 'أسبوع'
            ? 'أسبوعي'
            : 'شهري';
    return _inLocalPeriod(entry, normalized);
  }

  List<Map<String, dynamic>> get _entries {
    final query = _search.text.trim().toLowerCase();
    final rows = AppState.i.transactions.where((entry) {
      if (_focus != null) return '${entry['id'] ?? ''}' == _focus;
      final type = '${entry['type'] ?? ''}';
      final typeOk = _kind == 'الكل' ||
          (_kind == 'المستحقات' && type == 'charge') ||
          (_kind == 'التسديدات' && type == 'income');
      final searchable =
          '${_operationCustomer(entry)} ${entry['username'] ?? ''} ${entry['phone'] ?? ''} ${entry['description'] ?? ''} ${entry['category'] ?? ''} ${entry['amount'] ?? ''}'
              .toLowerCase();
      return typeOk &&
          _periodMatches(entry) &&
          (query.isEmpty || searchable.contains(query));
    }).toList();
    rows.sort((a, b) => (_localTransactionDate(b) ?? DateTime(0))
        .compareTo(_localTransactionDate(a) ?? DateTime(0)));
    return rows;
  }

  Map<String, List<Map<String, dynamic>>> get _groupedEntries {
    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final entry in _entries) {
      final date = _localTransactionDate(entry);
      final key = date == null
          ? 'تاريخ غير محدد'
          : DateFormat('yyyy/MM/dd', 'en').format(date);
      grouped.putIfAbsent(key, () => []).add(entry);
    }
    return grouped;
  }

  String _operationTitle(Map<String, dynamic> entry) {
    final type = '${entry['type'] ?? ''}'.toLowerCase();
    final description = '${entry['description'] ?? entry['note'] ?? ''}'.trim();
    if (type == 'expense')
      return description.isEmpty
          ? '${entry['category'] ?? 'مصروف'}'
          : description;
    if (type == 'income') {
      if (description.contains('تفعيل') || description.contains('تجديد')) {
        return description;
      }
      return 'دفعة';
    }
    if (type == 'charge') {
      if (description.contains('تفعيل') ||
          description.contains('تجديد') ||
          description.toLowerCase().contains('renew')) {
        return description;
      }
      return 'إضافة دين';
    }
    if (type == 'activation_paid') return 'تفعيل واصل';
    if (type == 'activation_debt') return 'إضافة دين';
    return '${entry['category'] ?? (description.isEmpty ? 'عملية' : description)}';
  }

  String _operationCustomer(Map<String, dynamic> entry) {
    final direct =
        '${entry['customerName'] ?? entry['subscriberName'] ?? ''}'.trim();
    if (direct.isNotEmpty) return direct;
    final id = '${entry['customerId'] ?? ''}';
    for (final customer in AppState.i.customers) {
      if ('${customer['id'] ?? ''}' == id) {
        return '${customer['name'] ?? customer['firstname'] ?? 'مشترك'}';
      }
    }
    return '';
  }

  /// التسديد فقط يُحذف بالسحب (بعد تأكيد صريح). الحذف عبر deleteOperation: علامة حذف معتمد
  /// تنتقل بالمزامنة ونسخة بأرشيف داخلي، والدين يُحسب من السجل فيرجع تلقائياً.
  Widget _deletableCard(Map<String, dynamic> entry) {
    final card = _operationCard(entry);
    final id = '${entry['id'] ?? ''}'.trim();
    if ('${entry['type'] ?? ''}' != 'income' || id.isEmpty) return card;
    return Dismissible(
      key: ValueKey('op-$id'),
      direction: DismissDirection.endToStart,
      confirmDismiss: (_) => _confirmDeletePayment(entry),
      background: const SizedBox.shrink(),
      secondaryBackground: Container(
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.symmetric(horizontal: 22),
        margin: const EdgeInsets.fromLTRB(10, 2, 10, 7),
        decoration: BoxDecoration(
            color: SemanticColors.of(context).bad,
            borderRadius: BorderRadius.circular(18)),
        child: const Icon(Icons.delete_outline_rounded, color: Colors.white),
      ),
      child: card,
    );
  }

  Future<bool> _confirmDeletePayment(Map<String, dynamic> entry) async {
    final amount = _localMoney(_localAmount(entry['amount']));
    final date = _localTransactionDate(entry);
    final when = date == null ? '' : DateFormat('yyyy/MM/dd  a hh:mm', 'en').format(date);
    final who = _operationCustomer(entry);
    final ok = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: const Text('حذف هذا التسديد؟'),
            content: Text(
                '${who.isEmpty ? '' : '$who\n'}$amount · $when\n\nسيرجع دين المشترك بمقدار $amount ويُنقص من المقبوض. تُحفظ نسخة بأرشيف داخلي وتنتقل علامة الحذف بالمزامنة.'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(c, false),
                  child: const Text('إلغاء')),
              FilledButton(
                  style: FilledButton.styleFrom(
                      backgroundColor: SemanticColors.of(context).bad),
                  onPressed: () => Navigator.pop(c, true),
                  child: const Text('حذف')),
            ],
          ),
        ) ??
        false;
    if (!ok) return false;
    final n = await AppState.i
        .deleteOperation(portal: false, id: '${entry['id']}');
    if (!mounted) return false;
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(n == 0 ? 'ما انلگت الحركة' : 'انحذف التسديد')));
    return false; // القائمة تُعاد من البيانات
  }

  Widget _operationCard(Map<String, dynamic> entry) {
    final type = '${entry['type'] ?? ''}'.toLowerCase();
    final color = type == 'expense'
        ? const Color(0xFFD85A58)
        : type == 'income' || type == 'activation_paid'
            ? const Color(0xFF39A675)
            : const Color(0xFFE4A13A);
    final icon = type == 'expense'
        ? Icons.trending_down_rounded
        : type == 'income' || type == 'activation_paid'
            ? Icons.payments_outlined
            : Icons.add_card_outlined;
    final amount = _localAmount(entry['amount']);
    final customer = _operationCustomer(entry);
    final date = _localTransactionDate(entry);
    final time = date == null
        ? ''
        : DateFormat('yyyy/MM/dd  a hh:mm', 'en').format(date);
    return Card(
      margin: const EdgeInsets.fromLTRB(10, 2, 10, 7),
      color: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
              decoration: BoxDecoration(
                color: color.withOpacity(.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text('${_localMoney(amount)}',
                  maxLines: 1,
                  style: TextStyle(
                      color: color, fontSize: 12, fontWeight: FontWeight.w800)),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(customer.isEmpty ? _operationTitle(entry) : customer,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: const TextStyle(
                          fontSize: 13, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 3),
                  Text(_operationTitle(entry),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: TextStyle(
                          fontSize: 11,
                          color:
                              Theme.of(context).colorScheme.onSurfaceVariant)),
                  if (time.isNotEmpty)
                    Text(time,
                        maxLines: 1,
                        style: const TextStyle(
                            fontSize: 10, color: Colors.black38)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            CircleAvatar(
              radius: 17,
              backgroundColor: color.withOpacity(.11),
              child: Icon(icon, size: 17, color: color),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('سجل العمليات'), centerTitle: true),
      body: Column(children: [
        Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: TextField(
                controller: _search,
                textAlign: TextAlign.right,
                decoration: InputDecoration(
                    hintText: 'ابحث في سجل العمليات...',
                    prefixIcon: const Icon(Icons.search),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(18))))),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: ['الكل', 'يوم', 'أسبوع', 'شهر']
                .map((period) => Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: ChoiceChip(
                        label: Text(period),
                        selected: _period == period,
                        onSelected: (_) => setState(() => _period = period),
                      ),
                    ))
                .toList(),
          ),
        ),
        Padding(
            padding: const EdgeInsets.all(8),
            child: Chip(
                avatar: const Icon(Icons.analytics_outlined, size: 18),
                label: Text('إجمالي العمليات: ${_entries.length}'))),
        const Divider(height: 1),
        Expanded(
            child: _entries.isEmpty
                ? const Center(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.history_rounded,
                        size: 62, color: Colors.black26),
                    SizedBox(height: 10),
                    Text('ماكو عمليات مسجلة',
                        style: TextStyle(color: Colors.grey, fontSize: 17))
                  ]))
                : ListView(
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                    children: [
                      if (_focus != null)
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: TextButton.icon(
                            onPressed: () => setState(() => _focus = null),
                            icon: const Icon(Icons.list_alt_rounded, size: 18),
                            label: const Text('عرض كل العمليات'),
                          ),
                        ),
                      for (final group in _groupedEntries.entries)
                        Card(
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(17)),
                          child: ExpansionTile(
                            initiallyExpanded: true,
                            tilePadding:
                                const EdgeInsets.symmetric(horizontal: 14),
                            childrenPadding:
                                const EdgeInsets.fromLTRB(5, 0, 5, 5),
                            title: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text('${group.value.length} عملية',
                                    style: TextStyle(
                                        color: Theme.of(context).colorScheme.primary,
                                        fontWeight: FontWeight.w700)),
                                const SizedBox(width: 7),
                                Text(group.key),
                              ],
                            ),
                            children: group.value.map(_deletableCard).toList(),
                          ),
                        ),
                    ],
                  )),
      ]),
      bottomNavigationBar: SafeArea(
          child: Container(
              decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                  border: Border(
                      top: BorderSide(
                          color: Theme.of(context).colorScheme.outlineVariant))),
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    for (final kind in ['المستحقات', 'التسديدات', 'الكل'])
                      _operationTab(kind)
                  ]))),
    );
  }

  Widget _operationTab(String kind) => InkWell(
      onTap: () => setState(() => _kind = kind),
      child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(
                kind == 'المستحقات'
                    ? Icons.account_balance_wallet_outlined
                    : kind == 'التسديدات'
                        ? Icons.payments_outlined
                        : Icons.all_inclusive,
                color: _kind == kind
                    ? Theme.of(context).colorScheme.primary
                    : Theme.of(context).colorScheme.onSurfaceVariant),
            const SizedBox(height: 4),
            Text(kind,
                style: TextStyle(
                    color: _kind == kind
                        ? Theme.of(context).colorScheme.primary
                        : Theme.of(context).colorScheme.onSurfaceVariant,
                    fontWeight:
                        _kind == kind ? FontWeight.w800 : FontWeight.w500,
                    fontSize: 12))
          ])));
}

/// مقارنة آخر 6 أشهر: الإيرادات مقابل المصروفات
class _MonthsComparison extends StatelessWidget {
  const _MonthsComparison();
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final now = DateTime.now();
    final rows = <({String label, double income, double cost})>[];
    for (var i = 5; i >= 0; i--) {
      final d = DateTime(now.year, now.month - i, 1);
      final key = '${d.year}-${d.month.toString().padLeft(2, '0')}';
      final m = AppState.i.monthSummary(key);
      rows.add((
        label: '${d.month}',
        income: (m['collected'] as num).toDouble(),
        cost: (m['expenses'] as num).toDouble() +
            (m['activationCosts'] as num).toDouble(),
      ));
    }
    final top = rows.fold<double>(
        1, (a, r) => [a, r.income, r.cost].reduce((x, y) => x > y ? x : y));
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: cs.outlineVariant)),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('مقارنة آخر 6 أشهر',
              textAlign: TextAlign.right,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            const Text('التكاليف', style: TextStyle(fontSize: 11)),
            const SizedBox(width: 4),
            CircleAvatar(radius: 5, backgroundColor: SemanticColors.of(context).bad),
            const SizedBox(width: 12),
            const Text('الإيرادات', style: TextStyle(fontSize: 11)),
            const SizedBox(width: 4),
            CircleAvatar(radius: 5, backgroundColor: SemanticColors.of(context).ok),
          ]),
          const SizedBox(height: 10),
          SizedBox(
            height: 150,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final r in rows)
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        Text(
                            r.income > 0
                                ? NumberFormat.compact(locale: 'en')
                                    .format(r.income)
                                : '',
                            style: TextStyle(
                                fontSize: 9, color: SemanticColors.of(context).ok)),
                        const SizedBox(height: 2),
                        Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Container(
                                  width: 12,
                                  height: 100 * r.income / top,
                                  decoration: BoxDecoration(
                                      color: SemanticColors.of(context).ok,
                                      borderRadius: BorderRadius.circular(4))),
                              const SizedBox(width: 3),
                              Container(
                                  width: 12,
                                  height: 100 * r.cost / top,
                                  decoration: BoxDecoration(
                                      color: SemanticColors.of(context).bad,
                                      borderRadius: BorderRadius.circular(4))),
                            ]),
                        const SizedBox(height: 6),
                        Text('شهر ${r.label}',
                            style: TextStyle(
                                fontSize: 11, color: cs.onSurfaceVariant)),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ]),
      ),
    );
  }
}

class ProfitStatsScreen extends StatefulWidget {
  const ProfitStatsScreen({super.key});
  @override
  State<ProfitStatsScreen> createState() => _ProfitStatsScreenState();
}

class _ProfitStatsScreenState extends State<ProfitStatsScreen> {
  String _period = 'يومي';
  bool _showHelp = true;
  @override
  void initState() {
    super.initState();
    AppState.i.addListener(_refresh);
  }

  @override
  void dispose() {
    AppState.i.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final state = AppState.i;
    // كل الأرقام من المحرك الموحّد وبتوقيت بغداد (انظر تعريفات finance_engine.dart).
    final fin = state.finance.summarize(_finRangeOfPeriod(_period));
    final income = fin.collected;
    final costs = fin.recognizedCosts;
    final plans = <String, List<Map<String, dynamic>>>{};
    for (final subscription in state.subs) {
      final bundle = subscription['bundle'];
      final name = bundle is Map
          ? '${bundle['displayValue'] ?? bundle['name'] ?? 'غير محدد'}'
          : '${bundle ?? 'غير محدد'}';
      (plans[name] ??= []).add(subscription);
    }
    final priceMap = state.settings['prices'] is Map
        ? Map<String, dynamic>.from(state.settings['prices'] as Map)
        : <String, dynamic>{};
    final planNames = {...plans.keys, ...priceMap.keys}.toList()..sort();
    return Scaffold(
      appBar: AppBar(
          title: const Text('الأرباح'),
          centerTitle: true,
          actions: [
            IconButton(
                tooltip: 'الإعدادات',
                onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => Scaffold(
                            appBar: AppBar(
                                title: const Text('الإعدادات'),
                                centerTitle: true),
                            body: SettingsScreen(
                                onLocalLogout:
                                    LocalAuthService.instance.signOut)))),
                icon: const Icon(Icons.settings)),
            IconButton(
                tooltip: 'تحديث',
                onPressed: _refresh,
                icon: const Icon(Icons.refresh))
          ]),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 120), children: [
        if (_showHelp)
          Card(
              elevation: 0,
              color: const Color(0x26FFB300),
              child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(children: [
                          Icon(Icons.info_outline, color: SemanticColors.of(context).warn),
                          const SizedBox(width: 8),
                          const Expanded(
                              child: Text('شلون تستخدم هذه الصفحة؟',
                                  textAlign: TextAlign.right,
                                  style:
                                      TextStyle(fontWeight: FontWeight.bold))),
                          IconButton(
                              onPressed: () =>
                                  setState(() => _showHelp = false),
                              icon: const Icon(Icons.close))
                        ]),
                        const Text(
                            '• اختر الفترة الزمنية لعرض الإحصائيات (توقيت بغداد).\n• الإيرادات = المقبوض الفعلي: تسديد + تجديد نقدي (من المخزنين).\n• تكلفة استهلاك البوابة تُحتسب من التفعيلات المسجلة بسعر العملية.\n• الربح المحاسبي يخصم مصاريف التشغيل والاستهلاك المسجّل.\n• التدفق النقدي يخصم مصاريف التشغيل وتعبئة رصيد البوابة.\n• اضغط أي مبلغ لترى الحركات التي تكوّنه.\n• أسعار الاشتراكات تُقرأ من إعدادات التطبيق.',
                            textAlign: TextAlign.right)
                      ]))),
        const SizedBox(height: 10),
        Card(
            child: Padding(
                padding: const EdgeInsets.all(12),
                child: _periodPills(
                    value: _period,
                    onChanged: (value) => setState(() => _period = value),
                    selectedColor: const Color(0x66FFB300)))),
        Card(
            elevation: 4,
            child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(children: [
                  Row(children: [
                    Expanded(
                        child: FinanceTap(
                            title: 'المصاريف وتكاليف استهلاك البوابة',
                            period: _finPeriodOf(_period),
                            kinds: const {FinKind.expense, FinKind.activationCost},
                            child: _profitMetric('التكاليف', costs,
                                SemanticColors.of(context).bad, Icons.trending_down))),
                    const SizedBox(width: 10),
                    Expanded(
                        child: FinanceTap(
                            title: 'المقبوضات',
                            period: _finPeriodOf(_period),
                            kinds: finIncomeKinds,
                            child: _profitMetric('الإيرادات (المقبوض)', income,
                                SemanticColors.of(context).ok, Icons.trending_up)))
                  ]),
                  const SizedBox(height: 12),
                  _profitMetric(
                      'صافي الربح المحاسبي (استحقاق)',
                      fin.netProfitAccrual,
                      SemanticColors.of(context).warn,
                      Icons.account_balance_wallet_outlined,
                      wide: true),
                  const SizedBox(height: 10),
                  _profitLine('صافي التدفق النقدي', fin.netCashFlow),
                  FinanceTap(
                    title: 'تعبئة رصيد البوابة',
                    period: _finPeriodOf(_period),
                    kinds: const {FinKind.portalFunding},
                    child: _profitLine('تعبئة رصيد البوابة', fin.portalFunding),
                  ),
                  _profitLine('تكلفة الاستهلاك المسجّلة', fin.activationCosts),
                  _profitLine('منه: تسديد ديون سابقة (ليس إيراداً جديداً)', fin.priorDebtCollected),
                  if (fin.archivedDebtCount > 0)
                    _profitLine('تسديد ديون دورات مؤرشفة (${fin.archivedDebtCount}) — منفصل عن المقبوضات',
                        fin.archivedDebtCollected),
                  if (fin.unclassifiedCount > 0)
                    _profitLine('مدفوعات غير قابلة للتصنيف (${fin.unclassifiedCount})',
                        fin.unclassifiedPayments),
                  if (fin.unpairedCount > 0)
                    _profitLine('تفعيل بدين بلا دين مقترن (${fin.unpairedCount}) غير داخل بالربح',
                        fin.unpairedDebtActivation),
                  _profitLine('راجع الشركة المستلم فعلاً', fin.rebateReceived),
                  if (_period == 'شهري')
                    _profitLine('راجع الشركة المتوقع (غير داخل بالمقبوض)',
                        state.rebateExpectedFor(BaghdadTime.monthKey(BaghdadTime.nowWall()))),
                ]))),
        const SizedBox(height: 18),
        const _MonthsComparison(),
        const SizedBox(height: 24),
        const Text('تفاصيل الأرباح حسب نوع الاشتراك',
            textAlign: TextAlign.right,
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const SizedBox(height: 10),
        if (planNames.isEmpty)
          const Padding(
              padding: EdgeInsets.all(24),
              child: Text('ماكو اشتراكات أو أسعار محفوظة لعرضها',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey)))
        else
          ...planNames.map((name) =>
              _planCard(name, plans[name] ?? const [], priceMap[name], state)),
        if (planNames.isNotEmpty)
          const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                  'المصروفات تظهر في الإجمالي؛ لا تُوزّع على الباقات لعدم وجود تصنيف لها حسب نوع الاشتراك.',
                  textAlign: TextAlign.right,
                  style: TextStyle(fontSize: 12, color: Colors.grey))),
      ]),
      bottomNavigationBar: SafeArea(
          child: Container(
              decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                  border: Border(
                      top: BorderSide(
                          color: Theme.of(context).colorScheme.outlineVariant))),
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: _periodPills(
                  value: _period,
                  onChanged: (value) => setState(() => _period = value),
                  selectedColor: const Color(0x66FFB300)))),
    );
  }

  Widget _profitLine(String label, double v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          Expanded(child: Text(label, style: const TextStyle(fontSize: 12.5))),
          Text(_localMoney(v),
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
        ]),
      );

  Widget _profitMetric(String title, double amount, Color color, IconData icon,
          {bool wide = false}) =>
      Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
              color: color.withOpacity(.09),
              border: Border.all(color: color.withOpacity(.35), width: 1.5),
              borderRadius: BorderRadius.circular(18)),
          child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(title,
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: Text(_localMoney(amount),
                          maxLines: 1,
                          style: TextStyle(
                              color: color,
                              fontSize: wide ? 20 : 17,
                              fontWeight: FontWeight.w800)),
                    )
                  ]),
            ),
            const SizedBox(width: 10),
            Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                    color: color.withOpacity(.13),
                    borderRadius: BorderRadius.circular(12)),
                child: Icon(icon, color: color))
          ]));
  Widget _planCard(String name, List<Map<String, dynamic>> subscriptions,
      Object? configuredPrice, AppState state) {
    final ids = <String>{};
    for (final subscription in subscriptions) {
      final legacy = subscription['_legacy'];
      if (legacy is Map && '${legacy['id'] ?? ''}'.isNotEmpty)
        ids.add('${legacy['id']}');
    }
    final collected = state.transactions
        .where((item) =>
            item['type'] == 'income' &&
            ids.contains('${item['customerId'] ?? ''}') &&
            _inLocalPeriod(item, _period))
        .fold<double>(0, (sum, item) => sum + _localAmount(item['amount']));
    final price = _localAmount(configuredPrice);
    return Card(
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(
                color: Theme.of(context).colorScheme.outlineVariant,
                width: 1.5)),
        margin: const EdgeInsets.symmetric(vertical: 7),
        child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(children: [
                    Chip(
                        avatar: const Icon(Icons.people, size: 17),
                        label: Text('${subscriptions.length} مشترك')),
                    const Spacer(),
                    Text(name,
                        style: const TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 17)),
                    const SizedBox(width: 9),
                    Icon(Icons.wifi, color: Theme.of(context).colorScheme.primary)
                  ]),
                  _profitPlanLine('مجمل الإيرادات', _localMoney(collected),
                      SemanticColors.of(context).ok),
                  _profitPlanLine(
                      'السعر المحدد',
                      price > 0 ? _localMoney(price) : 'غير محدد',
                      Theme.of(context).colorScheme.primary),
                  _profitPlanLine('التكاليف / صافي الربح',
                      'تعرض ضمن الإجمالي أعلاه', SemanticColors.of(context).warn)
                ])));
  }

  Widget _profitPlanLine(String label, String value, Color color) => Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.onSurface.withOpacity(.05),
          border: Border.all(color: color.withOpacity(.5)),
          borderRadius: BorderRadius.circular(10)),
      child: Row(children: [
        Text(value,
            style: TextStyle(color: color, fontWeight: FontWeight.bold)),
        const Spacer(),
        Text(label, style: const TextStyle(fontWeight: FontWeight.w600))
      ]));
}

String _whatsappNumber(String value) {
  var digits = value.replaceAll(RegExp(r'\D'), '');
  if (digits.startsWith('0')) digits = '964${digits.substring(1)}';
  if (digits.length == 10 && digits.startsWith('7')) digits = '964$digits';
  return digits;
}

String _messageDate(Object? value) {
  final date = DateTime.tryParse('$value');
  return date == null ? '—' : DateFormat('yyyy/MM/dd').format(date.toLocal());
}

int _whatsAppRemainingToday() {
  final value = AppState.i.settings['whatsappLog'];
  if (value is! List) return 100;
  final now = DateTime.now();
  final sentToday = value.whereType<Map>().where((row) {
    final sentAt = DateTime.tryParse('${row['sentAt'] ?? ''}')?.toLocal();
    return sentAt != null &&
        sentAt.year == now.year &&
        sentAt.month == now.month &&
        sentAt.day == now.day;
  }).length;
  return (100 - sentToday).clamp(0, 100);
}

List<Map<String, dynamic>> _whatsappRecipients() {
  final state = AppState.i;
  final rows = <Map<String, dynamic>>[];
  for (final item in state.subs) {
    final customer = item['customer'] is Map
        ? Map<String, dynamic>.from(item['customer'] as Map)
        : <String, dynamic>{};
    final legacy = item['_legacy'] is Map
        ? Map<String, dynamic>.from(item['_legacy'] as Map)
        : <String, dynamic>{};
    final now = BaghdadTime.nowWall();
    final end = BaghdadTime.parse(item['expires']);
    final days = end == null ? null : BaghdadTime.startOfDay(end)
        .difference(BaghdadTime.startOfDay(now)).inDays;
    final expired = item['status'] == 'Expired' || (end != null && !end.isAfter(now));
    final id =
        '${item['self'] is Map ? (item['self'] as Map)['id'] ?? item['username'] : item['username']}';
    rows.add({
      'id': id,
      'name':
          '${customer['displayValue'] ?? legacy['name'] ?? item['username'] ?? 'مشترك'}',
      'phone':
          '${item['localPhone'] ?? legacy['phone'] ?? legacy['line'] ?? customer['phone'] ?? customer['phoneNumber'] ?? customer['mobile'] ?? customer['mobileNumber'] ?? item['phone'] ?? item['phoneNumber'] ?? ''}',
      'startDate': (DateTime.tryParse('${item['expires'] ?? ''}') != null
              ? Subscriber.periodStart(
                  DateTime.parse('${item['expires']}').toLocal())
              : null)
          ?.toIso8601String() ??
          '${item['startedAt'] ?? legacy['activationDate'] ?? ''}',
      'endDate': '${item['expires'] ?? legacy['renewalDate'] ?? ''}',
      'username': '${item['username'] ?? ''}',
      'days': days,
      'amount': item['localPrice'] ?? legacy['price'] ?? 0,
      'subscriptionAmount': item['localPrice'] ?? legacy['price'] ?? 0,
      'remaining': days,
      'debt': state.debtFor(id, username: '${item['username'] ?? ''}'),
      'status': expired
          ? 'منتهية'
          : end == null ? 'غير معروف' : days != null && days >= 0 && days <= 3
              ? 'قريبة'
              : 'فعالة',
      'manual': false
    });
  }
  for (final customer in state.unmatchedCustomers) {
    final end = DateTime.tryParse(
        '${customer['renewalDate'] ?? customer['expiryDate'] ?? ''}');
    final days = end == null
        ? null
        : DateTime(end.year, end.month, end.day)
            .difference(DateTime(
                DateTime.now().year, DateTime.now().month, DateTime.now().day))
            .inDays;
    final id = '${customer['id'] ?? customer['username'] ?? ''}';
    rows.add({
      'id': 'local:$id',
      'name': '${customer['name'] ?? customer['firstname'] ?? 'مشترك'}',
      'phone': '${customer['phone'] ?? customer['line'] ?? ''}',
      'startDate':
          '${customer['activationDate'] ?? customer['startDate'] ?? ''}',
      'endDate': '${customer['renewalDate'] ?? customer['expiryDate'] ?? ''}',
      'username': '${customer['username'] ?? customer['user'] ?? ''}',
      'days': days,
      'amount': customer['price'] ?? 0,
      'subscriptionAmount': customer['price'] ?? 0,
      'remaining': days,
      'debt': state.debtForCustomer(customer),
      'status': state.debtForCustomer(customer) > 0
          ? 'مديون'
          : days != null && days < 0
              ? 'منتهية'
              : days != null && days <= 3
                  ? 'قريبة'
                  : 'فعالة',
      'manual': true
    });
  }
  return rows;
}

class WhatsAppSectionScreen extends StatefulWidget {
  const WhatsAppSectionScreen({super.key});
  @override
  State<WhatsAppSectionScreen> createState() => _WhatsAppSectionScreenState();
}

class _WhatsAppSectionScreenState extends State<WhatsAppSectionScreen> {
  @override
  void initState() {
    super.initState();
    AppState.i.addListener(_refresh);
  }

  @override
  void dispose() {
    AppState.i.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Future<void> _toggle(String key, bool value) =>
      AppState.i.setSetting(key, value);
  List<Map<String, dynamic>> get _queue {
    final value = AppState.i.settings['whatsappQueue'];
    return value is List
        ? value
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList()
            .reversed
            .toList()
        : <Map<String, dynamic>>[];
  }

  @override
  Widget build(BuildContext context) {
    final settings = AppState.i.settings;
    return Scaffold(
        appBar: AppBar(
            title: const Text('قسم الواتساب'),
            centerTitle: true,
            actions: [
              IconButton(
                  tooltip: 'السجل',
                  onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const WhatsAppLogScreen())),
                  icon: const Icon(Icons.history))
            ]),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          Card(
              elevation: 2,
              child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(children: [
                    Row(children: [
                      const CircleAvatar(
                          child: Icon(Icons.desktop_windows_outlined)),
                      const SizedBox(width: 12),
                      const Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                            Text('الحاسبة مطفأة',
                                style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color: Color(0xFF687C85))),
                            Text('آخر ظهور للحاسبة: — — الرسائل تنتظر فتحها',
                                textAlign: TextAlign.right,
                                style:
                                    TextStyle(fontSize: 12, color: Colors.grey))
                          ])),
                      const Icon(Icons.circle,
                          color: Color(0xFF69848C), size: 13)
                    ]),
                    const SizedBox(height: 14),
                    _whatsSwitch(
                        'إشعارات الأحداث عبر الحاسبة',
                        'تجديد/تفعيل/إضافة دين/تسديد: ترسل من الحاسبة بعد فتحها.',
                        'whatsappComputerEventsEnabled',
                        settings['whatsappComputerEventsEnabled'] == true),
                    _whatsSwitch(
                        'التذكير التلقائي عبر الحاسبة',
                        'تذكير المشترك قبل الانتهاء؛ يحتاج الحاسبة المتصلة للعمل.',
                        'whatsappAutomaticRemindersEnabled',
                        settings['whatsappAutomaticRemindersEnabled'] == true),
                    const Divider(),
                    Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                      Chip(
                          label: Text('${_queue.length} بانتظار الحاسبة'),
                          backgroundColor: const Color(0xFFFFE8BC)),
                      const SizedBox(width: 8),
                      const Chip(
                          label: Text('0 فشل'),
                          backgroundColor: Color(0xFFFFE2E2))
                    ])
                  ]))),
          const SizedBox(height: 14),
          Card(
              child: ListTile(
                  onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const WhatsAppQueueScreen())),
                  leading: const CircleAvatar(child: Icon(Icons.access_time)),
                  title: const Text('الرسائل المجدولة',
                      textAlign: TextAlign.right),
                  subtitle: Text(
                      _queue.isEmpty
                          ? 'ماكو بانتظار الإرسال — اضغط للعرض'
                          : 'عدد الرسائل بانتظار الإرسال: ${_queue.length}',
                      textAlign: TextAlign.right),
                  trailing: const Icon(Icons.keyboard_arrow_up))),
          const SizedBox(height: 14),
          Card(
              child: ListTile(
                  onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const WhatsAppComposeScreen())),
                  contentPadding: const EdgeInsets.all(18),
                  leading: const CircleAvatar(
                      backgroundColor: Color(0xFFE3F0E5),
                      child: Icon(Icons.campaign_outlined,
                          color: Color(0xFF56A267))),
                  title: const Text('إرسال إشعار جماعي',
                      textAlign: TextAlign.right,
                      style: TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: const Text(
                      'رسائل واتساب لمجموعة مشتركين — تُفتح للمراجعة والإرسال يدوياً',
                      textAlign: TextAlign.right),
                  trailing: const Icon(Icons.chevron_left))),
          const SizedBox(height: 12),
          const Padding(
              padding: EdgeInsets.all(8),
              child: Text(
                  'ملاحظة: ماكو اتصال مبرمج بالحاسبة في هذا الإصدار؛ تبقى خيارات الحاسبة محفوظة محلياً، ويحتاج إرسال الرسائل إلى فتح واتساب وموافقتك على الإرسال.',
                  textAlign: TextAlign.right,
                  style: TextStyle(fontSize: 12, color: Colors.grey))),
        ]));
  }

  Widget _whatsSwitch(String title, String subtitle, String key, bool value) =>
      Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            Switch(value: value, onChanged: (next) => _toggle(key, next)),
            const SizedBox(width: 8),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                  Text(title,
                      textAlign: TextAlign.right,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text(subtitle,
                      textAlign: TextAlign.right,
                      style: const TextStyle(fontSize: 12, color: Colors.grey))
                ]))
          ]));
}

/// نص الرسالة الجماعية لمشترك: من قالب الإعدادات ([key]) أو من النص اليدوي.
String _renderBulk(String? key, String raw, Map<String, dynamic> item) {
  final daysValue = item['days'];
  final days = daysValue is num ? daysValue.toInt() : 0;
  final expired = item['status'] == 'منتهية' || (daysValue is num && days < 0);
  final remaining = daysValue == null
      ? '—'
      : expired
          ? 'منتهي'
          : '$days يوم';
  if (key != null) {
    return MessageTemplates.render(
      key,
      name: '${item['name'] ?? ''}',
      phone: '${item['phone'] ?? ''}',
      startDate: _messageDate(item['startDate']),
      endDate: _messageDate(item['endDate']),
      remaining: remaining,
      days: days,
      debt: _localAmount(item['debt']),
      amount: _localAmount(item['amount']),
      subscriptionAmount: _localAmount(item['subscriptionAmount']),
    );
  }
  return MessageTemplates.applyOffice(raw)
      .replaceAll('{name}', '${item['name'] ?? ''}')
      .replaceAll('{phone}', '${item['phone'] ?? ''}')
      .replaceAll('{startDate}', _messageDate(item['startDate']))
      .replaceAll('{endDate}', _messageDate(item['endDate']))
      .replaceAll('{days}', '${item['days'] ?? '—'}')
      .replaceAll('{debt}', _localMoney(_localAmount(item['debt'])))
      .replaceAll('{amount}', _localMoney(_localAmount(item['amount'])))
      .replaceAll('{subscriptionAmount}',
          _localMoney(_localAmount(item['subscriptionAmount'])))
      .replaceAll('{remaining}', remaining);
}

/// بطاقة مشترك في قائمة الإشعار الجماعي
Widget _bulkCard(BuildContext context, Map<String, dynamic> item,
    bool selected, VoidCallback onTap) {
  final reminder = ReminderLog.label('${item['id']}');
  final cs = Theme.of(context).colorScheme;
  final days = item['days'];
  final expired = item['status'] == 'منتهية';
  final nearEnd = item['status'] == 'قريبة';
  final badgeColor = expired
      ? SemanticColors.of(context).bad
      : nearEnd
          ? SemanticColors.of(context).warn
          : SemanticColors.of(context).ok;
  final debt = _localAmount(item['debt']);
  const debtColor = Color(0xFF6C6CF0);
  Widget badge(String text, Color c) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
            color: c.withOpacity(.13), borderRadius: BorderRadius.circular(20)),
        child: Text(text,
            style: TextStyle(
                color: c, fontSize: 12, fontWeight: FontWeight.w800)),
      );
  return Card(
    margin: EdgeInsets.zero,
    elevation: 0,
    color: cs.surface,
    shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
            color: selected ? SemanticColors.of(context).ok : cs.outlineVariant,
            width: selected ? 1.6 : 1)),
    child: InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        child: Row(
          textDirection: ui.TextDirection.rtl,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Checkbox(
              value: selected,
              onChanged: (_) => onTap(),
              visualDensity: VisualDensity.compact,
              activeColor: SemanticColors.of(context).ok,
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${item['name']}',
                      textDirection: ui.TextDirection.rtl,
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  Row(
                    textDirection: ui.TextDirection.rtl,
                    children: [
                      Icon(Icons.phone, size: 15, color: cs.onSurfaceVariant),
                      const SizedBox(width: 6),
                      Text(
                          '${item['phone']}'.trim().isEmpty
                              ? 'ماكو رقم محفوظ'
                              : '${item['phone']}',
                          style: TextStyle(
                              fontSize: 13, color: cs.onSurfaceVariant)),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(reminder,
                      style: TextStyle(
                          fontSize: 11.5,
                          color: reminder == 'لم يُذكَّر بعد'
                              ? SemanticColors.of(context).warn
                              : cs.onSurfaceVariant)),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                badge(
                    expired
                        ? 'منتهي'
                        : days == null
                            ? '—'
                            : '$days يوم',
                    badgeColor),
                if (debt > 0) ...[
                  const SizedBox(height: 6),
                  badge('دين ${_localMoney(debt)}', debtColor),
                ],
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

/// ملخص اليوم للرئيسية. المقبوض من المحرك الموحّد (مقبوضات فعلية اليوم بتوقيت بغداد).
({int soon, int expiredDebt, double collected, double debt}) homeBriefing() {
  final collected = AppState.i.finance.summarize(FinRange.today()).collected;
  return (
    soon: reminderSectionItems('soon1').length,
    expiredDebt: reminderSectionItems('expiredDebt').length,
    collected: collected,
    debt: AppState.i.totalDebt,
  );
}

/// مقبوض آخر [days] يوم (آخر عنصر = اليوم) بتوقيت بغداد
List<double> revenueByDay(int days) => AppState.i.finance.collectedByDay(days);

/// مقبوض دورة الحساب الحالية ومثله من الدورة السابقة حتى نفس اليوم منها (بتوقيت بغداد)
({double current, double last}) monthRevenue() {
  final e = AppState.i.finance;
  final now = BaghdadTime.nowWall();
  final cyc = FinRange.cycle();
  final cur = e.summarize(cyc).collected;
  // الدورة السابقة حتى نفس عدد الأيام المنقضية من الدورة الحالية
  final elapsed = FinRange.startsAtOrigin(cyc)
      ? 0
      : BaghdadTime.startOfDay(now).difference(cyc.from).inDays + 1;
  final all = FinRange.allCycles();
  double last = 0;
  if (all.length > 1 && elapsed > 0) {
    final prev = all[all.length - 2];
    var prevEnd = prev.from.add(Duration(days: elapsed));
    if (prevEnd.isAfter(prev.to)) prevEnd = prev.to;
    last = e.summarize(FinRange(prev.from, prevEnd)).collected;
  }
  return (current: cur, last: last);
}

/// الفئة (تبويب) التي تُعرض فيها كل قسم تذكير
String reminderSectionSegment(String key) => switch (key) {
      'soon1' || 'soon' => 'قريبة',
      'eligible' => 'الكل',
      'expired' || 'expiredDebt' => 'منتهية',
      _ => 'دين',
    };

/// مشترك أُرسل له تذكير اليوم (يختفي من قوائم الإشعار حتى الغد)
bool _remindedToday(Map<String, dynamic> item) {
  final at = ReminderLog.lastAt('${item['id']}');
  if (at == null) return false;
  final now = DateTime.now();
  return at.year == now.year && at.month == now.month && at.day == now.day;
}

bool _expiryReminderEligible(Map<String, dynamic> item) =>
    item['manual'] != true && ReminderEligibility.expiry(
      expired: item['status'] == 'منتهية', nearEnd: item['status'] == 'قريبة',
    );

bool _debtReminderEligible(Map<String, dynamic> item) =>
    ReminderEligibility.debt(_localAmount(item['debt']));

/// مشتركو كل قسم من أقسام التذكير
List<Map<String, dynamic>> reminderSectionItems(String key) =>
    _whatsappRecipients().where((item) {
      if (_remindedToday(item)) return false;
      final days = item['days'];
      final d = days is num ? days.toInt() : null;
      final debt = _localAmount(item['debt']);
      return switch (key) {
        'soon1' => _expiryReminderEligible(item) && d != null && d <= 1,
        'soon' => _expiryReminderEligible(item),
        'eligible' => _expiryReminderEligible(item) || _debtReminderEligible(item),
        'expired' => false,
        'expiredDebt' => item['status'] == 'منتهية' && debt > 0,
        'debt' => _debtReminderEligible(item),
        _ => false,
      };
    }).toList();

/// أقسام تذكير واتساب: اختر فئة وسيُحدَّد مشتركوها جاهزين للإرسال
class ReminderSectionsScreen extends StatelessWidget {
  const ReminderSectionsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final sections = [
      ('soon', 'قرب انتهاء الاشتراك', 'الاشتراكات السارية القريبة من الانتهاء',
        Icons.hourglass_bottom_rounded, SemanticColors.of(context).warn),
      ('debt', 'تذكير المديونين', 'المبالغ المتبقية فعلاً',
        Icons.credit_card_rounded, cs.primary),
      ('eligible', 'جميع المؤهلين', 'قرب الانتهاء أو دين متبقٍ',
        Icons.notifications_active_outlined, cs.primary),
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('تذكير واتساب'), centerTitle: true),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        for (final section in sections)
          Builder(builder: (context) {
            final count = reminderSectionItems(section.$1).length;
            return Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Card(
                elevation: 0,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                    side: BorderSide(color: cs.outlineVariant)),
                child: ListTile(
                  enabled: count > 0,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  leading: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                        color: section.$5.withOpacity(.14),
                        borderRadius: BorderRadius.circular(16)),
                    child: Text('$count',
                        style: TextStyle(
                            color: section.$5,
                            fontWeight: FontWeight.w900,
                            fontSize: 18)),
                  ),
                  title: Text(section.$2,
                      textAlign: TextAlign.right,
                      style: const TextStyle(
                          fontWeight: FontWeight.w800, fontSize: 16)),
                  subtitle: Text(section.$3,
                      textAlign: TextAlign.right,
                      style: const TextStyle(fontSize: 12)),
                  trailing: Icon(section.$4, color: section.$5, size: 28),
                  onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) =>
                              WhatsAppComposeScreen(preset: section.$1))),
                ),
              ),
            );
          }),
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: BorderSide(color: cs.outlineVariant)),
          child: ListTile(
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            leading: const Icon(Icons.chevron_left_rounded),
            title: const Text('رسالة يدوية أو كل المشتركين',
                textAlign: TextAlign.right,
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
            subtitle: const Text('اكتب رسالتك واختر من تريد',
                textAlign: TextAlign.right, style: TextStyle(fontSize: 12)),
            trailing: Icon(Icons.edit_note_rounded,
                color: SemanticColors.of(context).ok, size: 28),
            onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                    builder: (_) => const WhatsAppComposeScreen())),
          ),
        ),
      ]),
    );
  }
}

class WhatsAppComposeScreen extends StatefulWidget {
  /// يفتح مباشرة على المديونين مع تحديد الكل.
  final bool debtors;

  /// فئة جاهزة من شاشة أقسام التذكير: soon1 / soon / expired / expiredDebt / debt
  final String? preset;
  const WhatsAppComposeScreen({super.key, this.debtors = false, this.preset});
  @override
  State<WhatsAppComposeScreen> createState() => _WhatsAppComposeScreenState();
}

class _WhatsAppComposeScreenState extends State<WhatsAppComposeScreen>
    with WidgetsBindingObserver {
  late final TextEditingController _message;
  List<String> _run = [];
  int _runIdx = 0;
  bool _awaitingReturn = false;
  bool _opening = false;
  Set<String> _selected = {};
  String _segment = 'الكل';
  int _delay = 2;
  final _search = TextEditingController();
  static const _templateKey = 'whatsappGroupMessage';
  String? _phoneStatus;

  Future<void> _loadPhones() async {
    final missing = _whatsappRecipients()
        .where((item) => '${item['phone'] ?? ''}'.trim().isEmpty)
        .length;
    if (missing == 0) return;
    if (mounted) setState(() => _phoneStatus = 'دا يجلب أرقام $missing مشترك من البوابة…');
    try {
      final found = await AppState.i.fetchMissingPhones(onProgress: (done, total) {
        if (mounted) {
          setState(() => _phoneStatus = 'دا يجلب الأرقام من البوابة $done/$total');
        }
      });
      if (mounted) {
        setState(() => _phoneStatus = found > 0 ? 'تم جلب $found رقم من البوابة' : null);
      }
    } catch (_) {
      if (mounted) setState(() => _phoneStatus = null);
    }
  }

  /// القالب المستخدم لكل فئة (اليدوي = نص المستخدم)
  String? get _templateFor => switch (_segment) {
        'يدوي' => null,
        'دين' => MessageTemplates.debtReminder,
        _ => MessageTemplates.expiryReminder,
      };

  @override
  void initState() {
    WidgetsBinding.instance.addObserver(this);
    super.initState();
    _message = TextEditingController(
        text: '${AppState.i.settings[_templateKey] ?? ''}');
    _search.addListener(() {
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadPhones());
    final preset = widget.debtors ? 'debt' : widget.preset;
    if (preset != null) {
      _segment = reminderSectionSegment(preset);
      _selected = reminderSectionItems(preset)
          .map((item) => '${item['id']}')
          .toSet();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _message.dispose();
    _search.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> _itemsFor(String segment) =>
      _whatsappRecipients().where((item) {
        if (segment != 'الكل' && _remindedToday(item)) return false;
        final query = _search.text.trim().toLowerCase();
        final ok = segment == 'الكل' ||
            (segment == 'منتهية' && item['status'] == 'منتهية') ||
            (segment == 'قريبة' && item['status'] == 'قريبة') ||
            (segment == 'دين' && _localAmount(item['debt']) > 0) ||
            (segment == 'يدوي' && item['manual'] == true);
        return ok &&
            (query.isEmpty ||
                '${item['name']} ${item['phone']} ${item['username']}'
                    .toLowerCase()
                    .contains(query));
      }).toList()
        ..sort((a, b) {
          if (segment != 'دين') return 0;
          // الأولوية: من لم يُذكَّر أبداً ثم الأقدم تذكيراً ثم الأكبر ديناً
          final la = ReminderLog.lastAt('${a['id']}');
          final lb = ReminderLog.lastAt('${b['id']}');
          if (la == null && lb != null) return -1;
          if (la != null && lb == null) return 1;
          if (la != null && lb != null && la != lb) return la.compareTo(lb);
          return _localAmount(b['debt']).compareTo(_localAmount(a['debt']));
        });

  Future<void> _choose() async {
    final result = await Navigator.push<WhatsAppRecipientSelection>(
        context,
        MaterialPageRoute(
            builder: (_) => WhatsAppRecipientsScreen(
                initial: _selected,
                segment: _segment == 'يدوي' ? 'الكل' : _segment,
                initialDelay: _delay)));
    if (result != null) {
      setState(() {
        _selected = result.recipients;
        _delay = result.delayMinutes;
      });
    }
  }

  Future<void> _startSend() async {
    final manual = _segment == 'يدوي';
    if (manual && _message.text.trim().isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('اكتب نص الرسالة أولاً')));
      return;
    }
    if (manual) await AppState.i.setSetting(_templateKey, _message.text);
    if (!mounted) return;
    final eligible = _whatsappRecipients()
        .where((item) => _selected.contains('${item['id']}') &&
            (manual || _eligibleReminder(item)))
        .toList();
    if (eligible.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('اختر مستلمين أولاً')));
      return;
    }
    final remaining = _whatsAppRemainingToday();
    if (eligible.length > remaining) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('المتبقي اليوم $remaining رسالة بس')));
      return;
    }
    final missingPhone = eligible
        .where((item) => _whatsappNumber('${item['phone'] ?? ''}').isEmpty)
        .toList();
    if (missingPhone.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              'أضف أرقام الهاتف إلى ${missingPhone.length} مشترك قبل الإرسال')));
      return;
    }
    _run = eligible.map((item) => '${item['id']}').toList();
    _runIdx = 0;
    _awaitingReturn = false;
    setState(() {});
    await _openRun();
  }

  bool _eligibleReminder(Map<String, dynamic> item) => !_remindedToday(item) &&
      switch (_segment) {
        'قريبة' => _expiryReminderEligible(item),
        'دين' || 'منتهية' => _debtReminderEligible(item),
        _ => _expiryReminderEligible(item) || _debtReminderEligible(item),
      };

  Map<String, dynamic>? _runPerson() {
    if (_runIdx >= _run.length) return null;
    final id = _run[_runIdx];
    for (final item in _whatsappRecipients()) {
      if ('${item['id']}' == id) return item;
    }
    return null;
  }

  void _stopRun() {
    _run = [];
    _runIdx = 0;
    _awaitingReturn = false;
    if (mounted) setState(() {});
  }

  /// يفتح المحادثة. يسجَّل التذكير بعد تأكيد المستخدم عند الرجوع.
  Future<void> _openRun() async {
    if (_opening) return;
    _opening = true;
    try {
      while (_runIdx < _run.length) {
        final person = _runPerson();
        final phone =
            person == null ? '' : _whatsappNumber('${person['phone'] ?? ''}');
        if (person == null || phone.isEmpty || (_segment != 'يدوي' && !_eligibleReminder(person))) {
          _runIdx++;
          continue;
        }
        final uri =
            Uri.https('wa.me', '/$phone', {'text': _messageFor(person)});
        final ok = await canLaunchUrl(uri) &&
            await launchUrl(uri, mode: LaunchMode.externalApplication);
        if (ok) {
          _awaitingReturn = true;
          if (mounted) setState(() {});
          return;
        }
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('ما نجح فتح واتساب على هذا الجهاز')));
        }
        _stopRun();
        return;
      }
      if (mounted && _run.isNotEmpty) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('تم تذكير الجميع')));
      }
      _stopRun();
    } finally {
      _opening = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !_awaitingReturn) return;
    _awaitingReturn = false;
    () async {
      final person = _runPerson();
      if (person != null && mounted) {
        final sent = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
          title: const Text('هل أرسلت الرسالة في واتساب؟'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('لا')),
            FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('نعم، أرسلتها')),
          ],
        ));
        if (!mounted) return;
        if (sent != true) {
          _stopRun();
          setState(() {});
          return;
        }
        final logValue = AppState.i.settings['whatsappLog'];
        final log = logValue is List
            ? logValue
                .whereType<Map>()
                .map((item) => Map<String, dynamic>.from(item))
                .toList()
            : <Map<String, dynamic>>[];
        log.add({
          'name': person['name'],
          'phone': person['phone'],
          'message': _messageFor(person),
          'sentAt': DateTime.now().toIso8601String(),
          'manualConfirmation': true,
        });
        await AppState.i.setSetting('whatsappLog', log.take(500).toList());
        await ReminderLog.record('${person['id']}');
        _selected.remove('${person['id']}');
      }
      _runIdx++;
      if (mounted) setState(() {});
      await Future.delayed(const Duration(milliseconds: 500));
      if (mounted) await _openRun();
    }();
  }

  String _messageFor(Map<String, dynamic> item) => _renderBulk(
      (_segment == 'الكل' || _segment == 'منتهية') && _debtReminderEligible(item)
          ? MessageTemplates.debtReminder : _templateFor, _message.text, item);
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final everyone = _whatsappRecipients();
    final all = everyone.where((item) => !_remindedToday(item)).toList();
    // من أُرسل له اليوم لا يبقى محدداً
    _selected.removeWhere((id) => everyone.any(
        (item) => '${item['id']}' == id && _remindedToday(item)));
    final counts = {
      'الكل': everyone.length,
      'منتهية': all.where((item) => item['status'] == 'منتهية').length,
      'قريبة': all.where((item) => item['status'] == 'قريبة').length,
      'دين': all.where((item) => _localAmount(item['debt']) > 0).length,
      'يدوي': all.where((item) => item['manual'] == true).length
    };
    final dots = {
      'منتهية': SemanticColors.of(context).bad,
      'قريبة': SemanticColors.of(context).warn,
      'دين': Color(0xFF6C6CF0),
    };
    final manual = _segment == 'يدوي';
    final items = manual ? const <Map<String, dynamic>>[] : _itemsFor(_segment);
    final allSelected =
        items.isNotEmpty && items.every((i) => _selected.contains('${i['id']}'));
    final hint = _segment == 'دين'
        ? 'يُرسل بقالب «تذكير الدين» من الإعدادات'
        : 'يُرسل بقالب «تذكير الاشتراك» من الإعدادات';
    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        title: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('إشعار جماعي — واتساب',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
          Text('متبقي اليوم: ${_whatsAppRemainingToday()}',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
        ]),
        actions: [
          TextButton.icon(
              onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => const WhatsAppLogScreen())),
              icon: const Icon(Icons.history),
              label: const Text('السجل')),
        ],
      ),
      body: Column(children: [
        if (_phoneStatus != null)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: SemanticColors.of(context).ok.withOpacity(.12),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(textDirection: ui.TextDirection.rtl, children: [
              if (_phoneStatus!.startsWith('دا يجلب'))
                const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2)),
              if (_phoneStatus!.startsWith('دا يجلب')) const SizedBox(width: 8),
              Expanded(
                  child: Text(_phoneStatus!,
                      textDirection: ui.TextDirection.rtl,
                      style: const TextStyle(
                          fontSize: 12.5, fontWeight: FontWeight.w700))),
            ]),
          ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: ['الكل', 'منتهية', 'قريبة', 'دين', 'يدوي'].map((key) {
              final sel = _segment == key;
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: ChoiceChip(
                  showCheckmark: false,
                  selected: sel,
                  selectedColor: SemanticColors.of(context).ok,
                  shape: StadiumBorder(
                      side: BorderSide(
                          color: sel
                              ? Colors.transparent
                              : cs.outlineVariant)),
                  labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                  label: Row(mainAxisSize: MainAxisSize.min, children: [
                    if (dots[key] != null) ...[
                      CircleAvatar(
                          radius: 4.5,
                          backgroundColor: sel ? Colors.white : dots[key]),
                      const SizedBox(width: 6),
                    ],
                    Text(key,
                        style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 14,
                            color: sel ? Colors.white : null)),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                          color: sel
                              ? Colors.white.withOpacity(.25)
                              : cs.onSurface.withOpacity(.08),
                          borderRadius: BorderRadius.circular(12)),
                      child: Text('${counts[key] ?? 0}',
                          style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 13,
                              color: sel ? Colors.white : cs.onSurfaceVariant)),
                    ),
                  ]),
                  onSelected: (_) => setState(() => _segment = key),
                ),
              );
            }).toList(),
          ),
        ),
        if (manual)
          Expanded(
            child: ListView(padding: const EdgeInsets.all(14), children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: cs.primary.withOpacity(.08),
                  border: Border.all(color: cs.primary.withOpacity(.3)),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(children: [
                        Icon(Icons.edit_note_rounded, color: cs.primary),
                        const SizedBox(width: 8),
                        Text('رسالة يدوية',
                            style: TextStyle(
                                color: cs.primary,
                                fontWeight: FontWeight.w800,
                                fontSize: 15)),
                      ]),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _message,
                        minLines: 2,
                        maxLines: 6,
                        textAlign: TextAlign.right,
                        decoration: InputDecoration(
                          hintText: 'مثال: تحية {name}، نود تذكيرك بـ...',
                          filled: true,
                          fillColor: cs.surface,
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(18),
                              borderSide: BorderSide(color: cs.outlineVariant)),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Wrap(spacing: 8, runSpacing: 8, children: [
                        for (final t in const [
                          ('الاسم', '{name}'),
                          ('البداية', '{startDate}'),
                          ('الانتهاء', '{endDate}'),
                          ('الهاتف', '{phone}'),
                        ])
                          ActionChip(
                            backgroundColor: Colors.transparent,
                            side: BorderSide(color: cs.primary.withOpacity(.6)),
                            label: Text('${t.$1} — ${t.$2}',
                                style: TextStyle(color: cs.onSurface)),
                            onPressed: () {
                              _message.text = '${_message.text} ${t.$2}'.trim();
                              _message.selection = TextSelection.collapsed(
                                  offset: _message.text.length);
                            },
                          ),
                      ]),
                    ]),
              ),
              const SizedBox(height: 10),
              Card(
                margin: EdgeInsets.zero,
                elevation: 0,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                    side: BorderSide(color: cs.outlineVariant)),
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(54)),
                    onPressed: _choose,
                    icon: const Icon(Icons.person_search_rounded),
                    label: Text(_selected.isEmpty
                        ? 'اختيار المستلمين'
                        : 'المستلمون المحددون: ${_selected.length}'),
                  ),
                ),
              ),
            ]),
          )
        else ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Row(children: [
              Icon(Icons.auto_awesome, size: 18, color: cs.primary),
              const SizedBox(width: 8),
              Text(hint,
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            child: Row(children: [
              Text('${items.length} مشترك',
                  style: const TextStyle(
                      fontWeight: FontWeight.w800, fontSize: 15)),
              const Spacer(),
              GestureDetector(
                onTap: () => setState(() {
                  final ids = items.map((i) => '${i['id']}').toSet();
                  if (allSelected) {
                    _selected.removeAll(ids);
                  } else {
                    _selected.addAll(ids);
                  }
                }),
                child: Text(allSelected ? 'إلغاء التحديد' : 'تحديد الكل',
                    style: TextStyle(
                        color: SemanticColors.of(context).ok,
                        fontWeight: FontWeight.w800,
                        fontSize: 15)),
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: TextField(
              controller: _search,
              textAlign: TextAlign.right,
              decoration: InputDecoration(
                hintText: 'بحث بالاسم أو الرقم...',
                prefixIcon: const Icon(Icons.search),
                filled: true,
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(22),
                    borderSide: BorderSide.none),
              ),
            ),
          ),
          Expanded(
            child: ListView.separated(
              padding: const EdgeInsets.all(14),
              itemCount: items.length,
              separatorBuilder: (_, __) => const SizedBox(height: 10),
              itemBuilder: (context, index) {
                final item = items[index];
                final id = '${item['id']}';
                final sel = _selected.contains(id);
                return _bulkCard(context, item, sel, () => setState(() {
                      if (sel) {
                        _selected.remove(id);
                      } else {
                        _selected.add(id);
                      }
                    }));
              },
            ),
          ),
        ],
      ]),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          decoration: BoxDecoration(
              color: cs.surface,
              border: Border(top: BorderSide(color: cs.outlineVariant))),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (_run.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(children: [
                  Expanded(
                    child: Text(
                        'دا يذكّر: ${(_runIdx + 1).clamp(1, _run.length)} من ${_run.length} — بعد الإرسال ارجع للبرنامج وينفتح التالي',
                        style: const TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w700)),
                  ),
                  TextButton(onPressed: _stopRun, child: const Text('إيقاف')),
                ]),
              ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              height: 54,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                    backgroundColor: SemanticColors.of(context).ok,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20))),
                onPressed: _selected.isEmpty ? null : _startSend,
                icon: const Icon(Icons.send_rounded),
                label: Text(
                    _selected.isEmpty
                        ? 'اختر مستلمين للإرسال'
                        : 'إرسال لـ ${_selected.length} مستلم',
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w800)),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

class WhatsAppRecipientSelection {
  const WhatsAppRecipientSelection(this.recipients, this.delayMinutes);

  final Set<String> recipients;
  final int delayMinutes;
}

class WhatsAppRecipientsScreen extends StatefulWidget {
  final Set<String> initial;
  final String segment;
  final int initialDelay;
  const WhatsAppRecipientsScreen({
    super.key,
    required this.initial,
    required this.segment,
    required this.initialDelay,
  });
  @override
  State<WhatsAppRecipientsScreen> createState() =>
      _WhatsAppRecipientsScreenState();
}

class _WhatsAppRecipientsScreenState extends State<WhatsAppRecipientsScreen> {
  late Set<String> _selected;
  late String _segment;
  late int _delay;
  final _search = TextEditingController();
  @override
  void initState() {
    super.initState();
    _selected = {...widget.initial};
    _segment = widget.segment;
    _delay = widget.initialDelay;
    _search.addListener(_refresh);
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  int _countFor(String segment) {
    final all = _whatsappRecipients();
    if (segment == 'الكل') return all.length;
    final rows = all.where((item) => !_remindedToday(item)).toList();
    if (segment == 'منتهية') {
      return rows.where((item) => item['status'] == 'منتهية').length;
    }
    if (segment == 'قريبة') {
      return rows.where((item) => item['status'] == 'قريبة').length;
    }
    if (segment == 'دين') {
      return rows.where((item) => _localAmount(item['debt']) > 0).length;
    }
    return rows.where((item) => item['manual'] == true).length;
  }

  List<Map<String, dynamic>> get _items => _whatsappRecipients().where((item) {
        if (_segment != 'الكل' && _remindedToday(item)) return false;
        final query = _search.text.trim().toLowerCase();
        final matchSegment = _segment == 'الكل' ||
            (_segment == 'منتهية' && item['status'] == 'منتهية') ||
            (_segment == 'قريبة' && item['status'] == 'قريبة') ||
            (_segment == 'دين' && _localAmount(item['debt']) > 0) ||
            (_segment == 'يدوي' && item['manual'] == true);
        return matchSegment &&
            (query.isEmpty ||
                '${item['name']} ${item['phone']} ${item['username']}'
                    .toLowerCase()
                    .contains(query));
      }).toList();
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('إشعار جماعي — واتساب',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            Text('اختر المشتركين للإرسال',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w400)),
          ],
        ),
        centerTitle: true,
        actions: [
          TextButton(
            onPressed: () => setState(() {
              final ids = _items.map((item) => '${item['id']}').toSet();
              if (ids.every(_selected.contains)) {
                _selected.removeAll(ids);
              } else {
                _selected.addAll(ids);
              }
            }),
            child: const Text('تحديد الكل'),
          ),
        ],
      ),
      body: Column(
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            child: Row(
              children: ['يدوي', 'دين', 'قريبة', 'منتهية', 'الكل']
                  .map((item) => Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        child: ChoiceChip(
                          label: Text('${_countFor(item)}  $item',
                              style: const TextStyle(fontSize: 11)),
                          selected: _segment == item,
                          selectedColor: SemanticColors.of(context).ok,
                          onSelected: (_) => setState(() => _segment = item),
                        ),
                      ))
                  .toList(),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
            child: TextField(
              controller: _search,
              textAlign: TextAlign.right,
              decoration: const InputDecoration(
                hintText: 'بحث بالاسم أو الرقم...',
                prefixIcon: Icon(Icons.search),
                filled: true,
                isDense: true,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
            child: Row(
              children: [
                Text('${_items.length} مشترك'),
                const Spacer(),
                Text('المحدد: ${_selected.length}',
                    style: const TextStyle(
                        color: Color(0xFF38A876), fontWeight: FontWeight.bold)),
              ],
            ),
          ),
          Expanded(
            child: ListView.separated(
              padding: const EdgeInsets.all(12),
              itemCount: _items.length,
              separatorBuilder: (_, __) => const SizedBox(height: 7),
              itemBuilder: (context, index) {
                final item = _items[index];
                final id = '${item['id']}';
                final days = item['days'];
                final expired = item['status'] == 'منتهية';
                final nearEnd = item['status'] == 'قريبة';
                final badgeColor = expired
                    ? SemanticColors.of(context).bad
                    : nearEnd
                        ? SemanticColors.of(context).warn
                        : SemanticColors.of(context).ok;
                final selected = _selected.contains(id);
                return Card(
                  margin: const EdgeInsets.only(bottom: 7),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(17),
                      side: BorderSide(
                          color: selected
                              ? SemanticColors.of(context).ok
                              : const Color(0xFFE4E0E8))),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(17),
                    onTap: () => setState(() {
                      if (selected) {
                        _selected.remove(id);
                      } else {
                        _selected.add(id);
                      }
                    }),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 9),
                      child: Row(
                        textDirection: ui.TextDirection.rtl,
                        children: [
                          Checkbox(
                            value: selected,
                            onChanged: (value) => setState(() {
                              if (value == true) {
                                _selected.add(id);
                              } else {
                                _selected.remove(id);
                              }
                            }),
                            visualDensity: VisualDensity.compact,
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text('${item['name']}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.right,
                                    style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700)),
                                const SizedBox(height: 3),
                                Text(
                                    '${item['phone'] ?? 'ماكو رقم محفوظ'}  ☎',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.right,
                                    style: TextStyle(
                                        fontSize: 11.5,
                                        color: Theme.of(context)
                                            .colorScheme
                                            .onSurfaceVariant)),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            constraints: const BoxConstraints(minWidth: 52),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 5),
                            decoration: BoxDecoration(
                                color: badgeColor.withOpacity(.11),
                                borderRadius: BorderRadius.circular(20)),
                            child: Text(
                              expired
                                  ? 'منتهي'
                                  : days == null
                                      ? '—'
                                      : '$days يوم',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  color: badgeColor,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
          decoration: const BoxDecoration(
              color: Colors.white,
              border: Border(top: BorderSide(color: Color(0xFFE6E4EA)))),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(height: 4),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _selected.isEmpty
                    ? null
                    : () => Navigator.pop(context,
                        WhatsAppRecipientSelection({..._selected}, _delay)),
                icon: const Icon(Icons.send_rounded),
                label: Text(_selected.isEmpty
                    ? 'اختر مستلمين للإرسال'
                    : 'تم اختيار ${_selected.length} مستلم — متابعة'),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

class WhatsAppQueueScreen extends StatefulWidget {
  const WhatsAppQueueScreen({super.key});
  @override
  State<WhatsAppQueueScreen> createState() => _WhatsAppQueueScreenState();
}

class _WhatsAppQueueScreenState extends State<WhatsAppQueueScreen> {
  List<Map<String, dynamic>> get _items {
    final value = AppState.i.settings['whatsappQueue'];
    return value is List
        ? value
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList()
        : <Map<String, dynamic>>[];
  }

  Future<void> _remove(String id) async {
    final next = _items.where((item) => '${item['id']}' != id).toList();
    await AppState.i.setSetting('whatsappQueue', next);
    if (mounted) setState(() {});
  }

  Future<Map<String, dynamic>?> _personFor(Map<String, dynamic> job) async {
    final selected = job['recipients'];
    if (selected is! List) return null;
    final index = (job['nextRecipient'] as num?)?.toInt() ?? 0;
    if (index >= selected.length) return null;
    final id = '${selected[index]}';
    for (final item in _whatsappRecipients()) {
      if ('${item['id']}' == id) return item;
    }
    return null;
  }

  Future<void> _openNext(Map<String, dynamic> job) async {
    final person = await _personFor(job);
    if (person == null) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('ما نجح العثور على بيانات المستلم')));
      return;
    }
    final nextAt = DateTime.tryParse('${job['nextSendAt'] ?? ''}');
    if (nextAt != null && nextAt.isAfter(DateTime.now())) {
      final remaining = nextAt.difference(DateTime.now()).inSeconds;
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('انتظر $remaining ثانية قبل فتح الرسالة التالية')));
      return;
    }
    var phone = _whatsappNumber('${person['phone'] ?? ''}');
    if (phone.isEmpty) {
      await AppState.i.fetchMissingPhones();
      final fresh = await _personFor(job);
      if (fresh != null) {
        person['phone'] = fresh['phone'];
        phone = _whatsappNumber('${fresh['phone'] ?? ''}');
      }
    }
    if (phone.isEmpty) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('رقم الهاتف غير محفوظ لهذا المشترك')));
      return;
    }
    final tk = '${job['templateKey'] ?? ''}';
    final text = _renderBulk(
        tk.isEmpty ? null : tk, '${job['message'] ?? ''}', person);
    final uri = Uri.https('wa.me', '/$phone', {'text': text});
    if (!await canLaunchUrl(uri)) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('ما نجح فتح واتساب على هذا الجهاز')));
      return;
    }
    await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (mounted) setState(() {});
  }

  Future<void> _markSent(Map<String, dynamic> job) async {
    final person = await _personFor(job);
    if (person == null) return;
    final logValue = AppState.i.settings['whatsappLog'];
    final log = logValue is List
        ? logValue
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList()
        : <Map<String, dynamic>>[];
    log.add({
      'name': person['name'],
      'phone': person['phone'],
      'message': job['message'],
      'sentAt': DateTime.now().toIso8601String(),
      'jobId': job['id'],
      'manualConfirmation': true,
    });
    await AppState.i.setSetting('whatsappLog', log.take(500).toList());
    await ReminderLog.record('${person['id']}');
    final id = '${job['id']}';
    final queue = _items;
    final updated = <Map<String, dynamic>>[];
    for (final entry in queue) {
      if ('${entry['id']}' != id) {
        updated.add(entry);
        continue;
      }
      final recipients = entry['recipients'] is List
          ? (entry['recipients'] as List)
          : const [];
      final next = ((entry['nextRecipient'] as num?)?.toInt() ?? 0) + 1;
      if (next >= recipients.length) continue;
      entry['nextRecipient'] = next;
      entry['nextSendAt'] = DateTime.now()
          .add(Duration(minutes: (entry['delayMinutes'] as num?)?.toInt() ?? 1))
          .toIso8601String();
      updated.add(entry);
    }
    await AppState.i.setSetting('whatsappQueue', updated);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('الرسائل المجدولة'), centerTitle: true),
      body: _items.isEmpty
          ? const Center(child: Text('ماكو رسائل بانتظار الإرسال'))
          : ListView(
              padding: const EdgeInsets.all(12),
              children: _items.reversed
                  .map((item) => Card(
                      child: ListTile(
                          title: Text('مجموعة من ${item['count'] ?? 0} مستلم',
                              textAlign: TextAlign.right),
                          subtitle: Text(
                              '${item['status'] ?? 'بانتظار الإرسال اليدوي'} · فاصل ${item['delayMinutes'] ?? 1} دقيقة',
                              textAlign: TextAlign.right),
                          trailing:
                              Row(mainAxisSize: MainAxisSize.min, children: [
                            IconButton(
                                tooltip: 'فتح الرسالة التالية',
                                onPressed: () => _openNext(item),
                                icon: const Icon(Icons.open_in_new)),
                            IconButton(
                                tooltip: 'تأكيد أن الرسالة أُرسلت',
                                onPressed: () => _markSent(item),
                                icon: Icon(Icons.check_circle_outline,
                                    color: SemanticColors.of(context).ok)),
                            IconButton(
                                tooltip: 'حذف المجموعة',
                                onPressed: () => _remove('${item['id']}'),
                                icon: Icon(Icons.delete_outline,
                                    color: SemanticColors.of(context).bad)),
                          ]))))
                  .toList()));
}

class WhatsAppLogScreen extends StatelessWidget {
  const WhatsAppLogScreen({super.key});
  @override
  Widget build(BuildContext context) {
    final value = AppState.i.settings['whatsappLog'];
    final rows = value is List
        ? value
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList()
            .reversed
            .toList()
        : <Map<String, dynamic>>[];
    return Scaffold(
      appBar: AppBar(title: const Text('السجل'), centerTitle: true),
      body: rows.isEmpty
          ? const Center(
              child: Text('ماكو سجل محلي بعد.',
                  style: TextStyle(color: Colors.grey)))
          : ListView.separated(
              padding: const EdgeInsets.all(12),
              itemCount: rows.length,
              separatorBuilder: (_, __) => const Divider(),
              itemBuilder: (context, index) {
                final row = rows[index];
                final date = DateTime.tryParse('${row['sentAt'] ?? ''}');
                return ListTile(
                  leading: Icon(Icons.check_circle, color: SemanticColors.of(context).ok),
                  title:
                      Text('${row['name'] ?? ''}', textAlign: TextAlign.right),
                  subtitle: Text(
                      '${row['phone'] ?? ''} · ${date == null ? '' : DateFormat('yyyy/MM/dd HH:mm').format(date)}',
                      textAlign: TextAlign.right),
                );
              },
            ),
    );
  }
}

class _ShellState extends State<Shell> with WidgetsBindingObserver {
  int _index = 0;
  bool _subscriberDebtsOnly = false;
  String _subscriberFilter = 'all';
  String _subscriberSort = 'name';
  int _subscriberPageVersion = 0;
  static const _titles = [
    'الرئيسية',
    'المشتركون',
    'المالية',
    'الشبكة',
    'الإعدادات', // صفحة تُفتح من القائمة العلوية، ليست تبويباً سفلياً
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AppState.i.addListener(_onState);
    // فتح التطبيق من ضغط إشعار (قفل الشاشة/إغلاق تام): الـShell لا يُبنى إلا بعد التحقق من الهوية
    final launchId = NotifPayload.recordId(NotificationService.takeLaunchPayload());
    if (launchId != null) AppState.i.notifications.pendingOpenId = launchId;
    AppState.i.notifications.addListener(_openPendingNotification);
    WidgetsBinding.instance.addPostFrameCallback((_) => _openPendingNotification());
    _restorePortal();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    SyncCoordinator.i.stop();
    AppState.i.removeListener(_onState);
    AppState.i.notifications.removeListener(_openPendingNotification);
    super.dispose();
  }

  /// يفتح مركز الإشعارات ثم الحدث فوقه (الرجوع يعيد للمركز). لا ينفّذ أي إجراء.
  void _openPendingNotification() {
    final center = AppState.i.notifications;
    if (center.pendingOpenId == null || !mounted) return;
    final id = center.takePending()!;
    final rec = center.byId(id);
    final nav = Navigator.of(context);
    // إن كان مركز الإشعارات (أو إشعار فوقه) مفتوحاً أصلاً نرجع إليه بدل تكديس نسخة ثانية؛
    // فيبقى تمرير المركز وفلاتره عند الرجوع. لا يمس تبويبات الشل ولا فلاتر المشتركين.
    NotificationNavigator.ensureCenter(nav);
    if (rec == null) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(const SnackBar(
            content: Text(NotificationNavigator.goneText)));
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) NotificationNavigator.open(context, AppState.i, rec);
    });
  }

  Future<void> _restorePortal() async {
    if (await AppState.i.restore() && mounted) {
      // البيانات المحلية المحفوظة تظهر فوراً؛ التحديث صامت إذا كانت موجودة.
      SyncCoordinator.i.start();
      if (AppState.i.subs.isNotEmpty) SyncStats.markCacheShown();
      await AppState.i.refresh(silent: AppState.i.subs.isNotEmpty);
      SyncStats.markCacheShown();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // العودة للتطبيق والمؤقت الدوري تديرهما SyncCoordinator.
  }

  void _onState() {
    if (mounted) setState(() {});
    // التفعيلات الخارجية تُراجع من شاشة «تفعيلات خارجية» بدل النافذة التلقائية.
  }

  // صفحات التبويبات تُبنى مرة واحدة وتُعاد نفس النسخة، فلا تُعاد هندستها
  // عند كل تنقل (هذا كان سبب التقطيع).
  final Map<int, Widget> _pageCache = {};

  Widget _cachedPage(int index) {
    if (index == 4 && defaultTargetPlatform != TargetPlatform.windows) {
      return RepaintBoundary(child: _pageFor(index));
    }
    return _pageCache.putIfAbsent(
        index, () => RepaintBoundary(child: _pageFor(index)));
  }

  void _selectTab(int index) {
    if (index == _index) return;
    setState(() => _index = index);
  }

  void _showSubscribersTab({
    bool debtsOnly = false,
    String filter = 'all',
    String sort = 'name',
  }) {
    setState(() {
      _index = 1;
      _subscriberDebtsOnly = debtsOnly;
      _subscriberFilter = filter;
      _subscriberSort = sort;
      _subscriberPageVersion++;
      _pageCache.remove(1);
    });
  }

  List<int> _navigationOrder() => GlassNavBar.savedOrder();

  void _open(Widget page) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  /// المالية: أرقام موجزة + الوصول لكل الشاشات المالية (الديون، الواصل، الأرباح...).
  Widget _financeHub() => ListenableBuilder(
        listenable: AppState.i,
        builder: (context, _) {
          final st = AppState.i;
          final c = SmartIndex.of(st).counts();
          final money = NumberFormat('#,##0', 'en');
          final bal = st.balance;
          return NavHubPage(
            stats: [
              HubStat('إجمالي الديون', '${money.format(c.debtTotal)} د.ع',
                  Icons.account_balance_wallet_outlined,
                  color: SemanticColors.of(context).warn),
              HubStat('المدينون', '${c.debtors}', Icons.people_alt_outlined),
              if (bal != null)
                HubStat('رصيد المحفظة', '${money.format(bal)} د.ع',
                    Icons.savings_outlined,
                    color: SemanticColors.of(context).ok),
            ],
            tiles: [
              HubTile(
                  icon: Icons.account_balance_outlined,
                  title: 'دفتر المالك والصندوق',
                  subtitle: 'الأرصدة والمطابقة ومستحقات المالك',
                  onTap: () => _open(const SmartFinanceScreen())),
              HubTile(
                  icon: Icons.south_rounded,
                  title: 'تسجيل واصل',
                  subtitle: 'دفعة من مشترك مدين',
                  primary: true,
                  onTap: () => _open(
                      const DebtorsScreen(mode: DebtorsMode.payment))),
              HubTile(
                  icon: Icons.receipt_long_rounded,
                  title: 'إدارة المديونين',
                  subtitle: 'الديون والخدمة والاستثناءات',
                  badge: c.debtors,
                  onTap: () => _open(const DebtControlScreen())),
              HubTile(
                  icon: Icons.attach_money_rounded,
                  title: 'الأرباح',
                  subtitle: 'إحصائيات الدخل والأرباح',
                  onTap: () => _open(const ProfitStatsScreen())),
              HubTile(
                  icon: Icons.account_balance_wallet_outlined,
                  title: 'المصروفات',
                  subtitle: 'سجل المصروفات والحركات',
                  onTap: () => _open(const ExpenseLedgerScreen())),
              HubTile(
                  icon: Icons.fact_check_outlined,
                  title: 'مركز العمليات المالية',
                  subtitle: 'مراجعة العمليات والمطابقة',
                  onTap: () => _open(const FinancialCenterScreen())),
              HubTile(
                  icon: Icons.history_rounded,
                  title: 'سجل العمليات',
                  subtitle: 'كل ما تم تسجيله محلياً',
                  onTap: () => _open(const OpsLogScreen())),
              HubTile(
                  icon: Icons.person_outline_rounded,
                  title: 'حسابي',
                  subtitle: 'الدين الكلي وعدد التفعيلات',
                  onTap: () => _open(const AccountStatsScreen())),
            ],
          );
        },
      );

  /// الشبكة: فحص السرعة والفاتات وربط الحساب والمشتركون غير المتصلين.
  Widget _networkHub() => ListenableBuilder(
        listenable: AppState.i,
        builder: (context, _) {
          final c = SmartIndex.of(AppState.i).counts();
          return NavHubPage(
            stats: [
              HubStat('متصل', '${c.online}', Icons.wifi_rounded,
                  color: SemanticColors.of(context).ok),
              HubStat('غير متصل', '${c.offline}', Icons.wifi_off_rounded,
                  color: const Color(0xFFCB4F46)),
              HubStat('إشارة ضعيفة', '${c.weakSignal}',
                  Icons.signal_cellular_alt_1_bar_rounded,
                  color: SemanticColors.of(context).warn),
            ],
            tiles: [
              HubTile(
                  icon: Icons.speed_rounded,
                  title: defaultTargetPlatform == TargetPlatform.windows
                      ? 'MILANO Speed Intelligence' : 'فحص السرعة',
                  subtitle: 'قياس التحميل والرفع والاستجابة',
                  primary: true,
                  onTap: () => _open(const SpeedTestScreen())),
              if (defaultTargetPlatform == TargetPlatform.windows)
                HubTile(
                  icon: Icons.monitor_heart_outlined,
                  title: 'MILANO Fiber Monitor',
                  subtitle: 'RX ووقت القياس واتجاه الإشارة',
                  badge: c.weakSignal,
                  onTap: () => _open(Scaffold(
                    appBar: AppBar(title: const Text('مراقبة إشارات الفايبر')),
                    body: const SubscribersScreen(fiberMonitor: true),
                  )),
                ),
              HubTile(
                  icon: Icons.wifi_off_rounded,
                  title: 'غير المتصلين',
                  subtitle: 'مشتركون بلا اتصال هسه',
                  badge: c.offline,
                  onTap: () =>
                      _showSubscribersTab(filter: 'offline', sort: 'name')),
              HubTile(
                  icon: Icons.cell_tower_rounded,
                  title: 'الفاتات',
                  subtitle: 'خريطة الفاتات والأحمال',
                  onTap: () => _open(const FatMapScreen())),
              HubTile(
                  icon: Icons.link_rounded,
                  title: 'ربط حساب المشروع الوطني',
                  subtitle: 'ربط البوابة وتجديد الدخول',
                  onTap: () => _open(const LinkPanelScreen())),
              HubTile(
                  icon: Icons.build_circle_outlined,
                  title: 'الصيانة',
                  subtitle: 'طلبات الصيانة والتذاكر',
                  onTap: () => _open(const TicketsScreen())),
            ],
          );
        },
      );

  Widget _pageFor(int index) => switch (index) {
        5 => const WhatsAppCenterScreen(),
        0 when defaultTargetPlatform == TargetPlatform.windows => _desktopHome(),
        0 => HomeScreen(
            globalSearch: GlobalSearchScreen(settingsTools: _settingsTools(context)),
            onOpenSubscribers: (debtsOnly, filter, sort) =>
                _showSubscribersTab(
                    debtsOnly: debtsOnly, filter: filter, sort: sort),
          ),
        1 => SubscribersScreen(
            key: ValueKey('subscribers-$_subscriberPageVersion'),
            debtsOnly: _subscriberDebtsOnly,
            initialFilter: _subscriberFilter,
            initialSort: _subscriberSort,
            onNavigate: _selectTab,
          ),
        2 => _financeHub(),
        3 => _networkHub(),
        _ => SettingsScreen(
            onLocalLogout: LocalAuthService.instance.signOut,
            tools: _settingsTools(context)),
      };

  @override
  Widget build(BuildContext context) {
    final order = _navigationOrder();
    if (defaultTargetPlatform == TargetPlatform.windows) {
      return _desktopWorkspace(context);
    }
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = Theme.of(context).scaffoldBackgroundColor;
    // الرئيسية والمشتركون بلا AppBar: المحتوى كان يمرّ تحت الساعة والبطارية أثناء
    // التمرير. نغطي منطقة شريط الحالة بلون الخلفية (غير قابلة للّمس) ونحدد لون
    // أيقونات شريط الحالة حسب الثيم حتى ما تضيع الساعة فوق خلفية مشابهة.
    final statusInset = MediaQuery.viewPaddingOf(context).top;
    final noAppBar = _index == 0 || _index == 1;
    final content = Stack(children: [
          Positioned.fill(
            child: TabFade(
              index: _index,
              child: IndexedStack(
                index: _index,
                children: List.generate(_titles.length, _cachedPage),
              ),
            ),
          ),
          if (noAppBar && statusInset > 0)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: statusInset,
              child: IgnorePointer(child: ColoredBox(color: bg)),
            ),
    ]);
    final shell = AnnotatedRegion<SystemUiOverlayStyle>(
      value: dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: Scaffold(
        extendBody: true,
        backgroundColor: bg,
        // الرئيسية والمشتركون لها عنوانها وزر القائمة داخل الصفحة
        appBar: noAppBar
            ? null
            : AppBar(
                title: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  child: Text(_titles[_index], key: ValueKey('t-$_index')),
                ),
                centerTitle: true,
              ),
        drawer: _drawer(context),
        body: content,
        bottomNavigationBar: _glassNav(context, order),
      ),
    );
    return shell;
  }

  Widget _desktopHome() => ListenableBuilder(
        listenable: AppState.i,
        builder: (context, _) {
          final counts = SmartIndex.of(AppState.i).counts();
          final money = NumberFormat('#,##0', 'en');
          return ListView(
            key: const PageStorageKey('desktop-workspace-home'),
            padding: const EdgeInsets.all(20),
            children: [
              Text('مساحة العمل',
                  style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  Chip(label: Text('السارية: ${counts.active}')),
                  Chip(label: Text('المنتهية: ${counts.expired}')),
                  Chip(label: Text('قرب النفاذ: ${counts.nearEnd}')),
                  Chip(label: Text('الخدمة الموقوفة: ${counts.suspended}')),
                ],
              ),
              const SizedBox(height: 16),
              Text('المتابعة اليومية',
                  style: Theme.of(context).textTheme.titleLarge),
              if (counts.expired > 0)
                ListTile(
                  leading: const Icon(Icons.autorenew),
                  title: const Text('اشتراكات تحتاج تجديد'),
                  trailing: Text('${counts.expired}'),
                  onTap: () => _showSubscribersTab(filter: 'expired'),
                ),
              if (counts.debtors > 0)
                ListTile(
                  leading: const Icon(Icons.account_balance_wallet_outlined),
                  title: Text('المديونون · ${money.format(counts.debtTotal)} د.ع'),
                  trailing: Text('${counts.debtors}'),
                  onTap: () => _open(const DebtControlScreen()),
                ),
              if (counts.weakSignal > 0)
                ListTile(
                  leading: const Icon(Icons.network_check),
                  title: const Text('إشارات تحتاج تشخيص'),
                  trailing: Text('${counts.weakSignal}'),
                  onTap: () => _showSubscribersTab(filter: 'weak'),
                ),
              if (counts.expired + counts.debtors + counts.weakSignal == 0)
                const ListTile(title: Text('لا توجد مهام في هذه القائمة')),
              const Divider(),
              Wrap(
                spacing: 12,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => _open(const SpeedTestScreen()),
                    icon: const Icon(Icons.speed),
                    label: const Text('فحص الإنترنت'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _open(const SmartFinanceScreen()),
                    icon: const Icon(Icons.account_balance_outlined),
                    label: const Text('دفتر المالك والصندوق'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _open(Scaffold(
                      drawer: _drawer(context),
                      body: HomeScreen(
                      globalSearch: GlobalSearchScreen(settingsTools: _settingsTools(context)),
                      onOpenSubscribers: (debts, filter, sort) {
                        Navigator.of(context).pop();
                        _showSubscribersTab(debtsOnly: debts, filter: filter, sort: sort);
                      },
                    ))),
                    icon: const Icon(Icons.dashboard_outlined),
                    label: const Text('لوحة المتابعة الكاملة'),
                  ),
                ],
              ),
            ],
          );
        },
      );

  Widget _desktopWorkspace(BuildContext context) {
    final state = AppState.i;
    final gateway = MilanoConnect.i;
    final office = '${state.settings['agentDisplayName'] ?? ''}'.trim();
    const order = [0, 1, 2, 3, 5, 4];
    return WorkspaceFrame(
      drawer: _drawer(context),
      sections: const [
        'مساحة العمل', 'المشتركون', 'المالية', 'الشبكة', 'واتساب', 'الإعدادات',
      ],
      selected: order.indexOf(_index),
      onSelect: (index) => _selectTab(order[index]),
      sectionBuilder: (_, index) => _cachedPage(order[index]),
      office: office.isEmpty ? 'المكتب' : office,
      onSearch: () => _open(GlobalSearchScreen(settingsTools: _settingsTools(context))),
      onNotifications: () => NotificationNavigator.ensureCenter(Navigator.of(context)),
      onToggleTheme: () => state.setSetting('themeMode',
          Theme.of(context).brightness == Brightness.dark ? 'light' : 'dark'),
      onAdd: () => _showQuickAdd(context),
      status: ListenableBuilder(
        listenable: gateway,
        builder: (context, _) {
          final portal = state.partnerId == null ? 'غير مربوط'
              : state.lastSyncFailed ? 'تعذّر آخر تحديث'
              : state.lastRefreshAt == null ? 'غير معروف' : 'آخر تحديث ناجح';
          final server = !gateway.ready ? 'غير معروف'
              : !gateway.configured ? 'غير مربوط'
              : gateway.lastError != null ? 'تعذّر الاتصال'
              : gateway.statusAt == null ? 'غير معروف' : 'آخر فحص ناجح';
          final format = DateFormat('dd/MM HH:mm', 'en');
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            child: Row(children: [
              Text('FTTH: $portal'),
              if (state.lastRefreshAt case final at?)
                Text(' · ${format.format(at.toLocal())}'),
              const SizedBox(width: 20),
              Text('MILANO Connect: $server'),
              if (gateway.statusAt case final at?)
                Text(' · ${format.format(at.toLocal())}'),
              const SizedBox(width: 20),
              if (gateway.synchronizing) const Text('مزامنة واتساب جارية'),
            ]),
          );
        },
      ),
    );
  }

  /// شريط سفلي عائم زجاجي (يتكيّف مع الداكن والفاتح)
  Widget _glassNav(BuildContext context, List<int> order) => GlassNavBar(
        order: order,
        selected: _index,
        onSelect: _selectTab,
        onAdd: () => _showQuickAdd(context),
      );

  void _showQuickAdd(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    Widget tile(IconData icon, String label, String sub, Color color,
            VoidCallback onTap) =>
        ListTile(
          leading: CircleAvatar(
              backgroundColor: color.withOpacity(.14),
              child: Icon(icon, color: color)),
          title: Text(label,
              style: const TextStyle(fontWeight: FontWeight.w800)),
          subtitle: Text(sub),
          onTap: () {
            Navigator.pop(context);
            onTap();
          },
        );
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      backgroundColor: cs.surface,
      builder: (_) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          tile(Icons.south_rounded, 'تسجيل واصل', 'دفعة من مشترك مدين',
              SemanticColors.of(context).ok, () {
            Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) =>
                    const DebtorsScreen(mode: DebtorsMode.payment)));
          }),
          tile(Icons.receipt_long_rounded, 'تسجيل حركة',
              'شراء رصيد، نقل، كهرباء، رواتب...', const Color(0xFF7A6FD0), () {
            Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) =>
                    const ExpenseLedgerScreen(openAddOnStart: true)));
          }),
          tile(Icons.autorenew_rounded, 'تجديد اشتراك',
              'افتح المشتركين القريبين من الانتهاء', SemanticColors.of(context).warn,
              () => _showSubscribersTab(filter: 'nearEnd', sort: 'nearEnd')),
          tile(Icons.people_alt_rounded, 'بحث عن مشترك',
              'ابحث وافتح بطاقته', cs.primary, () {
            Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => GlobalSearchScreen(settingsTools: _settingsTools(context))));
          }),
        ]),
      ),
    );
  }

  Widget _drawer(BuildContext context) {
    final state = AppState.i;
    final gateway = MilanoConnect.i;
    final colors = Theme.of(context).colorScheme;
    final office = '${state.settings['agentDisplayName'] ?? ''}'.trim();
    final name = office.isEmpty ? 'المكتب' : office;
    final format = DateFormat('dd/MM HH:mm', 'en');
    String checked(DateTime? at) => at == null ? '' : ' · ${format.format(at.toLocal())}';
    Widget title(String text) => Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 10, 16, 2),
      child: Text(text, style: TextStyle(color: colors.primary, fontWeight: FontWeight.bold)),
    );
    Widget item(String label, IconData icon, WidgetBuilder open) =>
      _drawerTile(label, icon, colors.primary, () {
        final navigator = Navigator.of(context);
        navigator.pop();
        navigator.push(MaterialPageRoute<void>(builder: open));
      });
    return Drawer(child: SafeArea(child: ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        ListTile(
          title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: const Text('MILANO FTTH Manager'),
          onTap: () => _editAgentName(context, name),
          trailing: IconButton(
            tooltip: 'تبديل الوضع الليلي والنهاري',
            icon: const Icon(Icons.brightness_6_outlined),
            onPressed: () => state.setSetting('themeMode',
              Theme.of(context).brightness == Brightness.dark ? 'light' : 'dark'),
          ),
        ),
        ListenableBuilder(listenable: Listenable.merge([state, gateway]), builder: (context, _) {
          final portal = state.partnerId == null ? 'غير مربوط'
              : state.lastSyncFailed ? 'غير متصل'
              : state.lastRefreshAt == null ? 'غير معروف' : 'متصل';
          final server = !gateway.ready ? 'غير معروف'
              : !gateway.configured ? 'غير مربوط'
              : gateway.lastError != null ? 'غير متصل'
              : gateway.statusAt == null ? 'غير معروف' : 'متصل';
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('المشروع الوطني · $portal${checked(state.lastRefreshAt)}'),
              Text('MILANO Connect · $server${checked(gateway.statusAt)}'),
            ]),
          );
        }),
        title('إدارة العمل'),
        item('مركز الواتساب', Icons.chat_bubble_outline, (_) => const WhatsAppCenterScreen()),
        item('الفاتات FAT', Icons.cell_tower, (_) => const FatMapScreen()),
        item('الصيانة', Icons.build_outlined, (_) => const TicketsScreen()),
        _drawerTile('الملاحظات', Icons.note_alt_outlined, colors.primary, () {
          Navigator.pop(context);
          _showNotes(context);
        }),
        title('الإدارة المالية'),
        item('دفتر المالك والصندوق', Icons.account_balance_outlined, (_) => const SmartFinanceScreen()),
        item('الأرباح والراجع', Icons.attach_money, (_) => const ProfitStatsScreen()),
        item('سجل المصروفات', Icons.account_balance_wallet_outlined, (_) => const ExpenseLedgerScreen()),
        item('سجل العمليات المحلية', Icons.receipt_long_outlined, (_) => const OperationsLogScreen()),
        title('النظام'),
        item('ربط حساب المشروع الوطني', Icons.link, (_) => const LinkPanelScreen()),
        _drawerTile('الإعدادات', Icons.settings_outlined, colors.primary, () {
          Navigator.pop(context);
          _selectTab(4);
        }),
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 12),
          child: Text('الإصدار $appVersion', style: TextStyle(color: colors.onSurfaceVariant)),
        ),
      ],
    )));
  }

  List<SettingsTool> _settingsTools(
          BuildContext context) =>
      [
        (
          title: 'تشخيص المزامنة',
          icon: Icons.speed_rounded,
          onTap: () => showDialog<void>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('تشخيص المزامنة'),
                  content: SingleChildScrollView(
                      child: Text(SyncStats.report(),
                          style: const TextStyle(height: 1.7))),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('إغلاق')),
                  ],
                ),
              )
        ),
        (
          title: 'استيراد من إكسل',
          icon: Icons.file_upload_outlined,
          onTap: () => _importExcel(context)
        ),
        (
          title: 'تصدير إلى إكسل',
          icon: Icons.file_download_outlined,
          onTap: () => _exportExcel(context)
        ),
        (
          title: 'سياسة الخصوصية',
          icon: Icons.privacy_tip_outlined,
          onTap: () => _showInfo(context, 'سياسة الخصوصية',
              'تُحفظ بيانات المشتركين والحركات والإعدادات محلياً على جهازك. تُستخدم بيانات حساب المشروع الوطني للاتصال بالبوابة عند طلب التحديث، ولا تُضمّن كلمات المرور أو رموز الدخول في ملف النسخة الاحتياطية.')
        ),
        (
          title: 'شروط الاستخدام',
          icon: Icons.gavel_rounded,
          onTap: () => _showInfo(context, 'شروط الاستخدام',
              'استخدم التطبيق لإدارة بيانات حسابك واشتراكاتك المصرح لك بإدارتها. راجع تفاصيل العمليات قبل اعتمادها، واحتفظ بنسخة احتياطية من بياناتك.')
        ),
        (
          title: 'تواصل معنا',
          icon: Icons.support_agent_rounded,
          onTap: () => _showInfo(context, 'تواصل معنا',
              'للدعم، أضف رقم المكتب من إعدادات الطباعة حتى يظهر ضمن إيصالاتك.')
        ),
        (
          title: 'الأسئلة الشائعة',
          icon: Icons.help_outline_rounded,
          onTap: () => _showInfo(context, 'الأسئلة الشائعة',
              '• ربط البوابة: من القائمة اختر ربط حساب المشروع الوطني.\n• الباك اب: من الإعدادات ثم النسخ والاستعادة.\n• بيانات الدخول: تُحفظ بأمان على الجهاز ولا تدخل في ملف النسخة الاحتياطية.\n• التحديث: اسحب قائمة المشتركين للأسفل.')
        ),
        (
          title: 'حذف الحساب',
          icon: Icons.person_remove_alt_1_outlined,
          onTap: () => _confirmDeleteLocalAccount(context)
        ),
      ];

  Future<void> _editAgentName(BuildContext context, String currentName) async {
    final controller = TextEditingController(text: currentName);
    final result = await showDialogThroughTransition<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('تعديل اسم المستخدم'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textAlign: TextAlign.right,
          textInputAction: TextInputAction.done,
          onSubmitted: (value) => Navigator.pop(dialogContext, value.trim()),
          decoration: const InputDecoration(labelText: 'اسم الوكيل'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('إلغاء'),
          ),
          TextButton(
            onPressed: () =>
                Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    controller.dispose();
    final name = result?.trim() ?? '';
    if (name.isNotEmpty) {
      await AppState.i.setSetting('agentDisplayName', name);
    } else if (result != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('اكتب اسم الوكيل قبل الحفظ')),
      );
    }
  }

  Future<void> _confirmDeleteLocalAccount(BuildContext context) async {
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('حذف حساب الدخول المحلي؟'),
        content: const Text(
          'سيُحذف اسم المستخدم وكلمة المرور المحفوظان لهذا الجهاز، ثم تعود إلى شاشة إنشاء حساب محلي. بيانات المشتركين وسجل العمليات والباك اب تبقى محفوظة.',
          textAlign: TextAlign.right,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('إلغاء'),
          ),
          FilledButton.tonal(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('حذف حساب الدخول'),
          ),
        ],
      ),
    );
    if (approved == true) {
      await LocalAuthService.instance.deleteLocalAccount();
    }
  }





  void _showNotes(BuildContext context) {
    Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => NotesScreen(
          onNavigate: (index) {
            Navigator.pop(context);
            _selectTab(index);
          },
        ),
      ),
    );
  }

  Future<void> _exportExcel(BuildContext context) async {
    try {
      final book = xl.Excel.createExcel();
      final sheet = book['المشتركون'];
      sheet.appendRow(const [
        'firstname',
        'username',
        'expiration',
        'profile',
        'phone',
        'amount',
        'debt',
      ].map(xl.TextCellValue.new).toList());
      for (final item in AppState.i.subs) {
        final customer = item['customer'];
        final bundle = item['bundle'];
        final id = ((item['self'] as Map?)?['id'] ?? '').toString();
        final username = '${item['username'] ?? ''}';
        sheet.appendRow([
          xl.TextCellValue(
              '${(customer as Map?)?['displayValue'] ?? username}'),
          xl.TextCellValue(username),
          xl.TextCellValue('${item['expires'] ?? ''}'),
          xl.TextCellValue(bundle is Map
              ? '${bundle['displayValue'] ?? bundle['name'] ?? ''}'
              : '$bundle'),
          xl.TextCellValue('${item['localPhone'] ?? ''}'),
          xl.TextCellValue('${item['localPrice'] ?? 0}'),
          xl.TextCellValue('${AppState.i.debtFor(id, username: username)}'),
        ]);
      }
      for (final item in AppState.i.unmatchedCustomers) {
        sheet.appendRow([
          xl.TextCellValue('${item['name'] ?? ''}'),
          xl.TextCellValue('${item['username'] ?? item['user'] ?? ''}'),
          xl.TextCellValue(
              '${item['renewalDate'] ?? item['expiryDate'] ?? ''}'),
          xl.TextCellValue(
              '${item['subscriptionName'] ?? item['package'] ?? ''}'),
          xl.TextCellValue('${item['phone'] ?? item['line'] ?? ''}'),
          xl.TextCellValue('${item['price'] ?? 0}'),
          xl.TextCellValue('${AppState.i.debtForCustomer(item)}'),
        ]);
      }
      final bytes = book.encode();
      if (bytes == null) throw const FormatException('ما نجح تجهيز ملف إكسل');
      final saved = await FilePicker.saveFile(
        fileName:
            'المشتركون-${DateFormat('yyyy-MM-dd').format(DateTime.now())}.xlsx',
        bytes: Uint8List.fromList(bytes),
        type: FileType.custom,
        allowedExtensions: const ['xlsx'],
        dialogTitle: 'تصدير المشتركين إلى إكسل',
      );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(saved == null ? 'أُلغي التصدير' : 'تم حفظ ملف إكسل'),
        ));
      }
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('ما نجح تصدير إكسل: $error')),
        );
      }
    }
  }

  Future<void> _importExcel(BuildContext context) async {
    try {
      final picked = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['xlsx'],
        dialogTitle: 'اختر ملف المشتركين Excel',
        withData: true,
      );
      if (picked == null || picked.files.isEmpty) return;
      final bytes = picked.files.single.bytes;
      if (bytes == null) {
        throw const FormatException('ما نجح قراءة ملف Excel المحدد');
      }
      final book = xl.Excel.decodeBytes(bytes);
      if (book.tables.isEmpty) {
        throw const FormatException('الملف لا يحتوي ورقة بيانات');
      }
      final sheet = book.tables.values.first;
      final rows = sheet.rows;
      if (rows.length < 2) {
        throw const FormatException('ماكو صفوف مشتركين في الملف');
      }
      final headers = rows.first
          .map((cell) => '${cell?.value ?? ''}'.trim().toLowerCase())
          .toList();
      final required = const [
        'firstname',
        'username',
        'expiration',
        'profile',
        'phone',
      ];
      final indexes = <String, int>{};
      for (final name in required) {
        final index = headers.indexOf(name);
        if (index < 0) {
          throw FormatException('العمود المطلوب غير موجود: $name');
        }
        indexes[name] = index;
      }
      String cellValue(List<xl.Data?> row, String key) {
        final index = indexes[key]!;
        return index < row.length ? '${row[index]?.value ?? ''}'.trim() : '';
      }

      final imported = <Map<String, dynamic>>[];
      var skipped = 0;
      for (final row in rows.skip(1)) {
        final name = cellValue(row, 'firstname');
        if (name.isEmpty) continue;
        final expiry = _parseExcelDate(cellValue(row, 'expiration'));
        if (expiry == null) {
          skipped++;
          continue;
        }
        final profile = cellValue(row, 'profile');
        final username = cellValue(row, 'username');
        imported.add({
          'id': DateTime.now().microsecondsSinceEpoch.toString() +
              imported.length.toString(),
          'name': name,
          'phone': cellValue(row, 'phone'),
          'username': username,
          'profile': profile,
          'subscriptionName': profile,
          'package': profile,
          'activationDate': DateFormat('yyyy-MM-dd').format(DateTime.now()),
          'renewalDate': DateFormat('yyyy-MM-dd').format(expiry),
          'status': expiry.isBefore(DateTime.now()) ? 'expired' : 'active',
          'price': 0,
          'openingDebt': 0,
        });
      }
      final count = await AppState.i.importLocalCustomers(imported);
      if (context.mounted) {
        _showInfo(
          context,
          'اكتمل استيراد إكسل',
          'أُضيف $count مشترك محلي. الصفوف المتجاوزة بسبب تاريخ انتهاء غير صالح: $skipped.',
        );
      }
    } on FormatException catch (error) {
      if (context.mounted)
        _showInfo(context, 'ما نجح استيراد إكسل', error.message);
    } catch (_) {
      if (context.mounted) {
        _showInfo(context, 'ما نجح استيراد إكسل',
            'تحقق من أن الملف بصيغة .xlsx وأن الأعمدة هي firstname, username, expiration, profile, phone.');
      }
    }
  }

  DateTime? _parseExcelDate(String value) {
    var normalized = value.trim();
    const arabic = '٠١٢٣٤٥٦٧٨٩';
    for (var index = 0; index < arabic.length; index++) {
      normalized = normalized.replaceAll(arabic[index], '$index');
    }
    final direct = DateTime.tryParse(normalized);
    if (direct != null) return direct;
    for (final pattern in ['dd/MM/yyyy', 'd/M/yyyy', 'MM/dd/yyyy']) {
      try {
        return DateFormat(pattern, 'en').parseStrict(normalized);
      } on FormatException {
        continue;
      }
    }
    return null;
  }

  void _showInfo(BuildContext context, String title, String message) =>
      showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(title),
          content: Text(message, textAlign: TextAlign.right),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('إغلاق'),
            ),
          ],
        ),
      );

  Widget _drawerTile(
    String title,
    IconData icon,
    Color color,
    VoidCallback onTap, {
    bool selected = false,
  }) =>
      ListTile(
        minVerticalPadding: 8,
        selected: selected,
        selectedTileColor: color.withOpacity(.07),
        title: Text(title, textAlign: TextAlign.right),
        leading: Container(
          width: 43,
          height: 43,
          decoration: BoxDecoration(
            color: color.withOpacity(.13),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Icon(icon, color: color),
        ),
        trailing: Icon(Icons.chevron_left_rounded,
            color: Theme.of(context).colorScheme.onSurfaceVariant),
        onTap: onTap,
      );


}

/// شاشة المديونين: تذكير واتساب أو تسجيل واصل جماعي (فقط لمن عليهم دين).
enum DebtorsMode { reminder, payment }

class DebtorsScreen extends StatefulWidget {
  final DebtorsMode mode;
  const DebtorsScreen({super.key, required this.mode});
  @override
  State<DebtorsScreen> createState() => _DebtorsScreenState();
}

class _DebtorsScreenState extends State<DebtorsScreen> {
  static const _reminderDefault =
      'تحية طيبة عزيزي {name}، دينك المتبقي {debt} د.ع، يرجى التسديد. سعر اشتراكك {subscription} وينتهي بتاريخ {date}.';
  static const _paymentDefault =
      'تحية طيبة عزيزي {name}، تم استلام دفعتك ({debt} د.ع). شكراً لك.';
  final _search = TextEditingController();
  late final TextEditingController _message;
  late List<Map<String, dynamic>> _all;
  final Set<String> _selected = {};
  List<Map<String, dynamic>> _queue = [];
  int _qi = 0;
  bool _openMessageAfterPay = true;
  bool _savingPayments = false;

  bool get _isPay => widget.mode == DebtorsMode.payment;
  String get _templateKey =>
      _isPay ? 'paymentBulkTemplate' : 'debtReminderBulkTemplate';
  final _fmt = NumberFormat('#,###', 'en');

  @override
  void initState() {
    super.initState();
    _all = _whatsappRecipients()
        .where((r) => _localAmount(r['debt']) > 0)
        .toList()
      ..sort((a, b) =>
          _localAmount(b['debt']).compareTo(_localAmount(a['debt'])));
    if (!_isPay) _selected.addAll(_all.map((r) => '${r['id']}'));
    _message = TextEditingController(
        text:
            '${AppState.i.settings[_templateKey] ?? (_isPay ? _paymentDefault : _reminderDefault)}');
    _search.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _search.dispose();
    _message.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> get _visible {
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return _all;
    return _all
        .where((r) => '${r['name']} ${r['phone']} ${r['username']}'
            .toLowerCase()
            .contains(q))
        .toList();
  }

  List<Map<String, dynamic>> get _chosen =>
      _all.where((r) => _selected.contains('${r['id']}')).toList();

  double get _total =>
      _chosen.fold<double>(0, (s, r) => s + _localAmount(r['debt']));

  String _render(Map<String, dynamic> r) => _message.text
      .replaceAll('{name}', '${r['name']}')
      .replaceAll('{phone}', '${r['phone']}')
      .replaceAll('{debt}', _fmt.format(_localAmount(r['debt'])))
      .replaceAll(
          '{subscription}', _fmt.format(_localAmount(r['subscriptionAmount'])))
      .replaceAll('{date}', _messageDate(r['endDate']));

  Future<void> _openCurrent() async {
    while (_qi < _queue.length) {
      final r = _queue[_qi];
      final number = _whatsappNumber('${r['phone']}');
      if (number.length < 10) {
        _qi++;
        continue;
      }
      final ok = await launchUrl(
        Uri.parse('https://wa.me/$number?text=${Uri.encodeComponent(_render(r))}'),
        mode: LaunchMode.externalApplication,
      );
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('ما نجح فتح واتساب على هذا الجهاز')));
      }
      if (mounted) setState(() {});
      return;
    }
    if (mounted) {
      setState(() => _queue = []);
      unawaited(showSuccessCheck(context, 'انتهت الرسائل'));
      // بعد تسجيل الواصل وإرسال الرسائل نرجع للقائمة الرئيسية
      if (_isPay) Navigator.of(context).maybePop();
    }
  }

  Future<void> _startQueue(List<Map<String, dynamic>> rows) async {
    await AppState.i.setSetting(_templateKey, _message.text);
    _queue = rows;
    _qi = 0;
    await _openCurrent();
  }

  Future<void> _next() async {
    _qi++;
    await _openCurrent();
  }

  Future<void> _pay() async {
    if (_savingPayments) return;
    setState(() => _savingPayments = true);
    try {
      await _confirmPayments();
    } finally {
      if (mounted) setState(() => _savingPayments = false);
    }
  }

  Future<void> _confirmPayments() async {
    final rows = _chosen;
    if (rows.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('تأكيد تسجيل الواصل'),
        content: Text(
            'سيُسجَّل كامل الدين لـ ${rows.length} مشترك بمجموع ${_fmt.format(_total)} د.ع.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('إلغاء')),
          FilledButton(
              onPressed: () {
                if (ModalRoute.of(c)?.isCurrent == true) Navigator.pop(c, true);
              },
              child: const Text('تسجيل')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final batchId = FinanceIds.next();
    final receipts = [
      for (final r in rows)
        (
          id: '${r['id']}',
          amount: _localAmount(r['debt']),
          username: r['username']?.toString(),
        ),
    ];
    if (!await saveConfirmedFinanceOperation(
        context, () => AppState.i.addFullPayments(batchId, receipts))) return;
    if (!mounted) return;
    await showSuccessCheck(context, 'تم تسجيل ${rows.length} دفعة');
    if (!mounted) return;
    setState(() {
      _all.removeWhere(rows.contains);
      _selected.clear();
    });
    if (_openMessageAfterPay && opensPhoneForOperation(AppState.i.settings)) {
      final route = operationDelivery(AppState.i.settings);
      final manualRows = route == OperationDelivery.legacy
          ? rows.where((row) => !MilanoConnect.i.handlesAutomatically('${row['id']}', 'debtPaid')).toList()
          : rows;
      if (manualRows.isNotEmpty) await _startQueue(manualRows);
      // مشترك واحد: بعد فتح واتساب نرجع للقائمة مباشرة (بدل البقاء هنا)
      if (mounted && rows.length == 1) Navigator.of(context).maybePop();
    } else {
      if (mounted) Navigator.of(context).maybePop();
    }
  }

  void _copyCsv() {
    final b = StringBuffer('الاسم,الهاتف,الدين\n');
    for (final r in _chosen) {
      b.writeln(
          '${r['name']},${r['phone']},${_localAmount(r['debt']).toStringAsFixed(0)}');
    }
    Clipboard.setData(ClipboardData(text: b.toString()));
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('نُسخ CSV إلى الحافظة')));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final visible = _visible;
    final allShown =
        visible.isNotEmpty && visible.every((r) => _selected.contains('${r['id']}'));
    final queueActive = _queue.isNotEmpty && _qi < _queue.length;
    return Scaffold(
      appBar: AppBar(
        title: Text(_isPay ? 'تسجيل واصل لأصحاب الديون' : 'رسائل الديون'),
        centerTitle: true,
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
          child: TextField(
            controller: _search,
            decoration: InputDecoration(
              hintText: 'ابحث بالاسم أو الهاتف أو الاشتراك',
              prefixIcon: const Icon(Icons.search_rounded),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
            ),
          ),
        ),
        CheckboxListTile(
          value: allShown,
          onChanged: (v) => setState(() {
            final ids = visible.map((r) => '${r['id']}');
            if (v == true) {
              _selected.addAll(ids);
            } else {
              _selected.removeAll(ids);
            }
          }),
          title: Text('تحديد الكل الظاهر (${visible.length})',
              style: const TextStyle(fontWeight: FontWeight.w800)),
          controlAffinity: ListTileControlAffinity.leading,
        ),
        Expanded(
          child: visible.isEmpty
              ? const Center(child: Text('ماكو مشتركون مديونون'))
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  itemCount: visible.length,
                  itemBuilder: (_, i) {
                    final r = visible[i];
                    final id = '${r['id']}';
                    return FadeSlideIn(
                      index: i < 8 ? i : 8,
                      child: Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: CheckboxListTile(
                          value: _selected.contains(id),
                          onChanged: (v) => setState(() =>
                              v == true ? _selected.add(id) : _selected.remove(id)),
                          controlAffinity: ListTileControlAffinity.leading,
                          title: Text('${r['name']}',
                              style:
                                  const TextStyle(fontWeight: FontWeight.w800)),
                          subtitle: Text('${r['phone']}'),
                          secondary: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text('${_fmt.format(_localAmount(r['debt']))} د.ع',
                                  style: TextStyle(
                                      color: SemanticColors.of(context).bad,
                                      fontWeight: FontWeight.w900)),
                              const Text('الدين المتبقي',
                                  style: TextStyle(fontSize: 11)),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
          decoration: BoxDecoration(
              color: scheme.surface,
              border: Border(top: BorderSide(color: scheme.outlineVariant))),
          child: SafeArea(
            top: false,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Row(children: [
                Text('المحددون: ${_selected.length}',
                    style: const TextStyle(fontWeight: FontWeight.w800)),
                const Spacer(),
                Text('المجموع: ${_fmt.format(_total)} د.ع',
                    style: TextStyle(
                        color: SemanticColors.of(context).bad, fontWeight: FontWeight.w900)),
              ]),
              const SizedBox(height: 6),
              TextField(
                controller: _message,
                minLines: 2,
                maxLines: 3,
                decoration: InputDecoration(
                  labelText: _isPay ? 'رسالة تأكيد استلام الدفعة' : 'نص الرسالة',
                  helperText:
                      '{name} {phone} {debt} {subscription} سعر الاشتراك {date} الانتهاء',
                  border:
                      OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                ),
              ),
              if (_isPay)
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: _openMessageAfterPay,
                  onChanged: (v) => setState(() => _openMessageAfterPay = v),
                  title: const Text('فتح رسالة تأكيد الاستلام لكل مشترك بعد التسجيل'),
                ),
              const SizedBox(height: 8),
              if (queueActive)
                Row(children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _next,
                      icon: const Icon(Icons.skip_next_rounded),
                      label: Text(
                          'التالي (${_qi + 1}/${_queue.length}) — ${_queue[_qi]['name']}'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                      onPressed: () => setState(() => _queue = []),
                      child: const Text('إيقاف')),
                ])
              else
                Row(children: [
                  Expanded(
                    flex: 2,
                    child: FilledButton.icon(
                      onPressed: _selected.isEmpty || _savingPayments
                          ? null
                          : _isPay
                              ? _pay
                              : () => _startQueue(_chosen),
                      icon: Icon(_isPay ? Icons.south_rounded : Icons.chat_rounded),
                      label: Text(_isPay
                          ? 'تسجيل الواصل للمحدد (${_selected.length})'
                          : 'فتح واتساب للمحدد (${_selected.length})'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton(
                        onPressed: _selected.isEmpty ? null : _copyCsv,
                        child: const Text('نسخ CSV')),
                  ),
                ]),
            ]),
          ),
        ),
      ]),
    );
  }
}
