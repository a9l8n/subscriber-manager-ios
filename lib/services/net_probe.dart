import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../core/optical_signal.dart';

/// نتيجة فحص موقع واحد: زمن الاستجابة بالميلي ثانية، أو null إذا لم يُفتح.
class SiteResult {
  final String name;
  final String host;
  final int? ms;
  const SiteResult(this.name, this.host, this.ms);
  bool get blocked => ms == null;
}

/// خادم إقليمي: زمن HTTPS وتذبذب ونسبة طلبات فاشلة (ليست فقدان حزم).
class RegionResult {
  final String name;
  final int? ms;
  final int jitter;
  final double failPct;
  const RegionResult(this.name, this.ms, this.jitter, this.failPct);
}

/// يقيس زمن الاستجابة أثناء التحميل/الرفع (لحساب التأخير تحت الضغط).
class LoadProbe {
  final List<int> ms = [];
  bool _on = true;
  final http.Client _c = http.Client();
  final Uri Function() uri;
  final Map<String, String> Function() headers;

  /// [uri]/[headers] يُستدعيان لكل عينة (لتغيير معامل منع الكاش) ويجب أن يشيرا
  /// إلى نفس الخادم الذي قيس عليه زمن الاستجابة بلا حمل ليكون المقارنة عادلة.
  LoadProbe({required this.uri, required this.headers});

  void start() {
    () async {
      while (_on) {
        final w = Stopwatch()..start();
        try {
          final req = http.Request('GET', uri())..headers.addAll(headers());
          final r = await _c.send(req).timeout(const Duration(seconds: 4));
          await r.stream.first.timeout(const Duration(seconds: 4));
          if (_on) ms.add(w.elapsedMilliseconds);
        } catch (_) {}
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
    }();
  }

  /// أقل عدد عينات لنتيجة «تأخير تحت الحمل»: بأقل منها لا نُصدر رقماً (غير مؤكد).
  static const minSamples = 5;

  int? stop() {
    _on = false;
    _c.close();
    if (ms.length < minSamples) return null;
    final s = [...ms]..sort();
    return s[s.length ~/ 2];
  }
}

class NetProbe {
  static const regions = <(String, String)>[
    ('الشرق الأوسط · الإمارات', 'dynamodb.me-central-1.amazonaws.com'),
    ('أوروبا · فرانكفورت', 'dynamodb.eu-central-1.amazonaws.com'),
    ('آسيا · مومباي', 'dynamodb.ap-south-1.amazonaws.com'),
  ];

  static Future<RegionResult> region(String name, String host) async {
    final c = http.Client();
    final t = <int>[];
    var lost = 0;
    try {
      for (var i = 0; i < 9; i++) {
        final w = Stopwatch()..start();
        try {
          await c.get(Uri.https(host, '/')).timeout(const Duration(seconds: 3));
          if (i > 0) t.add(w.elapsedMilliseconds);
        } catch (_) {
          if (i > 0) lost++;
        }
      }
    } finally {
      c.close();
    }
    if (t.isEmpty) return RegionResult(name, null, 0, 100);
    final sorted = [...t]..sort();
    var j = 0;
    for (var i = 1; i < t.length; i++) {
      j += (t[i] - t[i - 1]).abs();
    }
    return RegionResult(name, sorted[sorted.length ~/ 2],
        t.length > 1 ? j ~/ (t.length - 1) : 0, lost * 100 / (lost + t.length));
  }

  static const sites = <(String, String)>[
    ('Instagram', 'www.instagram.com'),
    ('Facebook', 'www.facebook.com'),
    ('YouTube', 'www.youtube.com'),
    ('WhatsApp', 'web.whatsapp.com'),
    ('Snapchat', 'www.snapchat.com'),
    ('TikTok', 'www.tiktok.com'),
    ('Google', 'www.google.com'),
    ('Telegram', 'telegram.org'),
    ('Netflix', 'www.netflix.com'),
    ('X', 'x.com'),
  ];

