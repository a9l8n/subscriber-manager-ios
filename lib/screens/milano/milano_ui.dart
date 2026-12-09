import 'package:flutter/material.dart';
import '../../core/i18n.dart';

import '../../core/semantic_colors.dart';
import '../../services/messaging/gateway_models.dart';
import '../../services/messaging/milano_store.dart';
import '../../services/messaging/rules_engine.dart';

/// تسميات وألوان مشتركة لواجهات مركز الواتساب (لهجة عراقية، ألوان الثيم الدلالية).
class MilanoUi {
  static String status(MessageStatus s) => switch (s) {
        MessageStatus.scheduled => 'مجدولة',
        MessageStatus.queued => 'بالطابور',
        MessageStatus.held => 'محجوزة',
        MessageStatus.sending => 'تنرسل',
        MessageStatus.sent => 'انرسلت',
        MessageStatus.delivered => 'وصلت',
        MessageStatus.read => 'انقرت',
        MessageStatus.failed => 'فشلت',
        MessageStatus.cancelled => 'ملغاة',
        MessageStatus.simulated => 'محاكاة',
        MessageStatus.unknown => 'غير معروفة',
      };

  static Color statusColor(BuildContext c, MessageStatus s) {
    final sc = SemanticColors.of(c);
    return switch (s) {
      MessageStatus.sent || MessageStatus.delivered || MessageStatus.read => sc.ok,
      MessageStatus.held || MessageStatus.unknown => sc.warn,
      MessageStatus.failed => sc.bad,
      MessageStatus.cancelled || MessageStatus.simulated =>
        Theme.of(c).colorScheme.onSurfaceVariant,
      _ => sc.info,
    };
  }

  static String comm(String s) => switch (s) {
        'queued' => 'انحطت بطابور السيرفر',
        'opened' => 'انفتح واتساب للإرسال اليدوي',
        'simulated_sent' => 'محاكاة بالسيرفر — ما انرسلت',
        'simulated_local' => 'محاكاة محلية — ما انرسلت',
        'cancel_requested' => 'طلب إلغاء التذكيرات المعلّقة',
        'cancelled' => 'انلغت',
        'dismissed' => 'تجاهلتها من المراجعة',
        'stopped' => 'انوقفت المراسلات',
        'resumed' => 'رجعت المراسلات',
        'expired' => 'انتهت صلاحيتها قبل الإرسال — ما انرسلت',
        'manual_sent' => 'انرسلت يدوياً (مؤكد منك)',
        'sent_confirmed' => 'انرسلت فعلاً (مؤكد من السيرفر)',
        'retried' => 'إعادة محاولة',
        _ => s,
      };

  static IconData commIcon(String channel) => switch (channel) {
        'gateway' => Icons.dns_outlined,
        'manual' => Icons.touch_app_outlined,
        'dry' => Icons.science_outlined,
        _ => Icons.info_outline_rounded,
      };

  static String mode(SendMode m) => switch (m) {
        SendMode.manual => 'يدوي',
        SendMode.auto => 'تلقائي',
        SendMode.dryRun => 'تجربة',
        SendMode.off => 'متوقف',
      };

  static String ruleMode(RuleMode m) => switch (m) {
        RuleMode.auto => 'تلقائي',
        RuleMode.review => 'مراجعة',
        RuleMode.off => 'متوقفة',
      };

  static String consent(String s) => switch (s) {
        'granted' => 'موافق',
        'denied' => 'رافض',
        _ => 'غير محددة',
      };

  /// وقت بتوقيت بغداد.
  static String time(DateTime? utc) {
    if (utc == null) return '—';
    final l = Baghdad.local(utc);
    String two(int n) => n.toString().padLeft(2, '0');
    final h12 = l.hour % 12 == 0 ? 12 : l.hour % 12;
    return '${l.year}/${two(l.month)}/${two(l.day)}  ${two(h12)}:${two(l.minute)} ${l.hour < 12 ? 'ص' : 'م'}';
  }

  static String ago(DateTime? t, DateTime now) {
    if (t == null) return 'أبد';
    final d = now.difference(t.toUtc());
    if (d.inMinutes < 1) return 'هسه';
    if (d.inMinutes < 60) return Tr.p('قبل {0} دقيقة', [d.inMinutes]);
    if (d.inHours < 24) return Tr.p('قبل {0} ساعة', [d.inHours]);
    return Tr.p('قبل {0} يوم', [d.inDays]);
  }

  static const weekdays = <int, String>{
    6: 'السبت', 7: 'الأحد', 1: 'الاثنين', 2: 'الثلاثاء', 3: 'الأربعاء', 4: 'الخميس', 5: 'الجمعة',
  };
}

