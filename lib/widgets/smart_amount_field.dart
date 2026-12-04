import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' hide TextDirection;

/// Dialog controllers remain attached until the reverse animation completes.
Future<T?> showSmartAmountDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<T>(
    context: context,
    builder: builder,
    barrierDismissible: barrierDismissible,
    themes: InheritedTheme.capture(from: context, to: navigator.context),
  );
  final result = await navigator.push(route);
  await route.completed;
  return result;
}

enum AmountUnit { thousands, dinars }

class SmartAmountController extends TextEditingController {
  SmartAmountController(
      {num? dinars, this.minimum = 0, this.maximum = 999999999999}) {
    setDinars(dinars);
  }

  final int minimum, maximum;
  AmountUnit unit = AmountUnit.thousands;

  static int? parse(String raw, AmountUnit unit) {
    final text = raw
        .trim()
        .replaceAllMapped(RegExp('[٠-٩۰-۹]'), (match) {
          final code = match[0]!.codeUnitAt(0);
          return (code - (code >= 0x6f0 ? 0x6f0 : 0x660)).toString();
        })
        .replaceAll('٬', ',')
        .replaceAll('٫', '.');
    if (!RegExp(r'^(?:[0-9]+|[0-9]{1,3}(?:,[0-9]{3})+)(?:\.[0-9]+)?$')
        .hasMatch(text)) {
      return null;
    }
    final parts = text.replaceAll(',', '').split('.');
    final whole = int.tryParse(parts.first);
    if (whole == null || whole > 999999999999) return null;
    final fraction =
        parts.length == 2 ? parts.last.replaceFirst(RegExp(r'0+$'), '') : '';
    final places = unit == AmountUnit.thousands ? 3 : 0;
    if (fraction.length > places) return null;
    final amount = whole * (places == 3 ? 1000 : 1) +
        (int.tryParse(fraction.padRight(places, '0')) ?? 0);
    return amount <= 999999999999 ? amount : null;
  }

  int? get dinars {
    final amount = parse(text, unit);
    return amount != null && amount >= minimum && amount <= maximum
        ? amount
        : null;
  }

  double? get amount => dinars?.toDouble();

  String? get error => text.trim().isEmpty || dinars != null
      ? null
      : 'أدخل مبلغاً صالحاً بالدينار ضمن الحد المسموح';

  void setDinars(num? amount) {
    if (amount == null) {
      clear();
      return;
    }
    if (!amount.isFinite || amount != amount.roundToDouble()) {
      unit = AmountUnit.dinars;
      text = amount.toString();
      return;
    }
    final formatted = NumberFormat('0.###', 'en').format(
      unit == AmountUnit.thousands ? amount / 1000 : amount,
    );
    value = TextEditingValue(
        text: formatted,
        selection: TextSelection.collapsed(offset: formatted.length));
  }

  void changeUnit(AmountUnit next) {
    final amount = dinars;
    if (text.trim().isNotEmpty && amount == null) return;
    unit = next;
    setDinars(amount);
    // Empty text can remain unchanged when the unit changes.
    notifyListeners();
  }
}

class SmartAmountField extends StatefulWidget {
  const SmartAmountField({
    super.key,
    required this.controller,
    this.decoration = const InputDecoration(),
    this.onChanged,
    this.enabled = true,
    this.autofocus = false,
    this.focusNode,
    this.textInputAction = TextInputAction.done,
    this.textAlign = TextAlign.right,
  });

  final SmartAmountController controller;
  final InputDecoration decoration;
  final bool enabled, autofocus;
  final FocusNode? focusNode;
  final TextInputAction textInputAction;
  final TextAlign textAlign;
  final ValueChanged<String>? onChanged;

  @override
  State<SmartAmountField> createState() => _SmartAmountFieldState();
}

class _SmartAmountFieldState extends State<SmartAmountField> {
  final _focus = FocusNode();
  bool _pasting = false;
  FocusNode get _node => widget.focusNode ?? _focus;
  SmartAmountController get _controller => widget.controller;
  String _format(int amount) => NumberFormat('#,##0', 'en').format(amount);

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    if (_pasting) return;
    _pasting = true;
    try {
      final raw = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
      if (!mounted || raw == null || raw.trim().isEmpty) return;
      final candidates = <AmountUnit, int>{};
      for (final unit in AmountUnit.values) {
        final value = SmartAmountController.parse(raw, unit);
        if (value != null &&
            value >= _controller.minimum &&
            value <= _controller.maximum) {
          candidates[unit] = value;
        }
      }
      if (candidates.isEmpty) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(content: Text('المبلغ المنسوخ غير صالح')),
        );
        return;
      }
      final picked = candidates.length == 1
          ? candidates.keys.single
          : await showDialog<AmountUnit>(
              context: context,
              builder: (context) => SimpleDialog(
                    title: const Text('اختر وحدة المبلغ المنسوخ'),
                    children: [
                      for (final entry in candidates.entries)
                        SimpleDialogOption(
                          onPressed: () => Navigator.pop(context, entry.key),
                          child: Text(
                              '${entry.key == AmountUnit.dinars ? 'دينار كامل' : 'بالآلاف'} · ${_format(entry.value)} د.ع'),
                        ),
                    ],
                  ));
      if (!mounted || picked == null) return;
      _controller.setDinars(candidates[picked]);
      widget.onChanged?.call(_controller.text);
    } finally {
      _pasting = false;
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([_controller, _node]),
        builder: (context, _) {
          final amount = _controller.dinars;
          final thousands = _controller.unit == AmountUnit.thousands;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.keyV,
                        control: true): _paste,
                    const SingleActivator(LogicalKeyboardKey.keyV, meta: true):
                        _paste,
                  },
                  child: TextField(
                    controller: _controller,
                    focusNode: _node,
                    enabled: widget.enabled,
                    autofocus: widget.autofocus,
                    textDirection: TextDirection.ltr,
                    textAlign: widget.textAlign,
                    scrollPadding: const EdgeInsets.fromLTRB(20, 20, 20, 80),
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    textInputAction: widget.textInputAction,
                    onChanged: widget.onChanged,
                    onTapOutside: (_) => _node.unfocus(),
                    contextMenuBuilder: (context, editable) =>
                        AdaptiveTextSelectionToolbar.buttonItems(
                      anchors: editable.contextMenuAnchors,
                      buttonItems: [
                        for (final item in editable.contextMenuButtonItems)
                          if (item.type == ContextMenuButtonType.paste)
                            ContextMenuButtonItem(
                                type: ContextMenuButtonType.paste,
                                onPressed: () {
                                  ContextMenuController.removeAny();
                                  _paste();
                                })
                          else
                            item,
                      ],
                    ),
                    decoration: widget.decoration.copyWith(
                      suffixText: thousands ? '× 1,000' : 'د.ع',
                      errorText:
                          _controller.error ?? widget.decoration.errorText,
                    ),
                  )),
              TextFieldTapRegion(
                  child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                children: [
                  if (amount != null)
                    Text('${_format(amount)} د.ع',
                        textDirection: TextDirection.ltr),
                  TextButton(
                    onPressed: !widget.enabled || _controller.error != null
                        ? null
                        : () => _controller.changeUnit(thousands
                            ? AmountUnit.dinars
                            : AmountUnit.thousands),
                    child: Text(thousands ? 'دينار كامل' : 'بالآلاف'),
                  ),
                  if (_node.hasFocus && widget.enabled) ...[
                    TextButton(onPressed: _paste, child: const Text('لصق')),
                    TextButton(
                        onPressed: _node.unfocus, child: const Text('تم')),
                  ],
                ],
              )),
            ],
          );
        },
      );
}
