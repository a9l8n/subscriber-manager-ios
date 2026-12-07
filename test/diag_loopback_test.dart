// اختبارات دقة واستقرار المحرك الحقيقي على خادم محلي بسرعة معروفة (الحقيقة المرجعية).
// تعمل على الحاسوب بلا إنترنت:  flutter test test/diag_loopback_test.dart
// الاختبارات الحساسة لسرعة الجهاز موسومة tags: ['perf'] وتُشغَّل منفصلة (انظر dart_test.yaml و tool/ci_quality_gate.sh).
// الفكرة: الخادم يحدّد السرعة بدقة، والمحرك يقيسها، ونقارن.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/diag_engine.dart';
import 'package:wakeel_app/services/net_probe.dart';

/// خادم تجريبي: يرسل/يستقبل بسرعة إجمالية ثابتة [mbps] موزعة على كل الاتصالات.
class _Lab {
  late HttpServer server;
  double mbps;
  int delayMs; // تأخير قبل الرد (لاختبار اختيار الخادم)
  double failRatio; // نسبة طلبات تفشل بـ500
  final List<HttpRequest> seen = [];
  final List<Map<String, String>> headers = [];
  final List<String> queries = [];
  final _clock = Stopwatch()..start();
  int _free = 0;
  int active = 0; // طلبات قيد المعالجة بالخادم الآن
  int upBytes = 0; // بايتات مستلمة فعلاً بالخادم (/up)
  int downBytes = 0; // بايتات مكتوبة فعلاً بالخادم (/down)

  _Lab({this.mbps = 40, this.delayMs = 0, this.failRatio = 0});

