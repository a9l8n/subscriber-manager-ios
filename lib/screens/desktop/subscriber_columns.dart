import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum SubscriberColumn {
  name('المشترك', 6),
  phone('الهاتف', 4),
  username('اسم المستخدم', 4),
  plan('الباقة', 4),
  expiry('النفاذ', 3),
  expiryDate('تاريخ الانتهاء', 4),
  connection('الاتصال', 3),
  service('الخدمة', 3),
  debt('الدين د.ع', 3),
  rx('RX dBm', 3),
  rxTime('وقت قراءة RX', 4),
  rxAge('حداثة القراءة', 4),
  rxTrend('اتجاه RX', 3);

  const SubscriberColumn(this.label, this.weight);
  final String label;
  final int weight;
}

class SubscriberColumnLayout {
  const SubscriberColumnLayout(this.order, this.hidden, this.weights);

  static const standard = SubscriberColumnLayout(SubscriberColumn.values, {
    SubscriberColumn.username,
    SubscriberColumn.expiryDate,
    SubscriberColumn.rxTime,
    SubscriberColumn.rxAge,
    SubscriberColumn.rxTrend,
  }, {});
  static const fiber = SubscriberColumnLayout(SubscriberColumn.values, {
    SubscriberColumn.phone,
    SubscriberColumn.plan,
    SubscriberColumn.expiry,
    SubscriberColumn.expiryDate,
    SubscriberColumn.debt,
  }, {});
  static const _key = 'desktop.subscriberColumns.v1';

  final List<SubscriberColumn> order;
  final Set<SubscriberColumn> hidden;
  final Map<SubscriberColumn, int> weights;

  Iterable<SubscriberColumn> get visible =>
      order.where((column) => !hidden.contains(column));

  int weightOf(SubscriberColumn column) => weights[column] ?? column.weight;

  static Future<SubscriberColumnLayout> load() async {
    final stored = (await SharedPreferences.getInstance()).getString(_key);
    if (stored == null) return standard;
    try {
      final json = jsonDecode(stored) as Map<String, dynamic>;
      final order = <SubscriberColumn>{
        for (final name in json['order'] as List)
          for (final column in SubscriberColumn.values)
            if (column.name == name) column,
        ...SubscriberColumn.values,
      };
      return SubscriberColumnLayout(
        order.toList(),
        {
          for (final column in SubscriberColumn.values)
            if (column != SubscriberColumn.name &&
                (json['hidden'] as List).contains(column.name))
              column,
        },
        {
          for (final column in SubscriberColumn.values)
            if ((json['weights'] as Map)[column.name] case final int weight)
              column: weight.clamp(2, 12),
        },
      );
    } on FormatException {
      return standard;
    } on TypeError {
      return standard;
    }
  }

  Future<bool> save() async =>
      (await SharedPreferences.getInstance()).setString(
        _key,
        jsonEncode({
          'order': order.map((column) => column.name).toList(),
          'hidden': hidden.map((column) => column.name).toList(),
          'weights':
              weights.map((column, weight) => MapEntry(column.name, weight)),
        }),
      );
}

class SubscriberColumnsDialog extends StatefulWidget {
  const SubscriberColumnsDialog({super.key, required this.layout});
  final SubscriberColumnLayout layout;

  @override
  State<SubscriberColumnsDialog> createState() =>
      _SubscriberColumnsDialogState();
}

class _SubscriberColumnsDialogState extends State<SubscriberColumnsDialog> {
  late var _order = widget.layout.order.toList();
  late var _hidden = widget.layout.hidden.toSet();
  late var _weights = {...widget.layout.weights};

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('أعمدة المشتركين'),
        content: SizedBox(
          width: 500,
          height: 460,
          child: ReorderableListView(
            buildDefaultDragHandles: false,
            onReorder: (oldIndex, newIndex) => setState(() {
              if (oldIndex < newIndex) newIndex--;
              _order.insert(newIndex, _order.removeAt(oldIndex));
            }),
            children: [
              for (final (index, column) in _order.indexed)
                Row(
                  key: ValueKey(column),
                  children: [
                    Checkbox(
                      key: ValueKey('column-visible-${column.name}'),
                      value: !_hidden.contains(column),
                      semanticLabel: column.label,
                      onChanged: column == SubscriberColumn.name
                          ? null
                          : (visible) => setState(() {
                                if (visible == true) {
                                  _hidden.remove(column);
                                } else {
                                  _hidden.add(column);
                                }
                              }),
                    ),
                    Expanded(child: Text(column.label)),
                    Expanded(
                      child: Slider(
                        min: 2,
                        max: 12,
                        divisions: 10,
                        label: '${_weights[column] ?? column.weight}',
                        semanticFormatterCallback: (value) =>
                            '${column.label}، عرض نسبي ${value.round()}',
                        value: (_weights[column] ?? column.weight).toDouble(),
                        onChanged: (value) =>
                            setState(() => _weights[column] = value.round()),
                      ),
                    ),
                    ReorderableDragStartListener(
                      index: index,
                      child: const Icon(Icons.drag_handle),
                    ),
                  ],
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => setState(() {
              _order = SubscriberColumnLayout.standard.order.toList();
              _hidden = SubscriberColumnLayout.standard.hidden.toSet();
              _weights = {};
            }),
            child: const Text('استعادة الافتراضي'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context)
                .pop(SubscriberColumnLayout(_order, _hidden, _weights)),
            child: const Text('حفظ الأعمدة'),
          ),
        ],
      );
}
