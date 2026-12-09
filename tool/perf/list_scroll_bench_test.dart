// قياس زمن بناء/تمرير قائمة أصناف كبيرة (3000) على المضيف عبر flutter_test.
// ليس قياس جهاز: يعطي ميزانية CPU للإطار على هذا الحاسوب فقط.
@Tags(['perf'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/core/theme.dart';
import 'package:wakeel_app/screens/inventory/inventory_screen.dart';
import 'package:wakeel_app/services/central/central_api_client.dart';
import 'package:wakeel_app/services/central/central_repositories.dart';
import 'package:wakeel_app/services/central/central_session.dart';
import 'package:wakeel_app/services/central/central_workspace.dart';

class _Mem implements CentralSessionStore {
  @override
  Future<void> clear() async {}
  @override
  Future<String?> read() async => null;
  @override
  Future<void> save(String token) async {}
}

/// مساحة عمل ببيانات عرض ثابتة (للمعاينة فقط؛ لا شبكة ولا حفظ).
class _Fixture extends CentralWorkspace {
  _Fixture()
      : super(CentralRepositories(
            client: CentralApiClient(
                config: CentralApiConfig([Uri.parse('https://127.0.0.1:1')])),
            store: _Mem()));

  @override
  Future<Map<String, dynamic>> read(String path,
      {Map<String, String>? query}) async {
    if (path.endsWith('/products')) {
      return {
        'items': [
          for (var i = 0; i < 3000; i++)
            {'id': 'p$i', 'name': 'صنف $i', 'salePrice': 1000 + i, 'minStock': 3, 'barcode': '69$i', 'trackSerials': false},
        ]
      };
    }
    if (path.endsWith('/stock')) {
      return {
        'items': [
          for (var i = 0; i < 3000; i++) {'productId': 'p$i', 'quantity': i % 50},
        ]
      };
    }
    if (path.endsWith('/invoices')) {
      return {
        'items': [
          {'id': 'i1', 'number': 1042, 'createdAt': '2026-12-08T10:00:00Z', 'totalMicro': 90000000000, 'dueMicro': 30000000000},
          {'id': 'i2', 'number': 1041, 'createdAt': '2026-12-07T10:00:00Z', 'totalMicro': 45000000000, 'dueMicro': 0},
        ]
      };
    }
    if (path.contains('/invoices/')) {
      return {
        'invoice': {'id': 'i1', 'kind': 'sale', 'totalMicro': 90000000000, 'paidMicro': 60000000000, 'dueMicro': 30000000000, 'profitMicro': 24000000000},
        'items': [
          {'id': 1, 'name': 'راوتر ZTE F670L', 'quantity': 2},
          {'id': 2, 'name': 'كيبل فايبر 50م', 'quantity': 1},
        ]
      };
    }
    if (path.endsWith('/customers') || path.endsWith('/suppliers')) {
      return {'items': [{'id': 'c1', 'name': 'زبون تجريبي'}]};
    }
    if (path.endsWith('/warranty-claims')) {
      return {
        'items': [
          {'id': 'w1', 'unitId': 'ZTEGC1234567', 'status': 'open', 'note': 'لا يوجد إشارة', 'revision': 1},
          {'id': 'w2', 'unitId': 'ZTEGC7654321', 'status': 'replaced', 'note': 'استبدال', 'revision': 2},
        ]
      };
    }
    return {'items': const []};
  }
}


void main() {
  testWidgets('تمرير قائمة 3000 صنف: متوسط ووقت أسوأ إطار', (tester) async {
    tester.view.physicalSize = const Size(1080, 2200);
    tester.view.devicePixelRatio = 2.6;
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.darkFor('midnight', null, schemeOnly: true),
        home: InventoryScreen(workspace: _Fixture())));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    final times = <int>[];
    final list = find.byType(Scrollable).last;
    for (var i = 0; i < 120; i++) {
      final sw = Stopwatch()..start();
      await tester.drag(list, const Offset(0, -400));
      await tester.pump(const Duration(milliseconds: 16));
      sw.stop();
      times.add(sw.elapsedMicroseconds);
    }
    times.sort();
    final avg = times.reduce((a, b) => a + b) / times.length / 1000;
    final p95 = times[(times.length * 0.95).floor()] / 1000;
    final worst = times.last / 1000;
    // ignore: avoid_print
    print('PERF scroll frames=${times.length} avg=${avg.toStringAsFixed(2)}ms p95=${p95.toStringAsFixed(2)}ms worst=${worst.toStringAsFixed(2)}ms');
    expect(p95, lessThan(16.7 * 4), reason: 'ميزانية مضيف متساهلة: ٤ إطارات');
  });
}
