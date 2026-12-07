import '../services/sfx.dart';
import 'package:flutter/material.dart';
import 'dart:async';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' hide TextDirection;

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

/// علامة صح متحركة تظهر لحظة نجاح عملية (تجديد، تسديد، دين) مع اهتزاز خفيف.
Future<void> showSuccessCheck(BuildContext context, String message,
    {bool paid = false, double? amount}) async {
  // الاهتزاز لعمليات الدفع فقط (يأتي مع تأثير الواصل أدناه)
  if (message.contains('دين')) {
    Sfx.debt();
  } else if (message.contains('تجديد') || message.contains('تمديد')) {
    Sfx.renew();
    // تجديد/تمديد مسجَّل واصل (مدفوع): نفس تأثير الدفع مع الاهتزاز
    if (paid) _showMoneyRain(context, message, amount: amount);
  } else if (message.contains('تسديد') ||
      message.contains('دفعة') ||
      message.contains('تسجيل')) {
    Sfx.paid();
    _showMoneyRain(context, message);
  }
  // سبب الشاشة السوداء سابقاً: كان كل «بناء» للنافذة يجدول pop متأخر، وإذا انفتح واتساب
  // (التطبيق بالخلفية والحركات متوقفة) تنفّذ أكثر من pop فتنشال الشاشات تحت النافذة حتى الجذر.
  // هسه مؤقت واحد فقط، ويشيل نافذته هي بالضبط وما يلمس أي شاشة ثانية.
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<void>(
    context: context,
    barrierColor: Colors.black38,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    themes: InheritedTheme.capture(from: context, to: navigator.context),
    builder: (ctx) => Dialog(
        backgroundColor: Theme.of(ctx).colorScheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(28, 26, 28, 22),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TweenAnimationBuilder<double>(
              tween: Tween<double>(begin: 0, end: 1),
              duration: const Duration(milliseconds: 700),
              curve: Curves.elasticOut,
              builder: (_, v, child) =>
                  Transform.scale(scale: v.clamp(0.0, 1.2), child: child),
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(begin: 0, end: 1),
                duration: const Duration(milliseconds: 650),
                curve: Curves.easeOut,
                builder: (_, p, __) => CustomPaint(
                  size: const Size(84, 84),
                  painter: _CheckPainter(p),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(message,
                textAlign: TextAlign.center,
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          ]),
        ),
      ),
  );
  final closed = navigator.push(route);
  await Future.any([
    closed,
    Future<void>.delayed(const Duration(milliseconds: 1600)),
  ]);
  if (!route.isActive) return; // انسكرت بلمسة المستخدم
  if (route.isCurrent) {
    navigator.pop(); // هي اللي فوق: نسكرها بحركتها العادية
  } else {
    navigator.removeRoute(route); // انفتح شي فوقها: نشيلها هي بس
  }
}

class _CheckPainter extends CustomPainter {
  final double progress;
  _CheckPainter(this.progress);
  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    canvas.drawCircle(c, size.width / 2, Paint()..color = const Color(0xFF22A06B));
    final path = Path()
      ..moveTo(size.width * .27, size.height * .52)
      ..lineTo(size.width * .44, size.height * .68)
      ..lineTo(size.width * .74, size.height * .35);
    final metric = path.computeMetrics().first;
    canvas.drawPath(
      metric.extractPath(0, metric.length * progress),
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_CheckPainter old) => old.progress != progress;
}

/// مكان بيانات يلمع أثناء التحميل (بدل دائرة الدوران).
class Shimmer extends StatefulWidget {
  final double height;
  final double radius;
  const Shimmer({super.key, this.height = 80, this.radius = 20});
  @override
  State<Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<Shimmer> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1400))
    ..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context).colorScheme.onSurface;
    return AnimatedBuilder(
      animation: _c,
      builder: (_, __) => Container(
        height: widget.height,
        margin: const EdgeInsets.symmetric(vertical: 6),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(widget.radius),
          gradient: LinearGradient(
            colors: [
              base.withOpacity(.05),
              base.withOpacity(.14),
              base.withOpacity(.05),
            ],
            stops: const [.25, .5, .75],
            transform: _SlideGradient(-1 + 2 * _c.value),
          ),
        ),
      ),
    );
  }
}

