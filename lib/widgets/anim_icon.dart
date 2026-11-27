import 'dart:math' as math;
import 'package:flutter/material.dart';

/// أيقونة متحركة بحركة هادئة حسب نوعها (نبض، موجات، تأرجح، دوران).
class AnimStatIcon extends StatefulWidget {
  final IconData icon;
  final double size;
  final Color color;
  const AnimStatIcon(
      {super.key, required this.icon, required this.size, required this.color});
  @override
  State<AnimStatIcon> createState() => _AnimStatIconState();
}

class _AnimStatIconState extends State<AnimStatIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(vsync: this, duration: const Duration(seconds: 3))
      ..repeat();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.of(context).disableAnimations) {
      return Icon(widget.icon, size: widget.size, color: widget.color);
    }
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) {
        final t = _c.value;
        final i = widget.icon;
        Widget icon(double opacityMul) => Icon(i,
            size: widget.size,
            color: widget.color.withOpacity(
                (widget.color.opacity * opacityMul).clamp(0.0, 1.0)));
        if (i == Icons.wifi_rounded) {
          // موجات تتوهج بالتسلسل
          final k = (t * 3).floor();
          return Opacity(
              opacity: .75 + .25 * math.sin(t * 2 * math.pi * 3).abs(),
              child: Transform.scale(
                  scale: 1 + (k == 2 ? .04 : 0), child: icon(1)));
        }
        if (i == Icons.wifi_off_rounded) {
          return Opacity(
              opacity: .6 + .4 * (0.5 + 0.5 * math.sin(t * 2 * math.pi)),
              child: icon(1));
        }
        if (i == Icons.schedule_rounded) {
          return Transform.rotate(angle: math.sin(t * 2 * math.pi) * .12, child: icon(1));
        }
        if (i == Icons.event_busy_rounded) {
          // هزة قصيرة ثم سكون
          final shake = t < .2 ? math.sin(t / .2 * 6 * math.pi) * .12 : 0.0;
          return Transform.rotate(angle: shake, child: icon(1));
        }
        // نبض
        final s = 1 + .07 * math.sin(t * 2 * math.pi);
        return Transform.scale(scale: s, child: icon(1));
      },
    );
  }
}
