import 'package:flutter/material.dart';
import '../core/i18n.dart';
import 'package:intl/intl.dart';

import '../models/subscriber.dart';
import '../services/app_state.dart';
import '../services/finance/finance_ids.dart';
import '../services/finance/finance_engine.dart';
import '../services/finance/finance_time.dart';
import '../services/smart/debt_service_policy.dart';
import '../services/smart/smart_index.dart';
import 'shell.dart';
import 'subscriber_detail_screen.dart';

class DebtControlScreen extends StatefulWidget {
  const DebtControlScreen({super.key, this.state});
  final AppState? state;

  @override
  State<DebtControlScreen> createState() => _DebtControlScreenState();
}

class _DebtControlScreenState extends State<DebtControlScreen> {
  static final _inFlight = <String>{};
  final _selected = <String>{};
  int _minimumAge = 0;
  bool _oldestFirst = false;
  final _ages = <String, int?>{};
  Object? _ageVersion;

  var _statusFilter = 'all';
  var _running = false;
  var _cancelled = false;
  String? _progress;
  AppState get _state => widget.state ?? AppState.i;
  Map<String, dynamic> _read(String key) =>
      Map<String, dynamic>.of(_state.settings[key] is Map
          ? Map<String, dynamic>.from(_state.settings[key] as Map)
          : {});

  bool _exempt(String id) => DebtServicePolicy.exempt(
      _read(debtServiceExceptions)[id], DateTime.now());

  DateTime? _expiry(Subscriber sub) =>
      BaghdadTime.parse(sub.raw['expires'])?.subtract(BaghdadTime.offset);

  bool _fresh() {
    final at = _state.lastRefreshAt;
    return _state.partnerId != null &&
        !_state.lastSyncFailed &&
        at != null &&
        DateTime.now().difference(at) <= const Duration(minutes: 15);
  }