  /// يفتح اتصال HTTPS ويقيس الزمن حتى وصول الرد (أي رد = الموقع مفتوح).
  static Future<SiteResult> probe(String name, String host) async {
    final c = http.Client();
    final w = Stopwatch()..start();
    try {
      final req = http.Request('GET', Uri.parse('https://$host/'))
        ..followRedirects = false;
      final r = await c.send(req).timeout(const Duration(seconds: 6));
      w.stop();
      // لا نحتاج الجسم
      unawaited(r.stream.drain<void>().catchError((_) {}));
      return SiteResult(name, host, w.elapsedMilliseconds);
    } catch (_) {
      return SiteResult(name, host, null);
    } finally {
      Timer(const Duration(milliseconds: 300), c.close);
    }
  }
}

/// قراءات جهاز الأليافONU (Huawei HG8321R وما يشبهه) من صفحته المحلية.
class OnuReading {
  final double? txDbm;
  final double? rxDbm;
  final int? voltageMv;
  final int? tempC;
  final int? biasMa;
  final String? model;
  final String? ponState; // O1..O7
  final String? cpu;
  final String? mem;
  final int? uptimeSec;
  const OnuReading({
    this.txDbm,
    this.rxDbm,
    this.voltageMv,
    this.tempC,
    this.biasMa,
    this.model,
    this.ponState,
    this.cpu,
    this.mem,
    this.uptimeSec,
    this.spec = OnuSpec.classB,
  });

  /// مواصفات الاستقبال الضوئي للجهاز (حسب الموديل أو الفئة التي اختارها المستخدم).
  final OnuSpec spec;

  /// هامش الإشارة قبل حد الحساسية لفئة هذا الجهاز.
  double? get marginDb => rxDbm == null ? null : rxDbm! - spec.sensitivity;

  bool get ponOnline => ponState == 'O5';

  /// تقييم RX حسب فئة الجهاز: (نص، مستوى 0 جيد / 1 تحذير / 2 سيئ).
  /// من المقيّم الموحد [OpticalSignal] فلا عتبات خاصة بهذه الشاشة.
  (String, int) get rxRating {
    final v = rxDbm;
    if (v == null) return ('—', 1);
    return switch (OpticalSignal.classify(v,
        sensitivity: spec.sensitivity, overload: spec.overload)) {
      OpticalLevel.overload => ('قوية جداً', 1),
      OpticalLevel.excellent || OpticalLevel.good => ('طبيعي', 0),
      OpticalLevel.weak => ('ضعيفة', 1),
      OpticalLevel.bad => ('سيئة', 2),
      OpticalLevel.unknown => ('—', 1),
    };
  }
}

/// حدود الاستقبال الضوئي لجهاز ONU: فئة GPON وحدا الحساسية والتشبع.
/// B+ ‎(−27/−8 dBm) و C+ ‎(−32/−12 dBm) من الفئات الشائعة؛ الموديل غير المعروف لا يُعتبر مؤكداً.
class OnuSpec {
  final String cls;
  final double sensitivity;
  final double overload;
  final bool confirmed; // true = اختارها المستخدم أو عُرفت من اسم الموديل
  const OnuSpec(this.cls, this.sensitivity, this.overload,
      {this.confirmed = false});

  static const classB = OnuSpec('B+', -27, -8);
  static const classC = OnuSpec('C+', -32, -12);

  /// نفس الحدود بصيغة المقيّم الموحّد.
  OpticalSpec get optical =>
      OpticalSpec(cls, sensitivity, overload, confirmed: confirmed);

  static OnuSpec forClass(String cls, {bool confirmed = false}) => cls == 'C+'
      ? OnuSpec('C+', -32, -12, confirmed: confirmed)
      : OnuSpec('B+', -27, -8, confirmed: confirmed);

  /// الأولوية: اختيار المستخدم، ثم علامة الفئة في اسم الموديل (C+)، وإلا B+ غير مؤكدة.
  static OnuSpec resolve(String? model, {String? userClass}) {
    if (userClass == 'B+' || userClass == 'C+') {
      return forClass(userClass!, confirmed: true);
    }
    final m = (model ?? '').toUpperCase();
    if (m.contains('C+')) return forClass('C+', confirmed: true);
    if (m.contains('B+')) return forClass('B+', confirmed: true);
    return forClass('B+');
  }
}

/// جهاز غير مدعوم للقراءة: نذكر السبب بدل اختلاق قراءات.
class OnuUnsupported implements Exception {
  final String vendor;
  const OnuUnsupported(this.vendor);
}

/// نتيجة اكتشاف الجهاز على الشبكة المحلية.
class OnuFound {
  final String ip;
  final String vendor; // huawei / zte / fiberhome / router / unknown
  final String hint;
  const OnuFound(this.ip, this.vendor, this.hint);

  String get vendorName => switch (vendor) {
        'huawei' => 'Huawei',
        'zte' => 'ZTE',
        'fiberhome' => 'FiberHome',
        _ => 'غير معروف',
      };
}

class OnuDiscovery {
  static const candidates = [
    '192.168.100.1',
    '192.168.1.1',
    '192.168.0.1',
    '10.0.0.1',
    '192.168.8.1',
  ];

