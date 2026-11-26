import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../services/ftth_api.dart';

enum RenewPayment { debt, paid }

final _fmt = NumberFormat('#,###', 'en');
String _m(num v) => '${_fmt.format(v.round())} د.ع';

/// نافذة تأكيد التجديد/التمديد المباشر. تُرجع طريقة الدفع، أو null عند الإلغاء.
/// السعر يأتي من اللوحة نفسها (calculate-price) ولا يُدخَل يدوياً.
Future<({RenewPayment payment, RenewQuote quote})?> showDirectRenewDialog(
  BuildContext context, {
  required RenewQuote quote,
  required String name,
  required double? balance,
  required double previousDebt,
  required Future<RenewQuote> Function(int months) requote,
}) =>
    showDialog<({RenewPayment payment, RenewQuote quote})>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _DirectRenewDialog(
        quote: quote,
        name: name,
        balance: balance,
        previousDebt: previousDebt,
        requote: requote,
      ),
    );

class _DirectRenewDialog extends StatefulWidget {
  final RenewQuote quote;
  final String name;
  final double? balance;
  final double previousDebt;
  final Future<RenewQuote> Function(int months) requote;
  const _DirectRenewDialog({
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
  late RenewQuote _quote = widget.quote;
  bool _loading = false;
  String? _error;

  Future<void> _changeMonths(int months) async {
    if (_loading || months == _quote.commitment) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final next = await widget.requote(months);
      if (mounted) setState(() => _quote = next);
    } catch (_) {
      if (mounted) setState(() => _error = 'تعذر جلب سعر هذه المدة من البوابة');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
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
    final enough = balance == null || balance >= q.total;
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
            if (balance != null)
              _row('رصيد المحفظة', _m(balance),
                  color: enough ? null : Colors.red),
            if (balance != null && enough)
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
              ? () => Navigator.pop(context, (payment: _payment, quote: _quote))
              : null,
          child: Text('تأكيد وتنفيذ $verb'),
        ),
      ],
    );
  }
}
