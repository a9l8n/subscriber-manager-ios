import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// دخول ناعم: يظهر العنصر بتلاشي وانزلاق بسيط، ومع [index] يصير الدخول متتابعاً.
class FadeSlideIn extends StatelessWidget {
  final Widget child;
  final int index;
  const FadeSlideIn({super.key, required this.child, this.index = 0});

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween<double>(begin: 0, end: 1),
        duration: Duration(milliseconds: 380 + index.clamp(0, 8) * 90),
        curve: Curves.easeOutCubic,
        builder: (_, v, w) => Opacity(
          opacity: v.clamp(0.0, 1.0),
          child: Transform.translate(offset: Offset(0, (1 - v) * 20), child: w),
        ),
        child: child,
      );
}

/// عدّاد أرقام يعدّ من الصفر إلى القيمة.
class CountUp extends StatelessWidget {
  final num value;
  final TextStyle? style;
  const CountUp({super.key, required this.value, this.style});

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        key: ValueKey(value),
        tween: Tween<double>(begin: 0, end: value.toDouble()),
        duration: const Duration(milliseconds: 900),
        curve: Curves.easeOutCubic,
        builder: (_, v, __) => Text(
          NumberFormat.decimalPattern('en').format(v.round()),
          style: style,
        ),
      );
}

/// يصغّر العنصر قليلاً عند الضغط ويرجعه عند الرفع.
class PressScale extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  const PressScale({super.key, required this.child, this.onTap});
  @override
  State<PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<PressScale> {
  bool _down = false;
  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTapDown: (_) => setState(() => _down = true),
        onTapCancel: () => setState(() => _down = false),
        onTapUp: (_) => setState(() => _down = false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _down ? .96 : 1,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          child: widget.child,
        ),
      );
}

/// انتقال الصفحات: تلاشي مع صعود خفيف على كل المنصات.
class SoftPageTransitions extends PageTransitionsBuilder {
  const SoftPageTransitions();
  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final curved =
        CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(begin: const Offset(0, .04), end: Offset.zero)
            .animate(curved),
        child: child,
      ),
    );
  }
}