  /// iOS لا يكشف عنوان الـGateway، فنجرّب العناوين الشائعة (منفذ 80) ونعرّف
  /// الشركة المصنعة من محتوى صفحة الدخول. لا يُجرى أي دخول هنا.
  static Future<OnuFound?> find({String? preferred}) async {
    final ips = <String>[
      if (preferred != null && preferred.isNotEmpty) preferred,
      ...candidates.where((c) => c != preferred),
    ];
    final alive = await Future.wait(ips.map((ip) async {
      try {
        final s = await Socket.connect(ip, 80,
            timeout: const Duration(milliseconds: 900));
        s.destroy();
        return ip;
      } catch (_) {
        return null;
      }
    }));
    for (final ip in ips) {
      if (!alive.contains(ip)) continue;
      final c = http.Client();
      try {
        final r = await c
            .get(Uri.parse('http://$ip/'))
            .timeout(const Duration(seconds: 3));
        final b = r.body.toLowerCase();
        final server = (r.headers['server'] ?? '').toLowerCase();
        final all = '$b $server';
        String vendor = 'unknown';
        if (all.contains('hg8') ||
            all.contains('huawei') ||
            all.contains('optixstar') ||
            all.contains('getrandcnt') ||
            all.contains('x_hw_token')) {
          vendor = 'huawei';
        } else if (all.contains('zte') ||
            all.contains('frm_logintoken') ||
            all.contains('f6') && all.contains('zxhn')) {
          vendor = 'zte';
        } else if (all.contains('fiberhome') ||
            all.contains('an5506') ||
            all.contains('hg6') ||
            all.contains('fh-')) {
          vendor = 'fiberhome';
        } else {
          vendor = 'router';
        }
        final title = RegExp(r'<title>([^<]{0,60})</title>', caseSensitive: false)
            .firstMatch(r.body)?[1]
            ?.trim();
        return OnuFound(ip, vendor, title ?? '');
      } catch (_) {
        // يستجيب على 80 لكن لا يعطي صفحة مفهومة
      } finally {
        c.close();
      }
    }
    return null;
  }
}

/// خطأ قراءة الجهاز برمز فقط: لا يحمل أي نص من الجهاز ولا بيانات دخول أو رموز جلسة.
class OnuError implements Exception {
  final String code; // unreachable / unsupported / login / parse
  const OnuError(this.code);
  @override
  String toString() => 'OnuError($code)';
}

/// بيانات دخول الجهاز: تُخزَّن بالتخزين الآمن للنظام فقط، ولا تظهر بالسجلات أو التقارير.
/// الافتراضي هو حساب المصنع المعروف لأجهزة الشركة عند عدم حفظ غيره.
class OnuCreds {
  static const _s = FlutterSecureStorage();
  static const _defUser = 'telecomadmin';
  static const _defPass = 'admintelecom';

  static Future<(String, String)> load() async {
    try {
      final u = await _s.read(key: 'onu_user');
      final p = await _s.read(key: 'onu_pass');
      if (u != null && u.isNotEmpty && p != null && p.isNotEmpty) return (u, p);
    } catch (_) {}
    return (_defUser, _defPass);
  }

