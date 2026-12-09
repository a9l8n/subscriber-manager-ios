import 'dart:async';
import '../core/i18n.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/app_state.dart';
import '../core/semantic_colors.dart';

/// شاشة المزامنة: خطوات متحركة تتقدم مع تحميل بيانات اللوحة، وتُغلق عند النجاح.
class SyncProgressScreen extends StatefulWidget {
  const SyncProgressScreen({super.key});
  @override
  State<SyncProgressScreen> createState() => _SyncProgressScreenState();
}

class _SyncProgressScreenState extends State<SyncProgressScreen> {
  static const _steps = [
    'الاتصال بالبوابة',
    'جلب المشتركين',
    'جلب رصيد المحفظة',
    'مطابقة بياناتك المحلية',
    'فحص التجديدات الخارجية',
    'حفظ البيانات',
  ];
  int _step = 0;
  bool _done = false;
  String? _error;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _run();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _run() async {
    _timer = Timer.periodic(const Duration(milliseconds: 650), (_) {
      // الخطوات تتقدم بالتوازي مع التحميل الفعلي، وآخر خطوة تنتظر انتهاءه.
      if (mounted && _step < _steps.length - 1) setState(() => _step++);
    });
    await AppState.i.refresh();
    _timer?.cancel();
    if (!mounted) return;
    final err = AppState.i.error;
    setState(() {
      _error = err;
      _done = err == null;
      if (_done) _step = _steps.length;
    });
    if (_done) {
      HapticFeedback.mediumImpact();
      await Future<void>.delayed(const Duration(milliseconds: 900));
      if (mounted) Navigator.of(context).maybePop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(Tr.t('مزامنة البيانات')), centerTitle: true),
      body: Padding(
        padding: const EdgeInsets.all(22),
        child: Column(children: [
          TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 0, end: _step / _steps.length),
            duration: const Duration(milliseconds: 500),
            curve: Curves.easeOutCubic,
            builder: (_, v, __) => ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: LinearProgressIndicator(value: v, minHeight: 9),
            ),
          ),
          const SizedBox(height: 22),
          for (var i = 0; i < _steps.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 9),
              child: Row(children: [
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 300),
                  transitionBuilder: (c, a) =>
                      ScaleTransition(scale: a, child: c),
                  child: i < _step
                      ? Icon(Icons.check_circle_rounded,
                          key: ValueKey('ok'),
                          color: SemanticColors.of(context).ok,
                          size: 26)
                      : i == _step && _error == null
                          ? SizedBox(
                              key: const ValueKey('run'),
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(
                                  strokeWidth: 3, color: scheme.primary))
                          : Icon(Icons.radio_button_unchecked,
                              key: const ValueKey('wait'),
                              color: scheme.outline,
                              size: 26),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: AnimatedDefaultTextStyle(
                    duration: const Duration(milliseconds: 250),
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight:
                          i == _step ? FontWeight.w800 : FontWeight.w500,
                      color: i > _step
                          ? scheme.onSurface.withOpacity(.45)
                          : scheme.onSurface,
                    ),
                    child: Text(_steps[i]),
                  ),
                ),
              ]),
            ),
          const Spacer(),
          if (_error != null) ...[
            Text(_error!,
                textAlign: TextAlign.center,
                style: TextStyle(color: SemanticColors.of(context).bad)),
            const SizedBox(height: 12),
            FilledButton(
                onPressed: () => Navigator.of(context).maybePop(),
                child: Text(Tr.t('إغلاق'))),
          ] else if (_done)
            Text(Tr.t('اكتملت المزامنة'),
                style: TextStyle(
                    color: SemanticColors.of(context).ok,
                    fontSize: 17,
                    fontWeight: FontWeight.w800)),
        ]),
      ),
    );
  }
}