  Future<void> _editException(Subscriber sub) async {
    if (sub.portalId.isEmpty) return;
    final current = _read(debtServiceExceptions)[sub.portalId];
    final result = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (_) => _ExceptionDialog(current: current),
    );
    if (!mounted || result == null) return;
    final updated = _read(debtServiceExceptions);
    if (result.isEmpty) {
      updated.remove(sub.portalId);
    } else {
      updated[sub.portalId] = result;
    }
    await _state.setSetting(debtServiceExceptions, updated);
  }

  int? _age(Subscriber sub) {
    final finance = _state.finance;
    final today = BaghdadTime.startOfDay(BaghdadTime.nowWall());
    final revision = (finance, today);
    if (revision != _ageVersion) {
      _ageVersion = revision;
      _ages.clear();
    }
    return _ages.putIfAbsent(sub.id, () {
      if (sub.debt <= 0) return null;
      var outstanding = sub.debt;
      for (final charge in finance.query(
          subject: sub.portalId.isEmpty ? sub.id : sub.portalId,
          kinds: const {FinKind.charge})) {
        final at = charge.wall;
        if (at == null || charge.amount <= 0) continue;
        outstanding -= charge.amount;
        if (outstanding <= 0.0001)
          return today.difference(BaghdadTime.startOfDay(at)).inDays;
      }
      return null;
    });
  }

  bool _trusted(Subscriber sub) {
    final self = sub.raw['self'];
    return self is Map &&
        sub.portalId.isNotEmpty &&
        '${self['id']}' == sub.portalId &&
        sub.customerId.isNotEmpty;
  }

  bool _eligible(Subscriber sub,
          {required bool resume, required bool? suspended}) =>
      _trusted(sub) &&
      !_read(debtServicePending).containsKey(sub.portalId) &&
      (resume || _minimumAge == 0 || (_age(sub) ?? -1) >= _minimumAge) &&
      DebtServicePolicy.canChange(
        now: DateTime.now(),
        expiry: _expiry(sub),
        suspended: suspended,
        resume: resume,
        stoppedForDebt: _read(debtServiceStops).containsKey(sub.portalId),
        exempted: _exempt(sub.portalId),
        remaining: _state.debtFor(sub.portalId, username: sub.username),
      );

  Future<void> _run(List<Subscriber> rows, {required bool resume}) async {
    if (_running || rows.isEmpty) return;
    if (!_fresh()) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content:
                Text(Tr.t('زامن المشروع الوطني لتأكيد حداثة البيانات قبل التنفيذ'))),
      );
      return;
    }
    final count = rows
        .where((s) => _eligible(s, resume: resume, suspended: s.suspended))
        .length;
    if (count == 0) return;
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
              title: Text(resume
                  ? 'تأكيد استئناف الخدمات'
                  : 'تأكيد إيقاف الخدمات بسبب الدين'),
              content: Text(
                  Tr.p('المحددون {0} · المرشحون {1} · المستثنون {2}', [rows.length, count, rows.where((s) => _exempt(s.portalId)).length]) +
                  Tr.p('\nالموقوفون مسجلاً {0} · المنتهون {1}', [rows.where((s) => s.suspended).length, rows.where((s) => _expiry(s)?.isAfter(DateTime.now()) == false).length]) +
                  Tr.p('\nوقت انتهاء غير معروف {0}', [rows.where((s) => _expiry(s) == null).length]) +
                  Tr.p('\nدين المرشحين {0} د.ع', [NumberFormat.decimalPattern('en').format(rows.where((s) => _eligible(s, resume: resume, suspended: s.suspended)).fold<double>(0, (sum, s) => sum + s.debt))]) +
                  Tr.t('\nتُقرأ الحالة من البوابة مجدداً قبل كل طلب.')),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(dialog),
                    child: Text(Tr.t('إلغاء'))),
                FilledButton(
                    onPressed: () => Navigator.pop(dialog, true),
                    child: Text(Tr.t('تأكيد التنفيذ'))),
              ],
            ));
    if (!mounted || confirmed != true || _running) return;
    setState(() {
      _running = true;
      _cancelled = false;
    });
    var done = 0, failed = 0, skipped = 0;
    final ids =
        rows.map((s) => s.portalId).where((id) => id.isNotEmpty).toSet();
    try {
      for (final id in ids) {
        if (!mounted || _cancelled) break;
        final sub = SmartIndex.of(_state)
            .rows
            .where((r) => r.sub.portalId == id)
            .firstOrNull
            ?.sub;
        if (!_fresh() || sub == null || sub.customerId.isEmpty) {
          skipped++;
          continue;
        }
        if (!_inFlight.add(id)) {
          skipped++;
          continue;
        }
        try {
          final api = _state.api;
          final prior = await api.subscriptionSuspended(id, sub.customerId);
          if (!mounted || _cancelled) break;
          final freshSub = SmartIndex.of(_state)
              .rows
              .where((r) => r.sub.portalId == id)
              .firstOrNull
              ?.sub;
          if (!_fresh() ||
              freshSub == null ||
              freshSub.customerId != sub.customerId ||
              !_eligible(freshSub, resume: resume, suspended: prior)) {
            skipped++;
            continue;
          }
          final opId = FinanceIds.next();
          Future<void> finishIntent() async {
            final pending = _read(debtServicePending)..remove(id);
            await _state.setSetting(debtServicePending, pending);
          }

          final pending = _read(debtServicePending);
          pending[id] = {
            'opId': opId,
            'resume': resume,
            'at': DateTime.now().toUtc().toIso8601String()
          };
          await _state.setSetting(debtServicePending, pending);
          if (!mounted ||
              _cancelled ||
              !_fresh() ||
              (!resume &&
                  (_exempt(id) ||
                      _state.debtFor(id, username: sub.username) <= 0))) {
            await finishIntent();
            skipped++;
            continue;
          }
          if (resume) {
            await api.unsuspendSubscription(id);
          } else {
            await api.suspendSubscription(id);
          }
          final verified = await api.subscriptionSuspended(id, sub.customerId);
          if (verified != !resume) {
            failed++;
            continue;
          }
          final stops = _read(debtServiceStops);
          if (resume) {
            stops.remove(id);
          } else {
            stops[id] = {
              'opId': opId,
              'at': DateTime.now().toUtc().toIso8601String(),
              'reason': 'debt'
            };
          }
          await _state.setSetting(debtServiceStops, stops);
          await _state.setSubscriptionSuspended(id, !resume,
              logName: sub.name, confirmedOperationId: opId);
          await finishIntent();
          done++;
        } catch (_) {
          failed++;
        } finally {
          _inFlight.remove(id);
          if (mounted)
            setState(() => _progress =
                Tr.p('نجح {0} · تعذّر أو لم يتأكد {1} · مستبعد {2} · متبقٍ {3}', [done, failed, skipped, ids.length - done - failed - skipped]));
        }
      }
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: _state,
      builder: (context, _) {
        final index = SmartIndex.of(_state);
        final stopped = _read(debtServiceStops);
        final byId = <String, Subscriber>{
          for (final row in index.rows)
            if (row.sub.debt > 0 || stopped.containsKey(row.sub.portalId))
              row.sub.id: row.sub,
        };
        final rows = byId.values.toList()
          ..sort((a, b) => _oldestFirst
              ? (_age(b) ?? -1).compareTo(_age(a) ?? -1)
              : b.debt.compareTo(a.debt));
        final debts = rows.where((s) => s.debt > 0);
        final money = NumberFormat.decimalPattern('en');
        final visible = rows
            .where((s) => switch (_statusFilter) {
                  'late' => (_age(s) ?? -1) >= 10,
                  'active' => !s.suspended && s.debt > 0,
                  'stopped' => s.suspended && stopped.containsKey(s.portalId),
                  'except' => _exempt(s.portalId),
                  _ => s.debt > 0 || s.suspended,
                })
            .toList();
        final selected =
            visible.where((s) => _selected.contains(s.id)).toList();
        return Scaffold(
          appBar: AppBar(title: Text(Tr.t('إدارة المديونين')), actions: [
            IconButton(
                tooltip: Tr.t('تسجيل تسديد'),
                icon: const Icon(Icons.payments_outlined),
                onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                        builder: (_) =>
                            const DebtorsScreen(mode: DebtorsMode.payment)))),
          ]),
          body: Column(children: [
            Text(
                Tr.p('{0} مدين · {1} د.ع', [debts.length, money.format(debts.fold<double>(0, (a, s) => a + s.debt))])),
            Text(
                Tr.p('{0} موقوف بسبب الدين · {1} مستثنى', [rows.where((s) => s.suspended && stopped.containsKey(s.portalId)).length, rows.where((s) => _exempt(s.portalId)).length])),
            Wrap(spacing: 6, children: [
              for (final (id, label) in [
                ('all', 'الكل'),
                ('active', 'خدمة مفعّلة'),
                ('stopped', 'موقوفة بسبب الدين'),
                ('except', 'المستثنون'),
                ('late', 'ديون قديمة')
              ])
                ChoiceChip(
                    label: Text(label),
                    selected: _statusFilter == id,
                    onSelected: _running
                        ? null
                        : (_) => setState(() => _statusFilter = id)),
            ]),
            Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton(
                      onPressed: _running
                          ? null
                          : () => setState(() => _oldestFirst = !_oldestFirst),
                      child: Text(
                          _oldestFirst ? 'الأقدم أولاً' : 'أعلى مبلغ أولاً')),
                  Text(Tr.t('عمر الدين المطلوب للإيقاف')),
                  DropdownButton<int>(
                      value: _minimumAge,
                      items: [
                        for (final days in [0, 7, 10, 15, 30])
                          DropdownMenuItem(
                              value: days,
                              child: Text(days == 0 ? 'أي عمر' : Tr.p('{0} أيام', [days])))
                      ],
                      onChanged: _running
                          ? null
                          : (days) => setState(() => _minimumAge = days ?? 0)),
                ]),
            if (_progress case final String progress) Text(progress),
            if (_running)
              TextButton(
                  onPressed: () => _cancelled = true,
                  child: Text(Tr.t('إيقاف الطلبات المتبقية'))),
            if (!_running)
              Wrap(children: [
                TextButton(
                    onPressed: () => setState(
                        () => _selected.addAll(visible.map((s) => s.id))),
                    child: Text(Tr.t('تحديد النتائج'))),
                TextButton(
                    onPressed: selected.isEmpty
                        ? null
                        : () => _run(selected, resume: false),
                    child: Text(Tr.t('إيقاف المحددين'))),
                TextButton(
                    onPressed: selected.isEmpty
                        ? null
                        : () => _run(selected, resume: true),
                    child: Text(Tr.t('استئناف المحددين'))),
              ]),
            Expanded(
                child: visible.isEmpty
                    ? Center(child: Text(Tr.t('لا توجد نتائج')))
                    : ListView.builder(
                        itemCount: visible.length,
                        itemBuilder: (context, i) {
                          final sub = visible[i];
                          final age = _age(sub);
                          final pending = _read(debtServicePending)
                              .containsKey(sub.portalId);
                          return ListTile(
                            key: ValueKey(sub.id),
                            leading: Checkbox(
                                value: _selected.contains(sub.id),
                                onChanged: _running
                                    ? null
                                    : (on) => setState(() => on == true
                                        ? _selected.add(sub.id)
                                        : _selected.remove(sub.id))),
                            title: Text(sub.name),
                            subtitle: Text(
                                Tr.p('{0} د.ع · {1}{2}', [money.format(sub.debt), sub.suspended ? Tr.t('خدمة موقوفة') : Tr.t('لا يوجد إيقاف مسجّل'), _exempt(sub.portalId) ? Tr.t(' · مستثنى') : '']) +
                                Tr.p('\nعمر الدين: {0}{1}', [age == null ? Tr.t('غير مؤكد') : Tr.p('{0} أيام', [age]), pending ? Tr.t(' · نتيجة خدمة تحتاج مراجعة') : ''])),
                            trailing: IconButton(
                                tooltip: Tr.t('استثناء الإيقاف'),
                                icon: const Icon(Icons.shield_outlined),
                                onPressed: _running || sub.portalId.isEmpty
                                    ? null
                                    : () => _editException(sub)),
                            onTap: _running
                                ? null
                                : () => Navigator.push(
                                    context,
                                    MaterialPageRoute<void>(
                                        builder: (_) =>
                                            SubscriberDetailScreen(sub: sub))),
                          );
                        })),
          ]),
        );
      });
}

