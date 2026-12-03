import 'package:flutter/material.dart';
import '../core/semantic_colors.dart';

/// نتيجة نافذة إضافة الدين
class DebtEntry {
  final double amount; // بالدينار (بعد تحويل "الآلاف")
  final String note;
  final bool sendWhatsapp;
  const DebtEntry(this.amount, this.note, this.sendWhatsapp);
}

Future<DebtEntry?> showAddDebtDialog(
  BuildContext context,
  double currentDebt,
) =>
    showDialog<DebtEntry>(
      context: context,
      builder: (_) => AddDebtDialog(currentDebt: currentDebt),
    );

class AddDebtDialog extends StatefulWidget {
  final double currentDebt;
  const AddDebtDialog({super.key, required this.currentDebt});
  @override
  State<AddDebtDialog> createState() => _AddDebtDialogState();
}

class _AddDebtDialogState extends State<AddDebtDialog> {
  static const _orange = Color(0xFFE8704A);
  final _amount = TextEditingController();
  final _note = TextEditingController();
  bool _whatsapp = false;
  String? _err;

  /// المبالغ بالآلاف: 35 → 35,000 (إن كتب المستخدم أقل من 1000 تُضرب بـ 1000)
  double? _parse(String raw) {
    const ar = '٠١٢٣٤٥٦٧٨٩';
    var t = raw.trim().replaceAll(',', '').replaceAll('٬', '');
    for (var i = 0; i < 10; i++) {
      t = t.replaceAll(ar[i], '$i');
    }
    final v = double.tryParse(t);
    if (v == null || v <= 0) return null;
    return v < 1000 ? v * 1000 : v;
  }

  void _submit() {
    final v = _parse(_amount.text);
    if (v == null) {
      setState(() => _err = 'أدخل مبلغاً صحيحاً');
      return;
    }
    Navigator.pop(context, DebtEntry(v, _note.text.trim(), _whatsapp));
  }

  InputDecoration _dec(
    String label,
    IconData icon, {
    String? helper,
    String? error,
  }) =>
      InputDecoration(
        labelText: label,
        labelStyle: const TextStyle(color: _orange),
        helperText: helper,
        errorText: error,
        prefixIcon: Icon(icon, color: _orange),
        filled: true,
        fillColor: Colors.white,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: BorderSide.none,
        ),
      );

  @override
  Widget build(BuildContext context) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        child: Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(28),
            gradient: const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFFEF7B52), Color(0xFFF2AA92)],
            ),
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'إضافة دين',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 22,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, color: Colors.white),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
                const Divider(color: Colors.white38),
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(vertical: 22),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.92),
                    borderRadius: BorderRadius.circular(22),
                  ),
                  child: Column(
                    children: [
                      const Text(
                        'الدين الحالي',
                        style: TextStyle(color: _orange, fontSize: 18),
                      ),
                      const SizedBox(height: 8),
                      // يطابق الأصل: يُعرض بصيغة 0.000 (بالآلاف بثلاث خانات)
                      Text(
                        (widget.currentDebt / 1000).toStringAsFixed(3),
                        style: TextStyle(
                          color: SemanticColors.of(context).bad,
                          fontSize: 44,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _amount,
                  keyboardType: TextInputType.number,
                  decoration: _dec(
                    'المبلغ المراد إضافته',
                    Icons.add_circle,
                    helper: 'المبالغ بالآلاف: اكتب 35 لـ 35,000 د.ع',
                    error: _err,
                  ),
                  onChanged: (_) {
                    if (_err != null) setState(() => _err = null);
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _note,
                  decoration: _dec('ملاحظات (اختياري)', Icons.note_add),
                ),
                const SizedBox(height: 12),
                Container(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: SwitchListTile(
                    value: _whatsapp,
                    onChanged: (v) => setState(() => _whatsapp = v),
                    title: const Text(
                      'إرسال الملاحظة مع رسالة الواتساب',
                      style: TextStyle(
                          color: _orange, fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: _orange,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                    ),
                    onPressed: _submit,
                    child: const Text(
                      'إضافة',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
}