class _SlideGradient extends GradientTransform {
  final double p;
  const _SlideGradient(this.p);
  @override
  Matrix4? transform(Rect bounds, {TextDirection? textDirection}) =>
      Matrix4.translationValues(bounds.width * p, 0, 0);
}

/// سحب الصف: باتجاه يطلق [onStart] وبالاتجاه الثاني [onEnd]، والصف يرجع مكانه.
class SwipeActions extends StatelessWidget {
  final Object itemKey;
  final Widget child;
  final VoidCallback onStart;
  final VoidCallback onEnd;
  final String startLabel;
  final String endLabel;
  final IconData startIcon;
  final IconData endIcon;
  const SwipeActions({
    super.key,
    required this.itemKey,
    required this.child,
    required this.onStart,
    required this.onEnd,
    required this.startLabel,
    required this.endLabel,
    required this.startIcon,
    required this.endIcon,
  });

  Widget _bg(Color color, IconData icon, String label, AlignmentGeometry align) =>
      Container(
        margin: const EdgeInsets.only(bottom: 9),
        padding: const EdgeInsets.symmetric(horizontal: 22),
        alignment: align,
        decoration: BoxDecoration(
            color: color.withOpacity(.9),
            borderRadius: BorderRadius.circular(21)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, color: Colors.white),
          const SizedBox(width: 8),
          Text(label,
              style: const TextStyle(
                  color: Colors.white, fontWeight: FontWeight.w800)),
        ]),
      );

  @override
  Widget build(BuildContext context) => Dismissible(
        key: ValueKey(itemKey),
        direction: DismissDirection.horizontal,
        dismissThresholds: const {
          DismissDirection.startToEnd: .3,
          DismissDirection.endToStart: .3,
        },
        background: _bg(const Color(0xFF25A244), startIcon, startLabel,
            AlignmentDirectional.centerStart),
        secondaryBackground: _bg(const Color(0xFF3B82C4), endIcon, endLabel,
            AlignmentDirectional.centerEnd),
        confirmDismiss: (dir) async {
          HapticFeedback.selectionClick();
          if (dir == DismissDirection.startToEnd) {
            onStart();
          } else {
            onEnd();
          }
          return false;
        },
        child: child,
      );
}


/// نقطة تنبض لتنبيه شيء يحتاج انتباهاً.
class PulseDot extends StatefulWidget {
  final Color color;
  const PulseDot({super.key, this.color = const Color(0xFFE24B4A)});
  @override
  State<PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<PulseDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1400))
    ..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        builder: (_, __) => Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: widget.color,
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: widget.color.withOpacity((1 - _c.value) * .5),
                spreadRadius: _c.value * 8,
              ),
            ],
          ),
        ),
      );
}


/// تأثير الواصل: ومضة خضراء بالحواف + مطر دولارات + رقم المبلغ يطير + اهتزازات.
/// الشدة تتبع المبلغ: صغير أقل، وكبير (≥100,000) مطر كثيف وعملات ذهبية أكثر.
void _showMoneyRain(BuildContext context, String message, {double? amount}) {
  try {
    final m = RegExp(r'[\d,]{3,}').firstMatch(message);
    final amt = amount ??
        (m == null
            ? 0.0
            : double.tryParse(m.group(0)!.replaceAll(',', '')) ?? 0.0);
    final overlay = Overlay.of(context, rootOverlay: true);
    late OverlayEntry entry;
    entry = OverlayEntry(builder: (_) => _PaidFx(amount: amt));
    overlay.insert(entry);
    // اهتزازات خفيفة متتابعة كأن الفلوس تنزل
    HapticFeedback.heavyImpact();
    var n = 0;
    Timer.periodic(const Duration(milliseconds: 100), (t) {
      n++;
      if (n <= 5) {
        HapticFeedback.mediumImpact();
      } else {
        HapticFeedback.lightImpact();
      }
      if (n >= 11) t.cancel();
    });
    Future<void>.delayed(const Duration(milliseconds: 2800), () {
      try {
        entry.remove();
      } catch (_) {}
    });
  } catch (_) {}
}

