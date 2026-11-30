import 'package:flutter/material.dart';

import '../widgets/tab_fade.dart';
import 'ping_screen.dart';
import 'speed_test_screen.dart';

/// تبويب «فحص النت»: يجمع قياس السرعة وفحص البنك (Ping) في مكان واحد.
class NetCheckScreen extends StatefulWidget {
  const NetCheckScreen({super.key});
  @override
  State<NetCheckScreen> createState() => _NetCheckScreenState();
}

class _NetCheckScreenState extends State<NetCheckScreen> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
        child: SizedBox(
          width: double.infinity,
          child: SegmentedButton<int>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(
                value: 0,
                icon: Icon(Icons.speed_rounded, size: 18),
                label: Text('سرعة النت')),
            ButtonSegment(
                value: 1,
                icon: Icon(Icons.network_ping_rounded, size: 18),
                label: Text('فحص البنك')),
          ],
          selected: {_tab},
          onSelectionChanged: (s) => setState(() => _tab = s.first),
          ),
        ),
      ),
      Expanded(
        child: TabFade(
          index: _tab,
          child: IndexedStack(index: _tab, children: const [
            SpeedTestScreen(),
            PingScreen(),
          ]),
        ),
      ),
    ]);
  }
}
