import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../services/ftth_api.dart';

enum RenewPayment { debt, paid }

final _fmt = NumberFormat('#,###', 'en');
String _m(num v) => '${_fmt.format(v.round())} د.ع';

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
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'تعذر جلب السعر من البوابة، نفّذه من اللوحة');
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

  Widget _row(String label, String value, {Color? color}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: const TextStyle(fontSize: 13)),
            Text(value,
                style: TextStyle(
                    fontSize: 14, fontWeight: FontWeight.bold, color: color)),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final q = _quote;
    final verb = q.extend ? 'تمديد' : 'تجديد';
    final balance = widget.balance;
    final enough = _tabadul || balance == null || balance >= q.total;
    final debtAfter = widget.previousDebt +
        (_payment == RenewPayment.debt ? q.price : 0);
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      title: Text('تأكيد $verb الاشتراك'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.name,
                style: const TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            _row('الباقة', q.planName),
            if (widget.plans.length > 1) ...[
              const SizedBox(height: 4),
              const Text('الخطة', style: TextStyle(fontSize: 13)),
              const SizedBox(height: 6),
              Wrap(spacing: 8, children: [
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
            const SizedBox(height: 4),
            const Text('المدة', style: TextStyle(fontSize: 13)),
            const SizedBox(height: 6),
            Wrap(spacing: 8, children: [
              for (final m in q.periods)
                ChoiceChip(
                  label: Text('$m شهر'),
                  selected: m == q.commitment,
                  onSelected: _loading ? null : (_) => _changeMonths(m),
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
                    style: const TextStyle(color: Colors.red, fontSize: 12)),
              ),
            _row('سعر $verb (من اللوحة)', _m(q.price)),
            if (q.total != q.price) _row('المبلغ المخصوم', _m(q.total)),
            const SizedBox(height: 6),
            const Text('الدفع للبوابة', style: TextStyle(fontSize: 13)),
            const SizedBox(height: 6),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(
                    value: false,
                    icon: Icon(Icons.account_balance_wallet_outlined),
                    label: Text('محفظتي')),
                ButtonSegment(
                    value: true,
                    icon: Icon(Icons.credit_card),
                    label: Text('تبادل')),
              ],
              selected: {_tabadul},
              onSelectionChanged: (s) => setState(() => _tabadul = s.first),
            ),
            if (_tabadul)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                    'ستفتح صفحة تبادل لإدخال بيانات البطاقة بنفسك. لا يُخصم شيء من محفظتك.',
                    style: TextStyle(fontSize: 12)),
              ),
            if (!_tabadul && balance != null)
              _row('رصيد المحفظة', _m(balance),
                  color: enough ? null : Colors.red),
            if (!_tabadul && balance != null && enough)
              _row('الرصيد بعد الخصم', _m(balance - q.total)),
            if (!enough)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text('الرصيد لا يكفي، اشحن المحفظة أولاً.',
                    style: TextStyle(color: Colors.red, fontSize: 12)),
              ),
            const Divider(height: 22),
            const Text('الدفع من المشترك', style: TextStyle(fontSize: 13)),
            const SizedBox(height: 8),
            SegmentedButton<RenewPayment>(
              segments: const [
                ButtonSegment(value: RenewPayment.debt, label: Text('دين')),
                ButtonSegment(value: RenewPayment.paid, label: Text('واصل')),
              ],
              selected: {_payment},
              onSelectionChanged: (s) => setState(() => _payment = s.first),
            ),
            const SizedBox(height: 10),
            if (widget.previousDebt > 0)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0x22F0A329),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  'عليه ${_m(widget.previousDebt)} من قبل. يبقى مسجلاً '
                  'بشكل منفصل، ويُسجَّل $verb بسعره فقط (${_m(q.price)}).',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            _row('الدين بعد العملية', _m(debtAfter),
                color: debtAfter > 0 ? const Color(0xFFD9822B) : null),
            const SizedBox(height: 4),
            const Text('تُنفَّذ العملية مرة واحدة فقط بدون إعادة تلقائية.',
                style: TextStyle(fontSize: 11)),
          ],
        ),
      ),
      actionsAlignment: MainAxisAlignment.spaceBetween,
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          onPressed: enough && !_loading
              ? () => Navigator.pop(context,
                  (payment: _payment, quote: _quote, tabadul: _tabadul))
              : null,
          child: Text(_tabadul ? 'متابعة للدفع' : 'تأكيد وتنفيذ $verb'),
        ),
      ],
    );
  }
}