class _ExceptionDialog extends StatefulWidget {
  const _ExceptionDialog({required this.current});
  final Object? current;
  @override
  State<_ExceptionDialog> createState() => _ExceptionDialogState();
}

class _ExceptionDialogState extends State<_ExceptionDialog> {
  late final _reason = TextEditingController(
      text: widget.current is Map
          ? '${(widget.current as Map)['reason'] ?? ''}'
          : '');
  DateTime? _until;
  bool _invalid = false;

  @override
  void initState() {
    super.initState();
    final map = widget.current;
    if (map is Map) _until = DateTime.tryParse('${map['until']}');
  }

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(Tr.t('استثناء من إيقاف الخدمة بسبب الدين')),
        scrollable: true,
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
              controller: _reason,
              decoration: InputDecoration(
                  labelText: Tr.t('السبب'),
                  errorText: _invalid ? 'أدخل السبب' : null)),
          TextButton(
              onPressed: () async {
                final now = DateTime.now();
                final date = await showDatePicker(
                    context: context,
                    firstDate: now,
                    lastDate: DateTime(now.year + 5));
                if (date != null && mounted) {
                  setState(() => _until =
                      DateTime.utc(date.year, date.month, date.day + 1)
                          .subtract(BaghdadTime.offset));
                }
              },
              child: Text(_until == null
                  ? 'استثناء دائم · اختر تاريخاً لتحديد المدة'
                  : Tr.p('حتى {0}', [DateFormat('dd/MM/yyyy', 'en').format(BaghdadTime.fromInstant(_until!).subtract(const Duration(days: 1)))]))),
          if (_until != null)
            TextButton(
                onPressed: () => setState(() => _until = null),
                child: Text(Tr.t('جعله دائماً'))),
        ]),
        actions: [
          if (widget.current is Map)
            TextButton(
                onPressed: () => Navigator.pop(context, <String, Object?>{}),
                child: Text(Tr.t('إلغاء الاستثناء'))),
          FilledButton(
              onPressed: () {
                if (_reason.text.trim().isEmpty) {
                  setState(() => _invalid = true);
                  return;
                }
                Navigator.pop(context, <String, Object?>{
                  'reason': _reason.text.trim(),
                  'until': _until?.toUtc().toIso8601String(),
                });
              },
              child: Text(Tr.t('حفظ'))),
        ],
      );
}
