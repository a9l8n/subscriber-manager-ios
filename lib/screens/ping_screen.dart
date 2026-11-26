import 'dart:io';

import 'package:flutter/material.dart';

import '../services/app_state.dart';

class PingScreen extends StatefulWidget {
  const PingScreen({super.key});
  @override
  State<PingScreen> createState() => _PingScreenState();
}

class _PingSite {
  final String name;
  final String host;
  final IconData icon;
  final Color color;
  const _PingSite(this.name, this.host, this.icon, this.color);
}

class _PingScreenState extends State<PingScreen> {
  final _sites = <_PingSite>[
    const _PingSite('Google', 'www.google.com', Icons.g_mobiledata_rounded,
        Color(0xFF4285F4)),
    const _PingSite('YouTube', 'www.youtube.com', Icons.smart_display_rounded,
        Color(0xFFE53935)),
    const _PingSite('TikTok', 'www.tiktok.com', Icons.music_note_rounded,
        Color(0xFFDB2777)),
    const _PingSite('Instagram', 'www.instagram.com', Icons.camera_alt_outlined,
        Color(0xFFD9467B)),
    const _PingSite('Telegram', 't.me', Icons.send_rounded, Color(0xFF229ED9)),
  ];
  int _selected = 0;
  bool _running = false;
  int _failed = 0;
  final List<int> _times = [];
  String? _error;

  _PingSite get _site => _sites[_selected];
  int? get _average => _times.isEmpty
      ? null
      : (_times.reduce((a, b) => a + b) / _times.length).round();
  int? get _jitter {
    if (_times.length < 2) return null;
    var total = 0;
    for (var index = 1; index < _times.length; index++) {
      total += (_times[index] - _times[index - 1]).abs();
    }
    return total ~/ (_times.length - 1);
  }

  int get _loss => _failed * 20;

  Future<void> _run() async {
    if (_running) return;
    final testSite = _site;
    setState(() {
      _running = true;
      _failed = 0;
      _times.clear();
      _error = null;
    });
    var failed = 0;
    for (var attempt = 0; attempt < 5; attempt++) {
      final watch = Stopwatch()..start();
      try {
        final socket = await Socket.connect(testSite.host, 443,
            timeout: const Duration(seconds: 5));
        watch.stop();
        socket.destroy();
        if (mounted) setState(() => _times.add(watch.elapsedMilliseconds));
      } catch (_) {
        failed++;
      }
      if (attempt < 4)
        await Future<void>.delayed(const Duration(milliseconds: 350));
    }
    if (_times.isEmpty)
      _error =
          'تعذر الاتصال بـ ${testSite.host}. تحقق من الإنترنت أو جرّب موقعاً آخر.';
    _failed = failed;
    final historyValue = AppState.i.settings['pingHistory'];
    final history = historyValue is List
        ? historyValue
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList()
        : <Map<String, dynamic>>[];
    if (_times.isNotEmpty) {
      history.add({
        'host': testSite.host,
        'site': testSite.name,
        'averageMs': _average,
        'loss': failed * 20,
        'times': List<int>.from(_times),
        'createdAt': DateTime.now().toIso8601String()
      });
      await AppState.i.setSetting('pingHistory', history.take(300).toList());
    }
    if (mounted)
      setState(() {
        _running = false;
        if (failed > 0 && _times.isNotEmpty)
          _error = 'فقد اتصال في $failed من 5 محاولات';
      });
  }