/// بطاقة بسيطة متناسقة مع الثيم (بلا توهج ولا ضبابية).
class MilanoCard extends StatelessWidget {
  final String title;
  final IconData icon;
  final Color? tone;
  final List<Widget> children;
  final Widget? trailing;

  /// البطاقة قابلة للضغط وتفتح التفاصيل المرتبطة.
  final VoidCallback? onTap;
  const MilanoCard(
      {super.key,
      required this.title,
      required this.icon,
      required this.children,
      this.tone,
      this.trailing,
      this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final c = tone ?? cs.primary;
    final radius = BorderRadius.circular(16);
    // Material بلون السطح: عناصر ListTile داخل البطاقة وأثر الضغط يرتسمون صح (بلا ظل)
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: cs.surfaceContainerLow,
        shape: RoundedRectangleBorder(
            borderRadius: radius, side: BorderSide(color: cs.outlineVariant.withOpacity(.7))),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
        onTap: onTap,
        child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(icon, size: 20, color: c),
          const SizedBox(width: 8),
          Expanded(
              child: Text(title,
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15))),
          if (trailing != null) trailing!,
        ]),
        const SizedBox(height: 8),
        ...children,
      ]),
        ),
        ),
      ),
    );
  }
}

class MilanoPill extends StatelessWidget {
  final String text;
  final Color color;
  const MilanoPill(this.text, this.color, {super.key});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: color.withOpacity(.12),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withOpacity(.45)),
        ),
        child: Text(text,
            style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w700)),
      );
}

class MilanoRow extends StatelessWidget {
  final String label, value;
  final Color? color;
  const MilanoRow(this.label, this.value, {super.key, this.color});
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
            flex: 5,
            child: Text(label, style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13))),
        Expanded(
            flex: 6,
            child: Text(value,
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: color))),
      ]),
    );
  }
}

/// معاينة رسالة كفقاعة محادثة واتساب (ألوان المحادثة ثابتة للوضوح، وتتبع الوضع الداكن).
class WhatsAppBubblePreview extends StatelessWidget {
  final String text;
  const WhatsAppBubblePreview(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = dark ? const Color(0xFF0B141A) : const Color(0xFFECE5DD);
    final bubble = dark ? const Color(0xFF005C4B) : const Color(0xFFDCF8C6);
    final fg = dark ? const Color(0xFFE9EDEF) : const Color(0xFF111B21);
    final meta = dark ? const Color(0xFF8696A0) : const Color(0xFF667781);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(14)),
      child: Align(
        alignment: AlignmentDirectional.centerEnd,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Container(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
            decoration: BoxDecoration(
              color: bubble,
              borderRadius: const BorderRadiusDirectional.only(
                topStart: Radius.circular(12),
                topEnd: Radius.circular(2),
                bottomStart: Radius.circular(12),
                bottomEnd: Radius.circular(12),
              ),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text.rich(
                  TextSpan(children: waFormat(text.isEmpty ? '(الرسالة فارغة)' : text)),
                  style: TextStyle(color: fg, fontSize: 14, height: 1.35)),
              const SizedBox(height: 4),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                Text(Tr.t('10:00 ص'), style: TextStyle(color: meta, fontSize: 11)),
                const SizedBox(width: 4),
                Icon(Icons.done_all_rounded, size: 15, color: meta),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}

/// تنسيق واتساب للمعاينة: *عريض* _مائل_ ~مشطوب~ ```ثابت```.
List<InlineSpan> waFormat(String text) {
  final re = RegExp(r'```([\s\S]+?)```|\*([^*\n]+)\*|_([^_\n]+)_|~([^~\n]+)~');
  final out = <InlineSpan>[];
  var i = 0;
  for (final m in re.allMatches(text)) {
    if (m.start > i) out.add(TextSpan(text: text.substring(i, m.start)));
    if (m.group(1) != null) {
      out.add(TextSpan(text: m.group(1), style: const TextStyle(fontFamily: 'monospace')));
    } else if (m.group(2) != null) {
      out.add(TextSpan(text: m.group(2), style: const TextStyle(fontWeight: FontWeight.w800)));
    } else if (m.group(3) != null) {
      out.add(TextSpan(text: m.group(3), style: const TextStyle(fontStyle: FontStyle.italic)));
    } else {
      out.add(TextSpan(
          text: m.group(4), style: const TextStyle(decoration: TextDecoration.lineThrough)));
    }
    i = m.end;
  }
  if (i < text.length) out.add(TextSpan(text: text.substring(i)));
  return out;
}
