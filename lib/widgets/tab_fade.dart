import 'package:flutter/material.dart';

/// انتقال ناعم (تلاشٍ مع انزلاق خفيف) عند تغيّر التبويب، دون فقدان حالة الصفحات.
class TabFade extends StatefulWidget {
  final int index;
  final Widget child;
  const TabFade({super.key, required this.index, required this.child});
  @override
  State<TabFade> createState() => _TabFadeState();
}

class _TabFadeState extends State<TabFade> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
    value: 1,
  );
  late final Animation<double> _curve =
      CurvedAnimation(parent: _c, curve: Curves.easeOutCubic);

  @override
  void didUpdateWidget(TabFade old) {
    super.didUpdateWidget(old);
    if (old.index != widget.index) _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
        opacity: _curve,
        child: SlideTransition(
          position: Tween<Offset>(
                  begin: const Offset(0, .02), end: Offset.zero)
              .animate(_curve),
          child: widget.child,
        ),
      );
}