  Future<void> _addSite() async {
    final controller = TextEditingController();
    final value = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
                title: const Text('إضافة موقع مخصص'),
                content: TextField(
                    controller: controller,
                    textDirection: TextDirection.ltr,
                    decoration: const InputDecoration(hintText: 'example.com')),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('إلغاء')),
                  FilledButton(
                      onPressed: () =>
                          Navigator.pop(context, controller.text.trim()),
                      child: const Text('إضافة'))
                ]));
    controller.dispose();
    if (value == null || value.isEmpty) return;
    final host =
        Uri.tryParse(value.contains('://') ? value : 'https://$value')?.host;
    if (host == null || !host.contains('.')) return;
    setState(() {
      _sites.add(
          _PingSite('مخصص', host, Icons.add_rounded, const Color(0xFF5088DC)));
      _selected = _sites.length - 1;
      _times.clear();
    });
  }

  List<Map<String, dynamic>> get _history {
    final value = AppState.i.settings['pingHistory'];
    return value is List
        ? value
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .where((item) => item['host'] == _site.host)
            .toList()
            .reversed
            .toList()
        : <Map<String, dynamic>>[];
  }

  @override
  Widget build(BuildContext context) {
    final average = _average;
    final statusColor = average == null
        ? const Color(0xFF8490A0)
        : average <= 60
            ? const Color(0xFF54C6A5)
            : average <= 150
                ? const Color(0xFFF3B43E)
                : const Color(0xFFE85E6A);
    return Container(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Column(children: [
        SizedBox(
            height: 94,
            child: ListView(
                scrollDirection: Axis.horizontal,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                children: [
                  ..._sites
                      .asMap()
                      .entries
                      .map((entry) => _siteButton(entry.key, entry.value)),
                  InkWell(
                      onTap: _addSite,
                      child: SizedBox(
                          width: 84,
                          child: Column(children: [
                            CircleAvatar(
                                backgroundColor:
                                    Theme.of(context).colorScheme.surface,
                                child: const Icon(Icons.add,
                                    color: Color(0xFF347EDF))),
                            const SizedBox(height: 4),
                            const Text('موقع مخصص',
                                style: TextStyle(fontSize: 11))
                          ]))),
                ])),
        Expanded(
            child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 128),
                children: [
              Card(
                  elevation: 3,
                  child: Padding(
                      padding: const EdgeInsets.all(18),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(children: [
                              CircleAvatar(
                                  backgroundColor: _site.color.withOpacity(.12),
                                  child: Icon(_site.icon, color: _site.color)),
                              const SizedBox(width: 10),
                              Expanded(
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.end,
                                      children: [
                                    Text(_site.name,
                                        style: const TextStyle(
                                            color: Colors.grey, fontSize: 12)),
                                    Text(_site.host,
                                        textAlign: TextAlign.right,
                                        style: const TextStyle(
                                            fontSize: 17,
                                            fontWeight: FontWeight.w800))
                                  ])),
                              Chip(label: Text(_running ? 'يفحص…' : 'متوقف'))
                            ]),
                            const SizedBox(height: 20),
                            Center(
                                child: Text(
                                    average == null ? '— ms' : '$average ms',
                                    style: TextStyle(
                                        fontSize: 40,
                                        fontWeight: FontWeight.w800,
                                        color: statusColor))),
                            Center(
                                child: Chip(
                                    avatar: Icon(
                                        _running
                                            ? Icons.more_horiz
                                            : Icons.circle,
                                        size: 13,
                                        color: statusColor),
                                    label: Text(_running
                                        ? 'جارٍ فحص الاتصال'
                                        : average == null
                                            ? 'بانتظار الفحص'
                                            : 'اكتمل الفحص'))),
                            const SizedBox(height: 12),
                            ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: const Row(children: [
                                  Expanded(
                                      child: ColoredBox(
                                          color: Color(0xFF8EDBC7),
                                          child: SizedBox(height: 7))),
                                  Expanded(
                                      child: ColoredBox(
                                          color: Color(0xFFFFD68A),
                                          child: SizedBox(height: 7))),
                                  Expanded(
                                      child: ColoredBox(
                                          color: Color(0xFFF5A8AF),
                                          child: SizedBox(height: 7)))
                                ])),
                            const Padding(
                                padding: EdgeInsets.only(top: 4),
                                child: Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text('سريع ≤60'),
                                      Text('مقبول ≤150'),
                                      Text('بطيء +150')
                                    ])),
                            const SizedBox(height: 17),
                            Row(children: [
                              Text('آخر ${_history.length} قراءة'),
                              const Spacer(),
                              Text('نتائج الاتصال: ${_times.length}/5',
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600))
                            ]),
                            const SizedBox(height: 8),
                            SizedBox(
                                height: 80,
                                child: _times.length < 2
                                    ? const Center(
                                        child: Text(
                                            'ستظهر القراءات هنا بعد الفحص',
                                            style:
                                                TextStyle(color: Colors.grey)))
                                    : CustomPaint(
                                        painter: _PingChartPainter(
                                            _times, statusColor))),
                            if (_error != null)
                              Padding(
                                  padding: const EdgeInsets.only(top: 7),
                                  child: Text(_error!,
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                          color: failedColor(_error!)))),
                          ]))),
              Row(children: [
                Expanded(
                    child: _statCard(
                        'المتوسط',
                        average == null ? '— ms' : '$average ms',
                        Icons.show_chart,
                        const Color(0xFF438FE5))),
                const SizedBox(width: 10),
                Expanded(
                    child: _statCard(
                        'فقد الاتصال',
                        _times.isEmpty && !_running
                            ? '—'
                            : _running
                                ? '…'
                                : '$_loss%',
                        Icons.trending_down,
                        const Color(0xFF718095)))
              ]),
              if (_jitter != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: Text('تذبذب الاتصال: $_jitter ms',
                        style:
                            const TextStyle(fontSize: 12, color: Colors.grey)),
                  ),
                ),
              const SizedBox(height: 10),
              Card(
                  child: ListTile(
                      leading: const Icon(Icons.info_outline),
                      title: const Text('طريقة القياس',
                          textAlign: TextAlign.right),
                      subtitle: Text(
                          'فتح اتصال TCP آمن إلى ${_site.host}:443؛ هذا يقيس الوصول للموقع وليس ICMP من الراوتر.',
                          textAlign: TextAlign.right))),
            ])),
        SafeArea(
            top: false,
            child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: SizedBox(
                    width: double.infinity,
                    height: 54,
                    child: FilledButton.icon(
                        onPressed: _running ? null : _run,
                        icon: _running
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.play_arrow_rounded),
                        label: Text(_running ? 'جارٍ الفحص…' : 'بدء الفحص'))))),
      ]),
    );
  }

  Widget _siteButton(int index, _PingSite site) => InkWell(
      onTap: () => setState(() {
            _selected = index;
            _times.clear();
            _error = null;
          }),
      child: SizedBox(
          width: 78,
          child: Column(children: [
            Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Theme.of(context).colorScheme.surface,
                    border: Border.all(
                        color: _selected == index
                            ? site.color
                            : Colors.transparent,
                        width: 3),
                    boxShadow: _selected == index
                        ? [
                            BoxShadow(
                                color: site.color.withOpacity(.25),
                                blurRadius: 8)
                          ]
                        : null),
                child: Icon(site.icon, color: site.color)),
            const SizedBox(height: 4),
            Text(site.name,
                maxLines: 1,
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: _selected == index
                        ? FontWeight.bold
                        : FontWeight.normal))
          ])));
  Widget _statCard(String label, String value, IconData icon, Color color) =>
      Card(
          child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Icon(icon, color: color),
                    Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(label,
                              style: const TextStyle(
                                  color: Colors.grey, fontSize: 12)),
                          Text(value,
                              style: TextStyle(
                                  color: color,
                                  fontSize: 17,
                                  fontWeight: FontWeight.bold))
                        ])
                  ])));
  Color failedColor(String text) =>
      text.contains('فقد') ? Colors.orange : Colors.red;
}

class _PingChartPainter extends CustomPainter {
  final List<int> values;
  final Color color;
  const _PingChartPainter(this.values, this.color);
  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = const Color(0xFFE2E5EB)
      ..strokeWidth = 1;
    for (var row = 1; row < 4; row++) {
      final y = size.height * row / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    if (values.length < 2) return;
    final maxValue = values
        .reduce((a, b) => a > b ? a : b)
        .toDouble()
        .clamp(1, double.infinity);
    final minValue = values.reduce((a, b) => a < b ? a : b).toDouble();
    final range = (maxValue - minValue).clamp(1, double.infinity);
    final path = Path();
    for (var index = 0; index < values.length; index++) {
      final x = values.length == 1
          ? size.width / 2
          : size.width * index / (values.length - 1);
      final y = size.height -
          ((values[index] - minValue) / range * (size.height * .75)) -
          size.height * .1;
      if (index == 0)
        path.moveTo(x, y);
      else
        path.lineTo(x, y);
    }
    canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round);
  }

  @override
  bool shouldRepaint(covariant _PingChartPainter oldDelegate) =>
      oldDelegate.values != values || oldDelegate.color != color;
}