  static Future<bool> isCustom() async {
    try {
      return (await _s.read(key: 'onu_user'))?.isNotEmpty == true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> save(String u, String p) async {
    await _s.write(key: 'onu_user', value: u);
    await _s.write(key: 'onu_pass', value: p);
  }

  static Future<void> reset() async {
    await _s.delete(key: 'onu_user');
    await _s.delete(key: 'onu_pass');
  }
}

class OnuReader {
  static const host = '192.168.100.1';
  static const _t = Duration(seconds: 5);

  static String _unescape(String s) => s.replaceAllMapped(
      RegExp(r'\\x([0-9a-fA-F]{2})'),
      (m) => String.fromCharCode(int.parse(m[1]!, radix: 16)));

  static List<String>? _args(String html, String ctor) {
    final m = RegExp('new $ctor\\(([^)]*)\\)').firstMatch(html);
    if (m == null) return null;
    return RegExp(r'"((?:[^"\\]|\\.)*)"')
        .allMatches(m[1]!)
        .map((x) => _unescape(x[1]!).trim())
        .toList();
  }

  /// يرمي استثناء إذا تعذّر الوصول أو الدخول.
  static Future<OnuReading> read(
      {String ip = host, String? userClass, (String, String)? creds}) async {
    final c = http.Client();
    final (user, pass) = creds ?? await OnuCreds.load();
    try {
      final base = 'http://$ip';
      final page = await c.get(Uri.parse('$base/')).timeout(_t);
      // الأجهزة الأحدث تعطي الـtoken عبر POST، والأقدم تضعه داخل الصفحة نفسها
      String? token;
      try {
        final r = await c.post(Uri.parse('$base/asp/GetRandCount.asp')).timeout(_t);
        final t = r.body.replaceAll('\uFEFF', '').trim();
        if (RegExp(r'^[0-9a-fA-F]{16,64}$').hasMatch(t)) token = t;
      } catch (_) {}
      token ??= RegExp(r"GetRandCnt\(\)\s*\{\s*return\s*'(\w+)'")
          .firstMatch(page.body)?[1];
      if (token == null) throw const OnuError('unsupported');
      final login = await c
          .post(Uri.parse('$base/login.cgi'),
              headers: {
                'Content-Type': 'application/x-www-form-urlencoded',
                'Cookie': 'Cookie=body:Language:english:id=-1',
              },
              body:
                  'UserName=$user&PassWord=${base64Encode(utf8.encode(pass))}&Language=english&x.X_HW_Token=$token')
          .timeout(_t);
      final sc = login.headers['set-cookie'];
      if (sc == null || !sc.contains('sid=')) {
        throw const OnuError('login');
      }
      final cookie = sc.split(';').first;
      Future<String> get(String path) async => (await c
              .get(Uri.parse('$base$path'), headers: {'Cookie': cookie})
              .timeout(_t))
          .body;

      final optic = await get('/html/amp/opticinfo/opticinfo.asp');
      final o = _args(optic, 'stOpticInfo');
      if (o == null || o.length < 5) throw const OnuError('parse');
      String? ont;
      try {
        ont = _args(await get('/html/bbsp/common/ontstate.asp'),
            'OntStateInfo')?[2];
      } catch (_) {}
      String? model, cpu, mem;
      int? up;
      try {
        final d = await get('/html/ssmp/deviceinfo/deviceinfo.asp');
        model = _args(d, 'stDeviceInfo')?[4];
        cpu = RegExp(r"cpuUsed\s*=\s*'([^']*)'").firstMatch(d)?[1];
        mem = RegExp(r"memUsed\s*=\s*'([^']*)'").firstMatch(d)?[1];
        up = int.tryParse(
            RegExp(r"dev_uptime\s*=\s*'(\d+)'").firstMatch(d)?[1] ?? '');
      } catch (_) {}
      // أماكن الحقول تختلف بين موديلات الأونيو، فنميّزها بالقيمة لا بالترتيب:
      // قدرات الضوء أعداد عشرية (RX سالبة)، والجهد والحرارة والـbias أعداد صحيحة بهذا الترتيب.
      final rest = o.skip(1).toList();
      final dec = rest
          .where((x) => RegExp(r'^-?\d+\.\d+$').hasMatch(x))
          .map(double.parse)
          .toList();
      double? rx, tx;
      final neg = dec.where((x) => x < 0).toList();
      if (neg.isNotEmpty) {
        rx = neg.first;
        tx = dec.where((x) => x != rx).cast<double?>().firstOrNull;
      } else if (dec.length >= 2) {
        tx = dec[0];
        rx = dec[1];
      } else if (dec.length == 1) {
        rx = dec[0];
      }
      final ints = rest
          .where((x) => RegExp(r'^\d+$').hasMatch(x))
          .map(int.parse)
          .toList();
      final vi = ints.indexWhere((x) => x >= 1000);
      int? volt, temp, bias;
      if (vi >= 0) {
        volt = ints[vi];
        if (vi + 1 < ints.length) temp = ints[vi + 1];
        if (vi + 2 < ints.length) bias = ints[vi + 2];
      }
      return OnuReading(
        txDbm: tx,
        rxDbm: rx,
        voltageMv: volt,
        tempC: temp,
        biasMa: bias,
        model: model,
        ponState: ont,
        cpu: cpu,
        mem: mem,
        uptimeSec: up,
        spec: OnuSpec.resolve(model, userClass: userClass),
      );
    } on OnuError {
      rethrow;
    } on TimeoutException {
      throw const OnuError('unreachable');
    } on SocketException {
      throw const OnuError('unreachable');
    } catch (_) {
      // لا نمرّر أي رسالة أصلية: قد تحتوي ترويسات أو رموز جلسة
      throw const OnuError('parse');
    } finally {
      c.close();
    }
  }
}