class _PaidFx extends StatefulWidget {
  final double amount;
  const _PaidFx({required this.amount});
  @override
  State<_PaidFx> createState() => _PaidFxState();
}

class _PaidFxState extends State<_PaidFx> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 2600))
    ..forward();
  late final bool _big = widget.amount >= 100000;
  late final int _count =
      widget.amount <= 0 ? 28 : (widget.amount < 50000 ? 18 : (_big ? 60 : 34));
  late final List<_Bill> _bills =
      List.generate(_count, (i) => _Bill(i, goldEvery: _big ? 2 : 4));

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: LayoutBuilder(
          builder: (_, box) => AnimatedBuilder(
            animation: _c,
            builder: (_, __) {
              final t = _c.value;
              // ومضة الحواف: تظهر بسرعة ثم تخبو
              final flash = t < .12 ? t / .12 : (t < .4 ? 1 - (t - .12) / .28 : 0.0);
              // رقم المبلغ يرتفع ويختفي
              final rise = Curves.easeOut.transform((t / .6).clamp(0.0, 1.0));
              final txtOpacity = t < .08 ? t / .08 : (t < .55 ? 1.0 : (1 - (t - .55) / .25).clamp(0.0, 1.0));
              final amount = widget.amount;
              final label = amount > 0
                  ? '+${NumberFormat.decimalPattern('en').format(amount.round())}'
                  : '';
              return Stack(children: [
                Positioned.fill(
                  child: Opacity(
                    opacity: flash.clamp(0.0, 1.0),
                    child: const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: RadialGradient(
                          radius: 1.0,
                          colors: [Color(0x0022A06B), Color(0x7722A06B)],
                          stops: [.6, 1],
                        ),
                      ),
                    ),
                  ),
                ),
                for (final b in _bills) b.build(t, box.biggest),
                if (label.isNotEmpty)
                  Positioned(
                    left: 0,
                    right: 0,
                    top: box.maxHeight * .42 - rise * 90,
                    child: Opacity(
                      opacity: txtOpacity.clamp(0.0, 1.0),
                      child: Center(
                        child: Text(label,
                            style: const TextStyle(
                              fontSize: 40,
                              fontWeight: FontWeight.w900,
                              color: Color(0xFF22A06B),
                              decoration: TextDecoration.none,
                              shadows: [
                                Shadow(blurRadius: 12, color: Colors.black26)
                              ],
                            )),
                      ),
                    ),
                  ),
              ]);
            },
          ),
        ),
      );
}

class _Bill {
  static const _icons = [
    Icons.attach_money_rounded,
    Icons.payments_rounded,
    Icons.monetization_on_rounded,
  ];
  static const _greens = [
    Color(0xFF22A06B),
    Color(0xFF2E7D32),
    Color(0xFF43A047),
  ];
  static const _gold = Color(0xFFE9A200);
  final double x, delay, speed, size, turns;
  final IconData icon;
  final Color color;
  _Bill(int i, {required int goldEvery})
      : x = ((i * 37) % 100) / 100,
        delay = ((i * 53) % 45) / 100,
        speed = .75 + ((i * 29) % 25) / 100,
        size = 22 + ((i * 17) % 20).toDouble(),
        turns = (((i * 13) % 20) - 10) / 20,
        icon = _icons[i % 3],
        color = i % goldEvery == 0 ? _gold : _greens[i % 3];

  Widget build(double t, Size area) {
    final p = ((t - delay) / (1 - delay) * speed).clamp(0.0, 1.0);
    if (p <= 0 || p >= 1) return const SizedBox.shrink();
    final top = -40 + (area.height + 80) * Curves.easeIn.transform(p);
    final fade = p > .85 ? (1 - p) / .15 : 1.0;
    return Positioned(
      left: x * (area.width - size),
      top: top,
      child: Opacity(
        opacity: fade.clamp(0.0, 1.0),
        child: Transform.rotate(
          angle: turns * 6.28 * p,
          child: Icon(icon, size: size, color: color),
        ),
      ),
    );
  }
}
