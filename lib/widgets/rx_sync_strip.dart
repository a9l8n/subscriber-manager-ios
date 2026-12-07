import 'dart:async';

import 'package:flutter/material.dart';

import '../services/smart/rx_sync.dart';
import '../core/semantic_colors.dart';

/// شريط صغير وهادئ لتقدم مزامنة الباور: بلا دوران مستمر ولا نافذة تعطل الاستخدام.
/// «اكتمل» يختفي وحده؛ «جزئي» يبقى حتى يُضغط عليه أو تبدأ جولة جديدة (لا ندّعي الاكتمال).
class RxSyncStrip extends StatefulWidget {
  const RxSyncStrip({super.key, required this.queue, this.hideAfter = const Duration(seconds: 4)});

  final RxSyncQueue queue;
  final Duration hideAfter;

  @override
  State<RxSyncStrip> createState() => _RxSyncStripState();
}

class _RxSyncStripState extends State<RxSyncStrip> {
  Timer? _hide;
  bool _dismissed = false;
  RxSyncPhase _last = RxSyncPhase.idle;

  void _onChange() {
    final p = widget.queue.progress.value;
    if (p.phase == RxSyncPhase.running && _last != RxSyncPhase.running) {
      _dismissed = false;
    }
    _hide?.cancel();
    if (p.phase == RxSyncPhase.done) {
      _hide = Timer(widget.hideAfter, () {
        if (mounted) setState(() => _dismissed = true);
      });
    }
    _last = p.phase;
  }

  @override
  void initState() {
    super.initState();
    widget.queue.progress.addListener(_onChange);
  }

  @override
  void didUpdateWidget(covariant RxSyncStrip old) {
    super.didUpdateWidget(old);
    if (old.queue != widget.queue) {
      old.queue.progress.removeListener(_onChange);
      widget.queue.progress.addListener(_onChange);
    }
  }

  @override
  void dispose() {
    _hide?.cancel();
    widget.queue.progress.removeListener(_onChange);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<RxSyncProgress>(
        valueListenable: widget.queue.progress,
        builder: (context, p, _) {
          final msg = p.message;
          if (!p.visible || msg == null || _dismissed) {
            return const SizedBox.shrink();
          }
          final cs = Theme.of(context).colorScheme;
          final partial = p.phase == RxSyncPhase.partial;
          final color = partial ? SemanticColors.of(context).warn : cs.onSurfaceVariant;
          return GestureDetector(
            key: const ValueKey('rx-sync-strip'),
            behavior: HitTestBehavior.opaque,
            onTap: p.phase == RxSyncPhase.running
                ? null
                : () => setState(() => _dismissed = true),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(2, 4, 2, 2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(msg,
                      style: TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w700, color: color)),
                  if (p.phase == RxSyncPhase.running ||
                      p.phase == RxSyncPhase.paused)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(2),
                        child: LinearProgressIndicator(
                          minHeight: 2,
                          value: p.total == 0 ? null : p.done / p.total,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      );
}
