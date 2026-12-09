// بيانات عرض ثابتة (بلا شبكة) للمعاينات واختبارات الجهاز؛ لا تُستعمل في التطبيق.
import 'dart:async';

import 'package:wakeel_app/core/i18n.dart';
import 'package:wakeel_app/services/central/central_api_client.dart';
import 'package:wakeel_app/services/central/central_repositories.dart';
import 'package:wakeel_app/services/central/central_session.dart';
import 'package:wakeel_app/services/central/central_workspace.dart';

class DemoMem implements CentralSessionStore {
  @override
  Future<void> clear() async {}
  @override
  Future<String?> read() async => null;
  @override
  Future<void> save(String token) async {}
}

enum DemoMode { normal, dense, empty, loading, error, longText, big }

const _namesAr = ['راوتر ZTE F670L', 'كيبل فايبر 50م', 'موصل SC/APC', 'محوّل طاقة 12V', 'ONU Huawei HG8145', 'علبة توزيع FAT 8', 'أداة تعرية فايبر'];
const _namesEn = ['ZTE F670L router', 'Fiber cable 50m', 'SC/APC connector', '12V power adapter', 'Huawei HG8145 ONU', 'FAT 8 distribution box', 'Fiber stripper'];
const _longName = 'راوتر ألياف ضوئية ثنائي النطاق ZTE F670L الإصدار الثاني مع كفالة ممتدة وملحقات التركيب الكاملة';

/// مساحة عمل ببيانات عرض ثابتة (للمعاينة فقط؛ لا شبكة ولا حفظ).
class DemoWorkspace extends CentralWorkspace {
  DemoWorkspace([this.mode = DemoMode.normal])
      : super(CentralRepositories(
            client: CentralApiClient(config: CentralApiConfig([Uri.parse('https://127.0.0.1:1')])),
            store: DemoMem()));
  final DemoMode mode;

  @override
  Future<Map<String, dynamic>> read(String path, {Map<String, String>? query}) async {
    if (mode == DemoMode.loading) return Completer<Map<String, dynamic>>().future;
    if (mode == DemoMode.error) throw StateError(Tr.t('بيانات غير محدثة'));
    final names = Tr.isEnglish ? _namesEn : _namesAr;
    final count = mode == DemoMode.big ? 3000 : mode == DemoMode.dense ? 60 : (mode == DemoMode.empty ? 0 : names.length);
    String nameOf(int i) => mode == DemoMode.longText && i % 2 == 0 ? _longName : '${names[i % names.length]}${i >= names.length ? ' ${i + 1}' : ''}';
    // يحترم عقد الترقيم كالسيرفر الحقيقي: limit/offset وtotal.
    final limit = int.tryParse(query?['limit'] ?? '') ?? count;
    final offset = int.tryParse(query?['offset'] ?? '') ?? 0;
    final end = (offset + limit) > count ? count : offset + limit;
    if (path.endsWith('/products')) {
      return {
        'total': count,
        'items': [
          for (var i = offset; i < end; i++)
            {'id': 'p$i', 'name': nameOf(i), 'salePrice': [45000, 12000, 1500, 7000, 38000, 15000, 22000][i % 7], 'minStock': [3, 10, 50, 5, 4, 6, 2][i % 7], 'barcode': i % 2 == 0 ? '69212345678${i % 10}' : '', 'trackSerials': i % 7 == 0 || i % 7 == 4},
        ]
      };
    }
    if (path.endsWith('/stock')) {
      return {
        'items': [
          for (var i = offset; i < end; i++)
            {'productId': 'p$i', 'quantity': [2, 40, 120, 0, 9, 3, 11][i % 7], 'avgCost': [31000, 8500, 900, 4500, 27000, 10000, 15000][i % 7]},
        ]
      };
    }
    if (path.endsWith('/invoices')) {
      final n = mode == DemoMode.empty ? 0 : (mode == DemoMode.dense ? 40 : 2);
      return {
        'items': [
          for (var i = 0; i < n; i++)
            {'id': 'i$i', 'number': 1042 - i, 'createdAt': '2026-12-${(8 - i % 8).toString().padLeft(2, '0')}T10:00:00Z', 'totalMicro': (45000 + i * 7000) * 1000000, 'dueMicro': i % 3 == 0 ? 30000 * 1000000 : 0},
        ]
      };
    }
    if (path.contains('/invoices/')) {
      return {
        'invoice': {'id': 'i1', 'kind': 'sale', 'totalMicro': 90000 * 1000000, 'paidMicro': 60000 * 1000000, 'dueMicro': 30000 * 1000000, 'profitMicro': 24000 * 1000000},
        'items': [
          {'id': 1, 'name': mode == DemoMode.longText ? _longName : names[0], 'quantity': 2},
          {'id': 2, 'name': names[1], 'quantity': 1},
          {'id': 3, 'name': names[2], 'quantity': 10},
        ]
      };
    }
    if (path.endsWith('/customers') || path.endsWith('/suppliers')) {
      return {'items': [{'id': 'c1', 'name': Tr.isEnglish ? 'Sample customer' : 'زبون تجريبي'}]};
    }
    if (path.endsWith('/warranty-claims')) {
      final n = mode == DemoMode.empty ? 0 : (mode == DemoMode.dense ? 30 : 4);
      const st = ['open', 'replaced', 'repaired', 'rejected', 'refunded'];
      return {
        'items': [
          for (var i = 0; i < n; i++)
            {'id': 'w$i', 'unitId': 'ZTEGC${1234567 + i}', 'status': st[i % st.length], 'note': mode == DemoMode.longText ? 'لا يوجد إشارة ضوئية على المنفذ الأول وتكرر الانقطاع بعد تحديث البرنامج الثابت ويحتاج فحصاً في المختبر' : (Tr.isEnglish ? 'No signal' : 'لا يوجد إشارة'), 'revision': 1},
        ]
      };
    }
    if (path.endsWith('/messaging/state')) {
      return {'emergencyStop': null, 'quietHours': null, 'sendMode': 'auto'};
    }
    if (path.endsWith('/messaging/outbox')) {
      final n = mode == DemoMode.empty ? 0 : 5;
      return {
        'pending': n,
        'items': [
          for (var i = 0; i < n; i++) {'opId': 'o$i', 'kind': i % 2 == 0 ? 'debt_reminder' : 'renewal', 'status': i == 3 ? 'failed' : 'queued', 'error': i == 3 ? 'gateway timeout' : ''},
        ]
      };
    }
    return {'items': const []};
  }
}

