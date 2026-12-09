import 'package:flutter/material.dart';
import '../core/i18n.dart';
import 'package:intl/intl.dart';

import '../services/ftth_api.dart';
import '../core/semantic_colors.dart';

enum RenewPayment { debt, paid }

final _fmt = NumberFormat('#,###', 'en');
String _m(num v) => Tr.p('{0} د.ع', [_fmt.format(v.round())]);

/// نافذة تأكيد التجديد/التمديد المباشر. تُرجع طريقة الدفع، أو null عند الإلغاء.
/// السعر يأتي من اللوحة نفسها (calculate-price) ولا يُدخَل يدوياً.
Future<({RenewPayment payment, RenewQuote quote, bool tabadul})?> showDirectRenewDialog(
  BuildContext context, {
  required RenewQuote quote,
  required String name,
  required double? balance,
  required double previousDebt,
  required Future<RenewQuote> Function(int months, Map<String, String>? service)
      requote,
  List<({String id, String type})> plans = const [],
}) =>
    showDialog<({RenewPayment payment, RenewQuote quote, bool tabadul})>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _DirectRenewDialog(
        quote: quote,
        name: name,
        balance: balance,
        previousDebt: previousDebt,
        requote: requote,
        plans: plans,
      ),
    );

class _DirectRenewDialog extends StatefulWidget {
  final RenewQuote quote;
  final String name;
  final double? balance;
  final double previousDebt;
  final Future<RenewQuote> Function(int months, Map<String, String>? service)
      requote;
  final List<({String id, String type})> plans;
  const _DirectRenewDialog({
    required this.plans,
    required this.quote,
    required this.name,
    required this.balance,
    required this.previousDebt,
    required this.requote,
  });

  @override
  State<_DirectRenewDialog> createState() => _DirectRenewDialogState();
}

class _DirectRenewDialogState extends State<_DirectRenewDialog> {
  RenewPayment _payment = RenewPayment.debt;
  bool _tabadul = false; // false = محفظتي، true = بطاقة عبر تبادل
  late RenewQuote _quote = widget.quote;
  Map<String, String>? _service;
  late final String _originalPlanId =
      widget.quote.services.isEmpty ? '' : widget.quote.services.first['value']!;
  bool _loading = false;
  String? _error;