  int get port => server.port;

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final rnd = math.Random(1);
    final paceBytes = piece;
    final downloadBuffer = Uint8List(paceBytes)..fillRange(0, paceBytes, 7);
    server.listen((req) async {
      active++;
      try {
      headers.add({
        'cache-control': req.headers.value('cache-control') ?? '',
        'accept-encoding': req.headers.value('accept-encoding') ?? '',
      });
      queries.add(req.uri.queryParameters['r'] ?? '');
      if (delayMs > 0) await Future<void>.delayed(Duration(milliseconds: delayMs));
      if (failRatio > 0 && rnd.nextDouble() < failRatio) {
        req.response.statusCode = 500;
        await req.response.close();
        return;
      }
      if (req.uri.path == '/down') {
        final n = int.parse(req.uri.queryParameters['bytes'] ?? '1000');
        // سوكيت خام: نكتشف إغلاق العميل فوراً (FIN) ونتوقف عن الكتابة. عبر HttpResponse
        // قد يستمر الكاتب بحجز الخط المشترك بعد انتهاء القياس ويسرق سرعة القياس التالي.
        // العميل قد يقطع الاتصال قبل فصل السوكيت (طلب ملغى): detachSocket يرمي حينها، وهذا ليس فشل اختبار.
        Socket socket;
        try {
          socket = await req.response.detachSocket(writeHeaders: false);
        } catch (_) {
          return;
        }
        var gone = false;
        socket.listen((_) {}, onDone: () => gone = true, onError: (Object _) => gone = true,
            cancelOnError: true);
        try {
          socket.add(
              'HTTP/1.1 200 OK\r\ncontent-length: $n\r\ncontent-type: application/octet-stream\r\nconnection: close\r\n\r\n'
                  .codeUnits);
          var left = n;
          while (left > 0 && !gone) {
            final k = math.min(paceBytes, left);
            await _pace(k);
            if (gone) break;
            socket.add(k == paceBytes
                ? downloadBuffer
                : Uint8List.sublistView(downloadBuffer, 0, k));
            await socket.flush();
            downBytes += k;
            left -= k;
          }
          await socket.close();
        } catch (_) {
        } finally {
          socket.destroy();
        }
      } else if (req.uri.path == '/up') {
        try {
          // أحجام قراءات TCP غير ثابتة. نجمعها قبل حجز دورها على الخط،
          // لتجنّب مؤقّت لكل قراءة صغيرة عند سرعة 1Gbps.
          var pending = 0;
          await for (final c in req) {
            pending += c.length;
            if (pending >= paceBytes) {
              await _pace(pending);
              upBytes += pending;
              pending = 0;
            }
          }
          if (pending > 0) {
            await _pace(pending);
            upBytes += pending;
          }
          req.response.statusCode = 200;
          await req.response.close();
        } catch (_) {}
      } else {
        req.response.statusCode = 404;
        await req.response.close();
      }
      } finally {
        active--;
      }
    }, onError: _onServerError);
  }

  /// أخطاء متوقعة فقط: العميل يقطع الاتصال (RST) قبل قبوله أو أثناء الإغلاق. تُعدّ ولا تُخفى.
  /// أي خطأ آخر يُسجَّل بـ[unexpected] ويفشل الاختبار عند [stop] بدل أن يظهر بعد انتهائه.
  int resets = 0;
  final List<Object> unexpected = [];
  bool _stopped = false;

  static const _resetCodes = {
    54, // ECONNRESET (macOS/iOS)
    53, // ECONNABORTED (macOS)
    104, // ECONNRESET (Linux)
    103, // ECONNABORTED (Linux)
    32, // EPIPE
    10054, // WSAECONNRESET (ويندوز)
    10053, // WSAECONNABORTED (ويندوز)
  };

  void _onServerError(Object e, StackTrace st) {
    if (e is SocketException && _resetCodes.contains(e.osError?.errorCode)) {
      resets++;
    } else {
      unexpected.add('$e\n$st');
    }
  }

  /// يحجز زمن إرسال/استقبال [bytes] على الخط المشترك (يحاكي سرعة الخط).
  /// البايتات تُعدّ «وصلت» عند نهاية خانتها الزمنية لا بدايتها (خط فيزيائي): وإلا يُحسب
  /// آخر مقطع من كل طلب قبل أوانه فتظهر سرعة أعلى من الخط على السرعات البطيئة.
  Future<void> _pace(int bytes) async {
    final now = _clock.elapsedMicroseconds;
    _free = math.max(_free, now) + (bytes * 8 / mbps).round();
    await Future<void>.delayed(Duration(microseconds: _free - now));
  }

  /// حجم المقطع يتناسب مع سرعة الخط (≈5ms): مؤقّتات الحدث بدقة ~1ms فلا تكفي 16KB للسرعات العالية.
  int get piece => (mbps * 125000 * 0.005).round().clamp(16384, 2000000);

  DiagServer asServer({String name = 'lab'}) => _serverAt(port, name: name);

  /// يغلق الخادم بترتيب نظيف: لا قبول جديد، ثم ننتظر انتهاء المعالجات الجارية (سقف 3 ث)
  /// قبل إنهاء الاختبار، فلا يصل أي خطأ سوكيت بعد اكتماله. الأخطاء غير المتوقعة تُرمى هنا.
  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    await server.close(force: true);
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (active > 0 && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    // فرصة لإيصال أي خطأ RST متأخر لمعالج onError داخل نطاق الاختبار نفسه
    await Future<void>.delayed(const Duration(milliseconds: 50));
    if (unexpected.isNotEmpty) {
      throw StateError('أخطاء غير متوقعة بخادم المختبر: ${unexpected.join('\n---\n')}');
    }
  }
}

DiagServer _serverAt(int port, {String name = 'lab'}) {
  final base = 'http://127.0.0.1:$port';
  return DiagServer(name, (bytes) => '$base/down?bytes=$bytes', '$base/up',
      scope: 'intl');
}

/// يستقبل خادم الرفع البيانات على حلقة أحداث مستقلة، كي لا يتقاسم تحليل
/// جسم HTTP وإرساله وقت العازل نفسه عند قياس الوصلات السريعة.
class _UploadLab {
  final int _port;
  final SendPort _control;
  final Future<(int, int)> _done;
  var _stopping = false;

  _UploadLab(this._port, this._control, this._done);

  static Future<_UploadLab> start(double mbps) async {
    final ready = ReceivePort();
    final reply = ready.sendPort;
    final done = Isolate.run(() => _serve(mbps, reply));
    try {
      final (port, control) = await Future.any([
        ready.first.then((value) => value as (int, SendPort)),
        done.then<(int, SendPort)>(
            (_) => throw StateError('Upload lab stopped before binding')),
      ]);
      return _UploadLab(port, control, done);
    } finally {
      ready.close();
    }
  }

