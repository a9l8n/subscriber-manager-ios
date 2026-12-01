// اختبارات منطق محرك التشخيص (بلا شبكة): flutter test test/diag_logic_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/diag_engine.dart';
import 'package:wakeel_app/services/net_probe.dart';

TransferResult _tr(double mbps,
        {double cv = 0.05, int ms = 6000, List<String> warn = const []}) =>
    TransferResult(
      mbps: mbps,
      series: List.generate(20, (i) => mbps * (1 + (i.isEven ? cv : -cv))),
      streams: 4,
      bytes: 1000000,
      measuredMs: ms,
      failures: 0,
      server: 'x',
      warnings: warn,
    );

LatencyResult _lat({int n = 20, int failed = 0, int base = 30}) =>
    LatencyResult.from(List.generate(n, (i) => base + (i % 3)), failed);

ServerStat _srv({int med = 30, double sd = 3, String? colo, bool edge = true}) =>
    ServerStat(
        DiagServer('s', (b) => 'https://s/$b', null,
            scope: edge ? 'edge' : 'intl'),
        med,
        sd,
        5,
        5,
        colo,
        true);

void main() {
  const quick = ModeSpec.quick;

  group('زمن الاستجابة: HTTPS وليس ICMP', () {
    test('الطلبات الفاشلة تُحسب failPct ولا تدخل بالعينات', () {
      final l = LatencyResult.from([30, 32, 31, 30, 33, 31, 30, 29], 2);
      expect(l.samples.length, 8);
      expect(l.failPct, closeTo(20, 0.01));
      expect(l.median, inInclusiveRange(29, 33));
    });
    test('التذبذب = متوسط الفرق المطلق بين عينتين متتاليتين', () {
      final l = LatencyResult.from([10, 20, 10, 20], 0);
      expect(l.jitter, 10);
    });
  });

  group('موثوقية القياس', () {
    test('قياس جيد ومستقر ≥ 80', () {
      final c = Confidence.compute(
          mode: quick,
          lat: _lat(n: 10),
          dl: _tr(90, ms: 5000),
          ul: _tr(40, ms: 4000),
          server: _srv(),
          link: 'ethernet');
      expect(c.score, greaterThanOrEqualTo(80));
    });
    test('بيانات الموبايل تحدّ الثقة بـ 35', () {
      final c = Confidence.compute(
          mode: quick,
          lat: _lat(n: 10),
          dl: _tr(90, ms: 5000),
          ul: _tr(40, ms: 4000),
          server: _srv(),
          link: 'mobile');
      expect(c.score, lessThanOrEqualTo(35));
    });
    test('تغيّر الاتصال يصفّر سلامة القياس', () {
      final c = Confidence.compute(
          mode: quick,
          lat: _lat(n: 10),
          dl: _tr(90, ms: 5000),
          ul: _tr(40, ms: 4000),
          server: _srv(),
          link: 'wifi',
          linkChanged: true);
      expect(c.parts['سلامة القياس'], 0);
    });
    test('تذبذب السرعة والخادم يخفضان الثقة', () {
      final good = Confidence.compute(
          mode: quick,
          lat: _lat(n: 10),
          dl: _tr(90, ms: 5000),
          ul: _tr(40, ms: 4000),
          server: _srv(),
          link: 'ethernet');
      final bad = Confidence.compute(
          mode: quick,
          lat: _lat(n: 10),
          dl: _tr(90, cv: 0.6, ms: 5000),
          ul: _tr(40, cv: 0.7, ms: 4000),
          server: _srv(med: 40, sd: 40),
          link: 'ethernet');
      expect(bad.score, lessThan(good.score - 20));
    });
    test('ضغط الرد يخفض السلامة', () {
      final c = Confidence.compute(
          mode: quick,
          lat: _lat(n: 10),
          dl: _tr(90, ms: 5000, warn: ['compressed']),
          ul: _tr(40, ms: 4000),
          server: _srv(),
          link: 'ethernet');
      expect(c.parts['سلامة القياس'], lessThan(20));
    });
    test('بلا تحميل = ثقة منخفضة', () {
      final c = Confidence.compute(
          mode: quick, lat: _lat(n: 10), server: _srv(), link: 'ethernet');
      expect(c.score, lessThan(55));
    });
  });

  group('سرعة الباقة من الـAPI فقط', () {
    test('لا تُستنتج من اسم الباقة', () {
      final row = {
        'bundle': {'displayValue': 'FTTH Basic 50', 'name': 'Basic50'},
      };
      expect(PlanSpeed.fromPortal(row), isNull);
    });
    test('حقل بوحدة صريحة', () {
      final r = PlanSpeed.fromPortal({
        'bundle': {'downloadSpeedMbps': 50}
      });
      expect(r?.mbps, 50);
      expect(r?.source, 'bundle.downloadSpeedMbps');
    });
    test('تحويل Kbps و Gbps', () {
      expect(
          PlanSpeed.fromPortal({
            'self': {'speedKbps': 35000}
          })?.mbps,
          35);
      expect(
          PlanSpeed.fromPortal({
            'plan': {'maxSpeedGbps': 1}
          })?.mbps,
          1000);
    });
    test('كائن value/unit', () {
      expect(
          PlanSpeed.fromPortal({
            'bundle': {
              'speed': {'value': 100, 'unit': 'Mbps'}
            }
          })?.mbps,
          100);
    });
    test('رقم بلا وحدة لا يُخمَّن', () {
      expect(
          PlanSpeed.fromPortal({
            'bundle': {'speed': 50}
          }),
          isNull);
    });
  });

  group('فئة ONU', () {
    test('الموديل غير المعروف: B+ غير مؤكدة', () {
      final s = OnuSpec.resolve('HG8xyz');
      expect(s.cls, 'B+');
      expect(s.confirmed, isFalse);
    });
    test('اختيار المستخدم يؤكد الفئة', () {
      final s = OnuSpec.resolve('HG8xyz', userClass: 'C+');
      expect(s.cls, 'C+');
      expect(s.confirmed, isTrue);
      expect(s.sensitivity, -32);
    });
    test('نفس RX يُقيَّم حسب الفئة', () {
      final b = OnuReading(rxDbm: -28.0, spec: OnuSpec.forClass('B+'));
      final c = OnuReading(rxDbm: -28.0, spec: OnuSpec.forClass('C+'));
      expect(b.rxRating.$2, 2); // أقل من حساسية B+
      expect(c.rxRating.$2, 0); // ضمن مدى C+
    });
    test('الهامش حسب الفئة', () {
      final c = OnuReading(rxDbm: -25.0, spec: OnuSpec.forClass('C+'));
      expect(c.marginDb, closeTo(7, 0.001));
    });
  });

  group('موقع الخادم', () {
    test('Cloudflare داخل العراق = محلي مؤكد', () {
      expect(_srv(colo: 'BGW').locality, 'local');
    });
    test('Cloudflare خارج العراق = دولي', () {
      expect(_srv(colo: 'DXB', med: 40).locality, 'international');
    });
    test('CDN بلا موقع معروف وزمن قصير = قريب غير مؤكد', () {
      expect(_srv(med: 20).locality, 'nearby');
    });
    test('خادم ثابت = دولي دائماً', () {
      expect(_srv(edge: false, med: 10).locality, 'international');
    });
  });

  group('التشخيص لا يكون قطعياً بدون قياسات كافية', () {
    DiagInput input({
      double? dl = 90,
      double? ul = 40,
      int? ping = 30,
      String link = 'ethernet',
      bool changed = false,
      double? plan,
      Confidence? conf,
    }) =>
        DiagInput(
          dl: dl,
          ul: ul,
          ping: ping,
          jitter: ping == null ? null : 5,
          httpFail: 0,
          link: link,
          linkChanged: changed,
          planMbps: plan,
          confidence: conf ??
              Confidence.compute(
                  mode: quick,
                  lat: _lat(n: 10),
                  dl: dl == null ? null : _tr(dl, ms: 5000),
                  ul: ul == null ? null : _tr(ul, ms: 4000),
                  server: _srv(),
                  link: link),
        );

    test('بدون تحميل: لا درجة ولا نسب أسباب', () {
      final r = DiagAnalyzer.analyze(input(dl: null, ul: null, ping: null));
      expect(r.score, isNull);
      expect(r.conclusive, isFalse);
      expect(
          r.findings
              .any((f) => const {'wifi', 'router', 'congestion', 'plan'}.contains(f.area)),
          isFalse);
      expect(r.findings.first.title, contains('تشخيص قطعي'));
    });
    test('بيانات الموبايل: غير قطعي', () {
      final r = DiagAnalyzer.analyze(input(link: 'mobile'));
      expect(r.conclusive, isFalse);
    });
    test('تغيّر الاتصال: غير قطعي', () {
      final r = DiagAnalyzer.analyze(input(changed: true));
      expect(r.conclusive, isFalse);
    });
    test('قياس سليم: قطعي ودرجة عالية', () {
      final r = DiagAnalyzer.analyze(input(plan: 100));
      expect(r.conclusive, isTrue);
      expect(r.score, isNotNull);
      expect(r.score!, greaterThan(70));
    });
    test('بدون سرعة باقة لا تظهر نتائج مقارنة بالباقة', () {
      final r = DiagAnalyzer.analyze(input(dl: 3));
      expect(r.planRatio, isNull);
    });
    test('ثقة الاستنتاجات محدودة عند ضعف الموثوقية', () {
      final lowConf = Confidence.compute(
          mode: quick, lat: _lat(n: 10), dl: _tr(10, cv: 0.7, ms: 2000),
          server: _srv(med: 40, sd: 40), link: 'wifi');
      final r = DiagAnalyzer.analyze(input(dl: 10, plan: 100, link: 'wifi', conf: lowConf));
      for (final f in r.findings) {
        expect(f.confidence, lessThanOrEqualTo(90));
      }
    });
  });

  test('OnuError لا يحمل أي نص حساس', () {
    const e = OnuError('login');
    expect(e.toString(), 'OnuError(login)');
  });
}