  Future<void> _requote(int months, Map<String, String>? service) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final next = await widget.requote(months, service);
      if (mounted) {
        setState(() {
          _quote = next;
          _service = service;
          if (!_walletEnough) _tabadul = true;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'ما نجح جلب السعر من البوابة، نفّذه من اللوحة');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _changeMonths(int months) async {
    if (months == _quote.commitment) return;
    await _requote(months, _service);
  }

  Future<void> _changePlan(({String id, String type}) p) async {
    final current =
        _quote.services.isEmpty ? '' : _quote.services.first['value'];
    if (p.id == current) return;
    await _requote(
        _quote.commitment, {'value': p.id, 'type': p.type});
  }

  bool get _walletEnough {
    final b = widget.balance;
    return b == null || b >= _quote.total;
  }

  @override
  void initState() {
    super.initState();
    // الرصيد لا يكفي ← تبادل تلقائياً
    _tabadul = !_walletEnough;
  }

  Widget _row(String label, String value, {Color? color}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label,
                style: TextStyle(
                    fontSize: 13,
                    color: Theme.of(context).colorScheme.onSurfaceVariant)),
            Text(value,
                style: TextStyle(
                    fontSize: 13.5, fontWeight: FontWeight.w700, color: color)),
          ],
        ),
      );

  Widget _label(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(2, 12, 2, 6),
        child: Text(t,
            style: TextStyle(
                fontSize: 12.5,
                color: Theme.of(context).colorScheme.onSurfaceVariant)),
      );

  Widget _payCard({
    required IconData icon,
    required String title,
    required String sub,
    required bool selected,
    required bool enabled,
    Color? subColor,
    required VoidCallback onTap,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Expanded(
      child: Opacity(
        opacity: enabled ? 1 : .55,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: enabled ? onTap : null,
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                  color: selected ? cs.primary : cs.outlineVariant,
                  width: selected ? 2 : 1),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(icon, size: 18, color: selected ? cs.primary : null),
                const SizedBox(width: 6),
                Text(title,
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: selected ? FontWeight.w800 : FontWeight.w500)),
              ]),
              const SizedBox(height: 3),
              Text(sub,
                  style: TextStyle(
                      fontSize: 11.5, color: subColor ?? cs.onSurfaceVariant)),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _pill(String t, bool selected, Color tint, VoidCallback? onTap) {
    final cs = Theme.of(context).colorScheme;
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? tint.withOpacity(.16) : null,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
                color: selected ? tint : cs.outlineVariant,
                width: selected ? 1.6 : 1),
          ),
          child: Text(t,
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                  color: selected ? tint : null)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final q = _quote;
    final verb = q.extend ? 'تمديد' : 'تجديد';
    final balance = widget.balance;
    final walletOk = _walletEnough;
    final enough = _tabadul || walletOk;
    final debtAfter = widget.previousDebt +
        (_payment == RenewPayment.debt ? q.price : 0);
    final initial = widget.name.trim().isEmpty ? '؟' : widget.name.trim()[0];
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
      contentPadding: const EdgeInsets.fromLTRB(16, 18, 16, 6),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              CircleAvatar(
                radius: 20,
                backgroundColor: cs.primary.withOpacity(.15),
                child: Text(initial,
                    style: TextStyle(
                        fontWeight: FontWeight.w800, color: cs.primary)),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(widget.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w800)),
                  Text(q.planName,
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                ]),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                    color: (q.extend ? const Color(0xFFD9922B) : const Color(0xFFD64545))
                        .withOpacity(.14),
                    borderRadius: BorderRadius.circular(99)),
                child: Text(verb,
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: q.extend
                            ? const Color(0xFFD9922B)
                            : const Color(0xFFD64545))),
              ),
            ]),
            if (widget.plans.length > 1) ...[
              _label('الخطة'),
              Wrap(spacing: 8, runSpacing: 6, children: [
                for (final p in widget.plans)
                  ChoiceChip(
                    label: Text(p.type),
                    selected: q.services.isNotEmpty &&
                        q.services.first['value'] == p.id,
                    onSelected: _loading ? null : (_) => _changePlan(p),
                  ),
              ]),
              if (q.services.isNotEmpty &&
                  q.services.first['value'] != _originalPlanId)
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text(
                      'تغيير الخطة: السعر من اللوحة. راجعه جيداً قبل التأكيد.',
                      style: TextStyle(color: Color(0xFFD9822B), fontSize: 12)),
                ),
            ],
            _label('المدة (شهر)'),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final m in q.periods)
                InkWell(
                  borderRadius: BorderRadius.circular(11),
                  onTap: _loading ? null : () => _changeMonths(m),
                  child: Container(
                    width: 48,
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: m == q.commitment ? cs.primary : null,
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(
                          color: m == q.commitment
                              ? cs.primary
                              : cs.outlineVariant),
                    ),
                    child: Text('$m',
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: m == q.commitment ? cs.onPrimary : null)),
                  ),
                ),
            ]),
            if (_loading)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: LinearProgressIndicator(),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(_error!,
                    style: TextStyle(color: SemanticColors.of(context).bad, fontSize: 12)),
              ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest.withOpacity(.5),
                  borderRadius: BorderRadius.circular(16)),
              child: Column(children: [
                Text(Tr.p('سعر {0} (من اللوحة)', [verb]),
                    style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                const SizedBox(height: 2),
                Text(_m(q.price),
                    style: const TextStyle(
                        fontSize: 26, fontWeight: FontWeight.w800)),
                if (q.total != q.price)
                  Text(Tr.p('المبلغ المخصوم {0}', [_m(q.total)]),
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              ]),
            ),
            _label('الدفع للبوابة'),
            Row(children: [
              _payCard(
                icon: Icons.account_balance_wallet_outlined,
                title: Tr.t('محفظتي'),
                sub: balance == null
                    ? 'الرصيد غير معروف'
                    : walletOk
                        ? Tr.p('بعد الخصم {0}', [_m(balance - q.total)])
                        : Tr.p('{0} · لا يكفي', [_m(balance)]),
                subColor: walletOk ? null : SemanticColors.of(context).bad,
                selected: !_tabadul,
                enabled: walletOk,
                onTap: () => setState(() => _tabadul = false),
              ),
              const SizedBox(width: 8),
              _payCard(
                icon: Icons.credit_card,
                title: Tr.t('تبادل'),
                sub: 'بطاقة · بلا خصم من المحفظة',
                selected: _tabadul,
                enabled: true,
                onTap: () => setState(() => _tabadul = true),
              ),
            ]),
            if (_tabadul)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                    'ستفتح صفحة تبادل لإدخال بيانات البطاقة بنفسك.',
                    style: TextStyle(fontSize: 11.5)),
              ),
            _label('من المشترك'),
            Row(children: [
              _pill('دين', _payment == RenewPayment.debt,
                  const Color(0xFFD9922B),
                  () => setState(() => _payment = RenewPayment.debt)),
              const SizedBox(width: 8),
              _pill('واصل', _payment == RenewPayment.paid,
                  const Color(0xFF1E9E6A),
                  () => setState(() => _payment = RenewPayment.paid)),
            ]),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.only(top: 8),
              decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: cs.outlineVariant))),
              child: Column(children: [
                if (widget.previousDebt > 0)
                  _row('دينه السابق', _m(widget.previousDebt)),
                _row('الدين بعد العملية', _m(debtAfter),
                    color: debtAfter > 0 ? const Color(0xFFD9922B) : null),
              ]),
            ),
            const SizedBox(height: 6),
            Text(Tr.t('تُنفَّذ العملية مرة واحدة بس بلا إعادة تلقائية.'),
                style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
          ],
        ),
      ),
      actionsAlignment: MainAxisAlignment.center,
      actionsOverflowDirection: VerticalDirection.down,
      actions: [
        SizedBox(
          width: double.infinity,
          child: FilledButton(
            style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14))),
            onPressed: enough && !_loading
                ? () => Navigator.pop(context,
                    (payment: _payment, quote: _quote, tabadul: _tabadul))
                : null,
            child: Text(
                _tabadul
                    ? Tr.p('متابعة للدفع · {0}', [_m(q.price)])
                    : Tr.p('تأكيد وتنفيذ {0} · {1}', [verb, _m(q.price)]),
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
          ),
        ),
        SizedBox(
          width: double.infinity,
          child: TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(Tr.t('إلغاء')),
          ),
        ),
      ],
    );
  }
}