  static Future<(int, int)> _serve(double mbps, SendPort ready) async {
    final lab = _Lab(mbps: mbps);
    await lab.start();
    final control = ReceivePort();
    ready.send((lab.port, control.sendPort));
    await control.first;
    control.close();
    final stats = (lab.upBytes, lab.active);
    await lab.stop();
    return stats;
  }

  DiagServer asServer() => _serverAt(_port);

  Future<(int, int)> stop() {
    if (!_stopping) {
      _stopping = true;
      _control.send(null);
    }
    return _done;
  }
}

void main() {
  // مدة قصيرة لتسريع الاختبار: إحماء 2 ث + قياس ≥ 3 ث
  const spec = ModeSpec(DiagMode.quick, 'test', 6, 6, 6, 3, 6, false);

  group('دقة السرعة مقابل خط معروف', () {
    for (final target in [5.0, 8.0, 10.0, 20.0, 40.0, 60.0, 100.0, 120.0, 300.0, 500.0, 1000.0]) {
      test('تحميل $target Mbps ضمن ±10%', () async {
        final lab = _Lab(mbps: target);
        await lab.start();
        addTearDown(lab.stop);
        final r = await DiagEngine.download(
            lab.asServer(), spec, CancelToken(), (_, __) {});
        expect(r, isNotNull);
        final err = (r!.mbps - target).abs() / target;
        // ignore: avoid_print
        print('down target=$target measured=${r.mbps.toStringAsFixed(2)} '
            'err=${(err * 100).toStringAsFixed(1)}% streams=${r.streams} cv=${r.cv.toStringAsFixed(2)}');
        expect(err, lessThan(0.10));
      }, timeout: const Timeout(Duration(seconds: 40)), tags: ['perf']);

      test('رفع $target Mbps ضمن ±15%', () async {
        final lab = await _UploadLab.start(target);
        addTearDown(lab.stop);
        final r = await DiagEngine.upload(
            lab.asServer(), spec, CancelToken(), (_, __) {});
        expect(r, isNotNull);
        final err = (r!.mbps - target).abs() / target;
        final (upBytes, active) = await lab.stop();
        expect(r.bytes, lessThanOrEqualTo(upBytes),
            reason: 'الخادم لا يؤكد دفعة قبل استلامها وانتظار موعدها على الخط');
        // ignore: avoid_print
        print('up target=$target measured=${r.mbps.toStringAsFixed(2)} '
            'err=${(err * 100).toStringAsFixed(1)}% serverAccepted=$upBytes clientConfirmed=${r.bytes} '
            'streams=${r.streams} activeAtEnd=$active');
        expect(err, lessThan(0.15));
      }, timeout: const Timeout(Duration(seconds: 40)), tags: ['perf']);
    }

    test('ثبات: 5 تحميلات متتالية بتباين < 5%', () async {
      final lab = _Lab(mbps: 50);
      await lab.start();
      addTearDown(lab.stop);
      final v = <double>[];
      for (var i = 0; i < 5; i++) {
        final staleAtStart = lab.active; // اتصالات قديمة لم تُغلق بالخادم قبل بدء هذا القياس
        final wrote0 = lab.downBytes;
        final r = await DiagEngine.download(
            lab.asServer(), spec, CancelToken(), (_, __) {});
        v.add(r!.mbps);
        // ignore: avoid_print
        print('repeat run#$i mbps=${r.mbps.toStringAsFixed(1)} streams=${r.streams} '
            'failures=${r.failures} lab.requests=${lab.queries.length} staleAtStart=$staleAtStart '
            'serverWrote=${lab.downBytes - wrote0} clientGot=${r.bytes} lab.activeAtEnd=${lab.active}');
      }
      final mean = v.reduce((a, b) => a + b) / v.length;
      final sd = math.sqrt(
          v.map((x) => (x - mean) * (x - mean)).reduce((a, b) => a + b) /
              v.length);
      // ignore: avoid_print
      print('repeat values=${v.map((x) => x.toStringAsFixed(1)).toList()}');
      // ignore: avoid_print
      print('repeat mean=${mean.toStringAsFixed(2)} cv=${(sd / mean * 100).toStringAsFixed(2)}%');
      expect(sd / mean, lessThan(0.05));
    }, timeout: const Timeout(Duration(seconds: 120)), tags: ['perf']);
  });

  group('جلسات القياس والاتصالات المتبقية', () {
    const quickSpec = ModeSpec(DiagMode.quick, 'test', 6, 4, 4, 2, 4, false);

    test('بعد كل جلسة لا يبقى أي اتصال حيّ بالعميل ولا بالخادم', () async {
      final lab = _Lab(mbps: 20);
      await lab.start();
      addTearDown(lab.stop);
      for (var i = 0; i < 3; i++) {
        final r = await DiagEngine.download(
            lab.asServer(), quickSpec, CancelToken(), (_, __) {});
        expect(r, isNotNull);
        expect(r!.warnings, isNot(contains('stale_connections')));
        expect(DiagEngine.liveConnections, 0, reason: 'بعد التحميل #$i');
        final u = await DiagEngine.upload(
            lab.asServer(), quickSpec, CancelToken(), (_, __) {});
        expect(u, isNotNull);
        expect(DiagEngine.liveConnections, 0, reason: 'بعد الرفع #$i');
      }
    }, timeout: const Timeout(Duration(seconds: 90)));

    test('الخادم لا يحتفظ بطلبات قديمة بعد إغلاق العميل', () async {
      final lab = _Lab(mbps: 20);
      await lab.start();
      addTearDown(lab.stop);
      await DiagEngine.download(lab.asServer(), quickSpec, CancelToken(), (_, __) {});
      await DiagEngine.upload(lab.asServer(), quickSpec, CancelToken(), (_, __) {});
      await Future<void>.delayed(const Duration(milliseconds: 800));
      expect(lab.active, 0, reason: 'طلبات قديمة ما زالت عند الخادم');
    }, timeout: const Timeout(Duration(seconds: 60)), tags: ['perf']);

    test('الإلغاء يغلق كل الاتصالات والموارد', () async {
      final lab = _Lab(mbps: 20);
      await lab.start();
      addTearDown(lab.stop);
      final t = CancelToken();
      Timer(const Duration(milliseconds: 1200), t.cancel);
      final r = await DiagEngine.download(lab.asServer(), quickSpec, t, (_, __) {});
      expect(r, isNull);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(DiagEngine.liveConnections, 0);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('الإلغاء أثناء الرفع يغلق كل الاتصالات', () async {
      final lab = _Lab(mbps: 20);
      await lab.start();
      addTearDown(lab.stop);
      final t = CancelToken();
      Timer(const Duration(milliseconds: 1200), t.cancel);
      final r = await DiagEngine.upload(lab.asServer(), quickSpec, t, (_, __) {});
      expect(r, isNull);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(DiagEngine.liveConnections, 0);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('جلستان متزامنتان تُنفَّذان تباعاً لا معاً (لا تقاسم للخط)', () async {
      final lab = _Lab(mbps: 20);
      await lab.start();
      addTearDown(lab.stop);
      var maxLive = 0;
      void watch(double _, int __) {
        if (DiagEngine.liveConnections > maxLive) maxLive = DiagEngine.liveConnections;
      }

      final a = DiagEngine.download(lab.asServer(), quickSpec, CancelToken(), watch);
      final b = DiagEngine.download(lab.asServer(), quickSpec, CancelToken(), watch);
      final r = await Future.wait([a, b]);
      expect(r[0], isNotNull);
      expect(r[1], isNotNull);
      expect(maxLive, lessThanOrEqualTo(quickSpec.maxStreams),
          reason: 'لو تداخلتا لتجاوز العدد حدّ جلسة واحدة');
      expect(DiagEngine.liveConnections, 0);
    }, timeout: const Timeout(Duration(seconds: 60)));
  });

  group('التأخير تحت الحمل', () {
    test('عينات قليلة → لا رقم (null) بدل رقم غير مؤكد', () async {
      final lab = _Lab(mbps: 50, delayMs: 20);
      await lab.start();
      addTearDown(lab.stop);
      final srv = lab.asServer();
      final p = LoadProbe(uri: () => srv.downUri(1000), headers: () => srv.downHeaders(1000))
        ..start();
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(p.stop(), isNull);
    }, timeout: const Timeout(Duration(seconds: 20)));

    test('عينات كافية → وسيط قريب من التأخير الفعلي', () async {
      final lab = _Lab(mbps: 50, delayMs: 60);
      await lab.start();
      addTearDown(lab.stop);
      final srv = lab.asServer();
      final p = LoadProbe(uri: () => srv.downUri(1000), headers: () => srv.downHeaders(1000))
        ..start();
      await Future<void>.delayed(const Duration(milliseconds: 2500));
      final m = p.stop();
      expect(m, isNotNull);
      expect(m!, inInclusiveRange(55, 140));
    }, timeout: const Timeout(Duration(seconds: 20)), tags: ['perf']);
  });

  group('الخادم البديل', () {
    const quickSpec = ModeSpec(DiagMode.quick, 'test', 6, 4, 4, 2, 4, false);

    test('تحميل: الخادم المختار يفشل فينتقل للبديل', () async {
      final bad = _Lab(mbps: 20, failRatio: 1);
      final good = _Lab(mbps: 20);
      await bad.start();
      await good.start();
      addTearDown(bad.stop);
      addTearDown(good.stop);
      final sBad = ServerStat(bad.asServer(name: 'bad'), 10, 1, 5, 5, null, true);
      final sGood = ServerStat(good.asServer(name: 'good'), 30, 1, 5, 5, null, true);
      final pick = ServerPick(sBad, sBad.server, null, [sBad, sGood]);
      final r = await DiagEngine.downloadWithFailover(
          pick, quickSpec, CancelToken(), (_, __) {});
      expect(r, isNotNull);
      expect(r!.server, 'good');
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('رفع: ينتقل لخادم رفع بديل', () async {
      final bad = _Lab(mbps: 20, failRatio: 1);
      final good = _Lab(mbps: 20);
      await bad.start();
      await good.start();
      addTearDown(bad.stop);
      addTearDown(good.stop);
      final sBad = ServerStat(bad.asServer(name: 'bad'), 10, 1, 5, 5, null, true);
      final sGood = ServerStat(good.asServer(name: 'good'), 30, 1, 5, 5, null, true);
      final pick = ServerPick(sBad, sBad.server, null, [sBad, sGood]);
      final r = await DiagEngine.uploadWithFailover(
          pick, quickSpec, CancelToken(), (_, __) {});
      expect(r, isNotNull);
      expect(r!.server, 'good');
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('كل الخوادم تفشل → null (لا نتيجة مختلقة)', () async {
      final bad = _Lab(mbps: 20, failRatio: 1);
      await bad.start();
      addTearDown(bad.stop);
      final sBad = ServerStat(bad.asServer(name: 'bad'), 10, 1, 5, 5, null, true);
      final pick = ServerPick(sBad, sBad.server, null, [sBad]);
      final r = await DiagEngine.downloadWithFailover(
          pick, quickSpec, CancelToken(), (_, __) {});
      expect(r, isNull);
      expect(DiagEngine.liveConnections, 0);
    }, timeout: const Timeout(Duration(seconds: 60)));
  });

  group('منع الكاش والضغط', () {
    test('كل طلب يحمل no-cache و identity ومعاملاً فريداً', () async {
      final lab = _Lab(mbps: 80);
      await lab.start();
      addTearDown(lab.stop);
      await DiagEngine.download(lab.asServer(), spec, CancelToken(), (_, __) {});
      await DiagEngine.latency(4, CancelToken(), null, server: lab.asServer());
      expect(lab.headers, isNotEmpty);
      for (final h in lab.headers) {
        expect(h['cache-control'], contains('no-cache'));
        expect(h['accept-encoding'], 'identity');
      }
      expect(lab.queries.toSet().length, lab.queries.length,
          reason: 'معامل منع الكاش يجب أن يتغيّر لكل طلب');
    }, timeout: const Timeout(Duration(seconds: 40)));
  });

  group('زمن الاستجابة', () {
    test('الطلبات الفاشلة تُحسب فشلاً وليس فقدان حزم', () async {
      final lab = _Lab(mbps: 80, failRatio: 0.3);
      await lab.start();
      addTearDown(lab.stop);
      final l = await DiagEngine.latency(30, CancelToken(), null,
          server: lab.asServer());
      expect(l, isNotNull);
      expect(l!.failPct, greaterThan(5));
      expect(l.samples.length, lessThan(30));
      expect(l.total, l.samples.length + l.failed);
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('القياس يعكس التأخير الفعلي (±40ms)', () async {
      final lab = _Lab(mbps: 80, delayMs: 100);
      await lab.start();
      addTearDown(lab.stop);
      final l = await DiagEngine.latency(8, CancelToken(), null,
          server: lab.asServer());
      expect(l!.median, inInclusiveRange(100, 140));
    }, timeout: const Timeout(Duration(seconds: 40)), tags: ['perf']);
  });

  group('اختيار الخادم', () {
    test('يختار الأسرع ويستبعد الميّت', () async {
      final fast = _Lab(mbps: 80);
      final slow = _Lab(mbps: 80, delayMs: 120);
      await fast.start();
      await slow.start();
      addTearDown(fast.stop);
      addTearDown(slow.stop);
      final dead = DiagServer('dead', (b) => 'http://127.0.0.1:1/down?bytes=$b', null);
      final pick = await DiagEngine.pickServer(CancelToken(), servers: [
        slow.asServer(name: 'slow'),
        dead,
        fast.asServer(name: 'fast'),
      ]);
      expect(pick, isNotNull);
      expect(pick!.down.server.name, 'fast');
      expect(pick.up?.name, 'fast');
      expect(pick.stats.firstWhere((s) => s.server.name == 'dead').medianMs, isNull);
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('كل الخوادم ميّتة → null بدل نتيجة مختلقة', () async {
      final dead = DiagServer('dead', (b) => 'http://127.0.0.1:1/down?bytes=$b', null);
      final pick = await DiagEngine.pickServer(CancelToken(), servers: [dead]);
      expect(pick, isNull);
    }, timeout: const Timeout(Duration(seconds: 60)));
  });

  group('الإلغاء', () {
    test('الإلغاء أثناء التحميل يرجع فوراً بلا نتيجة', () async {
      final lab = _Lab(mbps: 20);
      await lab.start();
      addTearDown(lab.stop);
      final t = CancelToken();
      Timer(const Duration(milliseconds: 800), t.cancel);
      final sw = Stopwatch()..start();
      final r = await DiagEngine.download(lab.asServer(), spec, t, (_, __) {});
      expect(r, isNull);
      expect(sw.elapsedMilliseconds, lessThan(2000));
    }, timeout: const Timeout(Duration(seconds: 20)), tags: ['perf']);
  });

  group('حماية بيانات ONU', () {
    test('رفض الدخول يعطي OnuError(login) بلا تسريب كلمة المرور أو الرمز', () async {
      const pass = 'S3cretPass!';
      const token = 'abcdef0123456789abcdef0123456789';
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => srv.close(force: true));
      final bodies = <String>[];
      srv.listen((req) async {
        final b = await req.fold<List<int>>([], (a, c) => a..addAll(c));
        bodies.add(String.fromCharCodes(b));
        if (req.uri.path == '/asp/GetRandCount.asp') {
          req.response.write(token);
        } else if (req.uri.path == '/login.cgi') {
          req.response.statusCode = 200; // بلا Set-Cookie = رفض
        } else {
          req.response.write('<html></html>');
        }
        await req.response.close();
      });
      final prints = <String>[];
      Object? err;
      await runZoned(() async {
        try {
          await OnuReader.read(
              ip: '127.0.0.1:${srv.port}', creds: ('admin', pass));
        } catch (e) {
          err = e;
        }
      }, zoneSpecification: ZoneSpecification(
          print: (self, parent, zone, line) => prints.add(line)));
      expect(err, isA<OnuError>());
      expect((err as OnuError).code, 'login');
      expect(err.toString().contains(pass), isFalse);
      expect(err.toString().contains(token), isFalse);
      expect(prints.join().contains(pass), isFalse);
      expect(prints.join().contains(token), isFalse);
      // كلمة المرور لا تُرسل كنص صريح (تُرمَّز كما يتطلب الجهاز)
      expect(bodies.any((b) => b.contains(pass)), isFalse);
    }, timeout: const Timeout(Duration(seconds: 30)));
  });
}
