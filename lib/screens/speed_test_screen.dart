import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:share_plus/share_plus.dart';

import '../core/semantic_colors.dart';
import '../core/theme.dart';
import '../models/subscriber.dart';
import '../services/speed_stats.dart';
import '../widgets/optical_radar.dart';
import '../services/app_state.dart';
import '../services/diag_engine.dart';
import '../services/ftth_api.dart';
import '../services/net_health.dart';
import '../services/net_probe.dart';
import '../services/sync_coordinator.dart';

enum _Phase { idle, ping, sites, download, upload, done }


class SpeedTestScreen extends StatefulWidget {
  const SpeedTestScreen({super.key});
  @override
  State<SpeedTestScreen> createState() => _SpeedTestScreenState();
}

class _SpeedTestScreenState extends State<SpeedTestScreen>
    with WidgetsBindingObserver {
  _Phase _phase = _Phase.idle;
  double? _download;
  double? _upload;
  int? _latency;
  int? _jitter;
  double? _failPct; // نسبة طلبات HTTPS الفاشلة (ليست فقدان حزم)
  double _dataMb = 0;
  double _liveSpeed = 0;
  final List<double> _samples = [];
  final List<double> _pings = [];
  List<SiteResult> _sites = const [];
  List<RegionResult> _regions = const [];
  int? _loadedDown;
  int? _loadedUp;
  LoadProbe? _probe;
  List<double> _dlSeries = const [];
  List<double> _ulSeries = const [];
  DateTime? _finishedAt;
  String? _error;
  CancelToken? _token;
  LinkWatch? _watch;
  TransferResult? _intlR;
  PlanSpeedInfo? _plan;
  DiagMode _mode = DiagMode.quick;
  ServerPick? _pick;
  StackReport? _stack;
  TransferResult? _dlR;
  TransferResult? _ulR;
  Confidence? _conf;
  DiagResult? _diag;
  String _link = 'unknown';
  double? get _planMbps => _plan?.mbps;
  String? _planLabel;
  String _phaseNote = '';
  final ValueNotifier<int> _tick = ValueNotifier(0);

  OnuReading? _onu;
  DateTime? _onuAt; // وقت القراءة الفعلي من الجهاز
  bool _onuLoading = false;
  String? _onuErr;

  bool get _running =>
      _phase == _Phase.ping ||
      _phase == _Phase.sites ||
      _phase == _Phase.download ||
      _phase == _Phase.upload;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _token?.cancel();
    _probe?.stop();
    _watch?.end();
    _tick.dispose();
    super.dispose();
  }

  /// الفحص يتوقف عند انتقال التطبيق للخلفية (iOS لا يضمن استمرار الشبكة، والنتيجة ستكون خاطئة).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && _running) {
      _stop();
      _set(() => _error = 'الفحص وقف لأن التطبيق راح للخلفية. أعد الفحص.');
    }
  }

  void _set(VoidCallback f) {
    if (mounted) setState(f);
  }

  Future<bool?> _confirmData(ModeSpec spec) {
    final mb = spec.estimateMb(lastDown: _download, lastUp: _upload);
    return showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('الفحص الشامل'),
        content: Text(
            'سيستهلك الفحص الشامل حتى نحو $mb ميغابايت من باقة الإنترنت (تقدير مسبق أعلى حد، '
            'والاستهلاك الفعلي يظهر بعد انتهاء الفحص).\n\nلا تستخدم بيانات الموبايل لهذا الفحص.',
            textAlign: TextAlign.right),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: const Text('إلغاء')),
          FilledButton(
              onPressed: () => Navigator.pop(d, true),
              child: const Text('ابدأ')),
        ],
      ),
    );
  }

  Future<bool?> _confirmMobile() => showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: const Text('إنت على بيانات الموبايل'),
          content: const Text(
              'الفحص ببيانات الموبايل ما يمثّل خط الألياف ويصرف من باقة الموبايل. الأحسن تتصل بواي فاي المشترك أو بالكيبل.',
              textAlign: TextAlign.right),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(d, false),
                child: const Text('إلغاء')),
            FilledButton(
                onPressed: () => Navigator.pop(d, true),
                child: const Text('فحص سريع على أي حال')),
          ],
        ),
      );

  Future<void> _run() async {
    if (_running) return;
    var spec = ModeSpec.of(_mode);
    if (FtthApi.changesActive > 0) {
      _set(() => _error =
          'اكو عملية تجديد/تمديد شغّالة هسه. انتظرها تخلص وبعدين ابدأ الفحص حتى ما تتأخر.');
      return;
    }
    // نوع الاتصال قبل البدء
    final pre = await DiagEngine.linkType();
    if (!mounted) return;
    if (pre == 'none') {
      _set(() => _error = 'ماكو اتصال بالإنترنت.');
      return;
    }
    if (pre == 'mobile') {
      if (spec.deep) {
        _set(() => _error =
            'الفحص الشامل مو متاح ببيانات الموبايل (يصرف هواي وما يمثّل الخط). اتصل بواي فاي المشترك.');
        return;
      }
      if (await _confirmMobile() != true || !mounted) return;
    }
    if (_mode == DiagMode.full) {
      final ok = await _confirmData(spec);
      if (ok != true || !mounted) return;
    }
    final token = CancelToken();
    _token = token;
    SyncCoordinator.i.holdForDiagnostics();
    // نتأكد أن أي طلب RX جارٍ انتهى قبل بدء القياس
    await AppState.i.rxSync.quiesce();
    if (!mounted) return;
    final watch = LinkWatch((from, to) {
      // تغيّر نوع الاتصال أثناء الفحص يُبطل النتيجة: نوقف ونُعلم المستخدم
      if (token.cancelled) return;
      token.cancel();
      _probe?.stop();
      _set(() {
        _error =
            'تغيّر الاتصال أثناء الفحص (${LinkWatch.label(from)} ← ${LinkWatch.label(to)}). أُلغيت النتيجة لأنها لن تكون صحيحة. أعد الفحص.';
        _phase = _Phase.idle;
        _liveSpeed = 0;
      });
    });
    _watch = watch;
    await watch.begin();
    _set(() {
      _phase = _Phase.download;
      _download = null;
      _upload = null;
      _latency = null;
      _jitter = null;
      _failPct = null;
      _pings.clear();
      _sites = const [];
      _regions = const [];
      _loadedDown = null;
      _loadedUp = null;
      _dlSeries = const [];
      _ulSeries = const [];
      _dataMb = 0;
      _liveSpeed = 0;
      _samples.clear();
      _error = null;
      _pick = null;
      _stack = null;
      _dlR = null;
      _ulR = null;
      _intlR = null;
      _conf = null;
      _diag = null;
      _phaseNote = 'اختيار أفضل خادم';
    });
    try {
      _link = watch.start;
      // 0) اختيار الخادم حسب زمن الاستجابة والاستقرار + كشف قرب/دولية الخادم
      final pick = await DiagEngine.pickServer(token);
      if (token.cancelled) return;
      if (pick == null) {
        _set(() {
          _error =
              'ماكو سيرفر قياس رد علينا؛ يمكن المزود حاجب سيرفرات القياس أو ماكو إنترنت. جرّب بعدين.';
          _phase = _Phase.idle;
        });
        return;
      }
      final srv = pick.down.server;
      _set(() {
        _pick = pick;
        _phaseNote = 'التحميل · ${srv.name}';
      });

      // 3) التحميل: اتصالات متوازية متكيفة وإحماء مُستبعد
      Uri probeUri() => srv.downUri(1000);
      Map<String, String> probeHdr() => srv.downHeaders(1000);
      _probe = LoadProbe(uri: probeUri, headers: probeHdr)..start();
      final dl = await DiagEngine.downloadWithFailover(pick, spec, token, (v, n) {
        _liveSpeed = _liveSpeed == 0 ? v : _liveSpeed * 0.55 + v * 0.45;
        _samples.add(v);
        _tick.value++;
      });
      _loadedDown = _probe?.stop();
      if (token.cancelled) return;
      _set(() {
        _dlR = dl;
        _download = dl?.mbps;
        _dataMb += (dl?.bytes ?? 0) / 1e6;
        _dlSeries = List.of(dl?.series ?? const <double>[]);
        _liveSpeed = 0;
        _samples.clear();
        _phase = _Phase.upload;
        _phaseNote = 'الرفع';
      });

      // 3b) الاتصال الدولي: خادم ثابت خارجي (الشامل فقط) للمقارنة مع المحلي/القريب
      TransferResult? intl;
      if (spec.intlSecs > 0 && pick.intl != null) {
        _set(() => _phaseNote = 'الاتصال الدولي · ${pick.intl!.server.name}');
        intl = await DiagEngine.download(pick.intl!.server, spec, token, (v, n) {
          _liveSpeed = _liveSpeed == 0 ? v : _liveSpeed * 0.55 + v * 0.45;
          _tick.value++;
        }, secs: spec.intlSecs);
        if (token.cancelled) return;
        _set(() {
          _intlR = intl;
          _dataMb += (intl?.bytes ?? 0) / 1e6;
          _liveSpeed = 0;
          _phaseNote = 'الرفع';
        });
      }

      // 4) الرفع (خادم يدعمه فقط؛ وإلا يبقى «لم يُقَس»)
      TransferResult? ul;
      if (pick.up != null) {
        _probe = LoadProbe(uri: probeUri, headers: probeHdr)..start();
        ul = await DiagEngine.uploadWithFailover(pick, spec, token, (v, n) {
          _liveSpeed = _liveSpeed == 0 ? v : _liveSpeed * 0.55 + v * 0.45;
          _samples.add(v);
          _tick.value++;
        });
        _loadedUp = _probe?.stop();
        if (token.cancelled) return;
      }
      _set(() {
        _ulR = ul;
        _upload = ul?.mbps;
        _dataMb += (ul?.bytes ?? 0) / 1e6;
        _ulSeries = List.of(ul?.series ?? const <double>[]);
        _liveSpeed = 0;
        _samples.clear();
        _phase = _Phase.sites;
        _phaseNote = 'فحص المواقع';
      });

      // 4b) المواقع (+ الخوادم الإقليمية و DNS و IPv6 في الفحص الشامل)
      final res = await Future.wait(
          [for (final x in NetProbe.sites) NetProbe.probe(x.$1, x.$2)]);
      if (token.cancelled) return;
      List<RegionResult> regs = const [];
      StackReport? stack;
      if (spec.deep) {
        regs = await Future.wait([
          for (final r in NetProbe.regions) NetProbe.region(r.$1, r.$2)
        ]);
        if (token.cancelled) return;
        stack = await DiagEngine.stack(token);
        if (token.cancelled) return;
      }
      _set(() {
        _sites = res;
        _regions = regs;
        _stack = stack;
        _phase = _Phase.ping;
        _phaseNote = 'قياس الاتصال';
      });

      // 5) زمن الاستجابة HTTPS (أول عينتين للإحماء)
      final lat = await DiagEngine.latency(spec.pingSamples, token, (ms) {
        _pings.add(ms.toDouble());
        _dataMb += 0.001;
        _tick.value++;
      }, server: srv);
      if (token.cancelled) return;
      if (lat == null) {
        _set(() {
          _error =
              'ما كدرنا نقيس زمن الاستجابة؛ يمكن مزوّد الخدمة حاجب سيرفر القياس. جرّب مرة ثانية.';
          _phase = _Phase.idle;
        });
        return;
      }
      _set(() {
        _latency = lat.median;
        _jitter = lat.jitter;
        _failPct = lat.failPct;
        _phaseNote = 'التحليل';
      });

      // 6) قراءة الألياف تلقائياً في الشامل (إن لم نكن على بيانات الموبايل) ثم التشخيص
      if (spec.deep && watch.current != 'mobile' && !_onuLoading) {
        await _readOnu(silent: true);
        if (token.cancelled) return;
      }
      final conf = Confidence.compute(
          mode: spec,
          lat: lat,
          dl: dl,
          ul: ul,
          server: pick.down,
          link: watch.current,
          linkChanged: watch.changed);
      final regionBestMs = _regions
          .where((r) => r.ms != null)
          .map((r) => r.ms!)
          .fold<int?>(null, (m, v) => m == null || v < m ? v : m);
      final loc = pick.down.locality;
      final diag = DiagAnalyzer.analyze(DiagInput(
        dl: dl?.mbps,
        ul: ul?.mbps,
        ping: lat.median,
        jitter: lat.jitter,
        httpFail: lat.failPct,
        localMbps: (loc == 'local' || loc == 'nearby') ? dl?.mbps : null,
        intlMbps: loc == 'international' ? dl?.mbps : intl?.mbps,
        loadedDown: _loadedDown,
        loadedUp: _loadedUp,
        sitesBlocked: res.where((x) => x.blocked).length,
        sitesTotal: res.length,
        stack: stack,
        onu: _onu,
        planMbps: _planMbps,
        link: watch.current,
        linkChanged: watch.changed,
        regionBestMs: regionBestMs,
        confidence: conf,
      ));
      _set(() {
        _link = watch.current;
        _conf = conf;
        _diag = diag;
        _finishedAt = DateTime.now();
        _phase = _Phase.done;
        _phaseNote = '';
      });
      unawaited(_saveHistory());
    } catch (_) {
      if (!token.cancelled) {
        _set(() {
          _error =
              'ما كدرنا نكمل الفحص؛ يمكن مزوّد الخدمة حاجب سيرفر القياس. جرّب مرة ثانية.';
          _phase = _Phase.idle;
        });
      }
    } finally {
      _probe?.stop();
      watch.end();
      if (identical(_watch, watch)) _watch = null;
      if (identical(_token, token)) _token = null;
      SyncCoordinator.i.releaseDiagnostics();
      if (token.cancelled) _set(() => _phase = _Phase.idle);
    }
  }

  void _stop() {
    _token?.cancel();
    _probe?.stop();
    _set(() {
      _phase = _Phase.idle;
      _liveSpeed = 0;
    });
  }

  // ───────── السجل والباقة ─────────
  List<Map<String, dynamic>> get _history {
    final raw = AppState.i.settings['diagHistory'];
    if (raw is! List) return const [];
    return [
      for (final e in raw)
        if (e is Map) Map<String, dynamic>.from(e)
    ];
  }

  Future<void> _saveHistory() async {
    final d = _diag;
    final list = _history;
    list.insert(0, {
      't': (_finishedAt ?? DateTime.now()).toIso8601String(),
      'mode': _mode.name,
      'dl': _download,
      'ul': _upload,
      'ping': _latency,
      'jitter': _jitter,
      'httpFail': _failPct,
      'score': d?.score,
      'conf': _conf?.score,
      'rx': _onu?.rxDbm,
      'link': _link,
      'plan': _planLabel,
    });
    await AppState.i.setSetting('diagHistory', list.take(40).toList());
  }

  Future<void> _pickPlan() async {
    final rows = <(Subscriber, Map<String, dynamic>)>[
      for (final r in AppState.i.subs) (Subscriber.fromPortal(r, suspended: false), r)
    ]..sort((a, b) => a.$1.name.compareTo(b.$1.name));
    final picked = await showModalBottomSheet<(Subscriber, Map<String, dynamic>)>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) {
        var q = '';
        return StatefulBuilder(builder: (ctx, setS) {
          final shown = rows
              .where((x) =>
                  q.isEmpty || x.$1.name.contains(q) || x.$1.username.contains(q))
              .take(60)
              .toList();
          return SafeArea(
            child: Padding(
              padding: EdgeInsets.only(
                  bottom: MediaQuery.of(ctx).viewInsets.bottom),
              child: SizedBox(
                height: MediaQuery.of(ctx).size.height * .7,
                child: Column(children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: TextField(
                      decoration: const InputDecoration(
                          hintText: 'دوّر على مشترك حتى تقارن سرعته بباقته',
                          prefixIcon: Icon(Icons.search_rounded)),
                      onChanged: (v) => setS(() => q = v.trim()),
                    ),
                  ),
                  Expanded(
                    child: ListView(children: [
                      for (final x in shown)
                        ListTile(
                          title: Text(x.$1.name),
                          subtitle:
                              Text(x.$1.planType.isEmpty ? '—' : x.$1.planType),
                          onTap: () => Navigator.pop(ctx, x),
                        ),
                    ]),
                  ),
                ]),
              ),
            ),
          );
        });
      },
    );
    if (picked == null || !mounted) return;
    final (sub, row) = picked;
    // السرعة من حقول الـAPI الرسمية فقط (بوحدة صريحة)؛ ولا تُستنتج من اسم الباقة
    var info = PlanSpeed.fromPortal(row);
    if (info == null) {
      final cands = PlanSpeed.candidates(row);
      final ctl = TextEditingController();
      final v = await showDialog<double?>(
        context: context,
        builder: (d) => AlertDialog(
          title: const Text('سرعة الباقة ما جت من الـAPI'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(
                'لا يعطي الـAPI سرعة صريحة لباقة «${sub.planType}»، ولن أخمّنها من الاسم. أدخلها يدوياً (Mbps) أو تجاوز المقارنة.'
                '${cands.isEmpty ? '' : '\nحقول مشابهة: ${cands.join('، ')}'}',
                textAlign: TextAlign.right,
                style: const TextStyle(fontSize: 12.5)),
            const SizedBox(height: 8),
            TextField(
              controller: ctl,
              keyboardType: TextInputType.number,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(hintText: 'مثال: 50'),
            ),
          ]),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(d), child: const Text('تجاوز')),
            FilledButton(
                onPressed: () =>
                    Navigator.pop(d, double.tryParse(ctl.text.trim())),
                child: const Text('حفظ')),
          ],
        ),
      );
      if (v != null && v >= 1 && v <= 20000) info = PlanSpeedInfo(v, 'manual');
    }
    _set(() {
      _plan = info;
      _planLabel = '${sub.name} · ${sub.planType}';
    });
  }

  // ───────── ONU ─────────
  String get _onuIp {
    final v = '${AppState.i.settings['onuIp'] ?? ''}'.trim();
    return v.isEmpty ? OnuReader.host : v;
  }

  Future<void> _editOnuIp() async {
    final ctl = TextEditingController(text: _onuIp);
    final v = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('عنوان جهاز الألياف'),
        content: TextField(
          controller: ctl,
          keyboardType: TextInputType.number,
          textDirection: TextDirection.ltr,
          decoration: const InputDecoration(hintText: '192.168.100.1'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(d), child: const Text('إلغاء')),
          FilledButton(
              onPressed: () => Navigator.pop(d, ctl.text.trim()),
              child: const Text('حفظ')),
        ],
      ),
    );
    if (v == null) return;
    await AppState.i.setSetting('onuIp', v == OnuReader.host ? '' : v);
    if (mounted) setState(() {});
  }

  Future<void> _readOnu({bool silent = false}) async {
    if (_onuLoading) return;
    _set(() {
      _onuLoading = true;
      if (!silent) _onuErr = null;
    });
    try {
      final saved = '${AppState.i.settings['onuIp'] ?? ''}'.trim();
      final cls = '${AppState.i.settings['onuClass'] ?? ''}';
      final found = await OnuDiscovery.find(preferred: saved);
      if (found == null) {
        _set(() => _onuErr =
            'ما لكيت جهاز على العناوين المعروفة. تأكد إنك على واي فاي المشترك (مو بيانات الموبايل) وإن إذن «الشبكة المحلية» مفعّل للتطبيق بإعدادات الآيفون، أو اكتب العنوان بيدك.');
        return;
      }
      if (found.vendor == 'zte' || found.vendor == 'fiberhome') {
        _set(() => _onuErr =
            'تم التعرف على جهاز ${found.vendorName} (${found.ip}) لكن قراءة قيمه غير مدعومة بعد في هذا الإصدار؛ لا أعرض أي قراءة غير حقيقية.');
        return;
      }
      final r = await OnuReader.read(
          ip: found.ip, userClass: cls.isEmpty ? null : cls);
      _set(() {
        _onu = r;
        _onuAt = DateTime.now();
        _onuErr = null;
      });
    } on OnuError catch (e) {
      _set(() => _onuErr = switch (e.code) {
            'login' =>
              'الجهاز رفض الدخول: بيانات الدخول غير الافتراضية. اكتب بياناتك من زر «بيانات الدخول».',
            'unsupported' =>
              'هذا الموديل لا يدعم طريقة القراءة الحالية؛ لا أعرض أي قراءة غير حقيقية.',
            'unreachable' =>
              'ما كدرنا نوصل للجهاز. تأكد إنك على واي فاي المشترك (مو بيانات الموبايل) وإن إذن «الشبكة المحلية» مفعّل.',
            _ => 'ما فهمنا رد الجهاز؛ يمكن الموديل مو مدعوم.',
          });
    } catch (_) {
      _set(() => _onuErr = 'ما كدرنا نقرأ الجهاز.');
    } finally {
      _set(() => _onuLoading = false);
    }
  }

  Future<void> _editOnuCreds() async {
    final custom = await OnuCreds.isCustom();
    if (!mounted) return;
    final u = TextEditingController();
    final p = TextEditingController();
    final res = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('بيانات دخول جهاز الألياف'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(
              custom
                  ? 'تستخدم هسه بيانات محفوظة. تُخزَّن بالتخزين الآمن للنظام بس ولا تظهر بأي تقرير أو سجل.'
                  : 'تستخدم هسه حساب المصنع الافتراضي. إن غُيّرت كلمة المرور على الجهاز أدخلها هنا (تُخزَّن بالتخزين الآمن بس).',
              textAlign: TextAlign.right,
              style: const TextStyle(fontSize: 12.5)),
          const SizedBox(height: 8),
          TextField(
              controller: u,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(hintText: 'اسم المستخدم')),
          TextField(
              controller: p,
              obscureText: true,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(hintText: 'كلمة المرور')),
        ]),
        actions: [
          if (custom)
            TextButton(
                onPressed: () => Navigator.pop(d, 'reset'),
                child: const Text('استعادة الافتراضي')),
          TextButton(
              onPressed: () => Navigator.pop(d), child: const Text('إلغاء')),
          FilledButton(
              onPressed: () => Navigator.pop(d, 'save'),
              child: const Text('حفظ')),
        ],
      ),
    );
    if (res == 'save' && u.text.trim().isNotEmpty && p.text.isNotEmpty) {
      await OnuCreds.save(u.text.trim(), p.text);
    } else if (res == 'reset') {
      await OnuCreds.reset();
    }
    u.clear();
    p.clear();
  }

  Future<void> _cycleOnuClass() async {
    final cur = '${AppState.i.settings['onuClass'] ?? ''}';
    final next = cur.isEmpty ? 'B+' : (cur == 'B+' ? 'C+' : '');
    await AppState.i.setSetting('onuClass', next);
    final o = _onu;
    if (o != null) {
      // نعيد تقييم القراءة الحالية بالفئة الجديدة دون إعادة الدخول للجهاز
      _set(() => _onu = OnuReading(
            txDbm: o.txDbm,
            rxDbm: o.rxDbm,
            voltageMv: o.voltageMv,
            tempC: o.tempC,
            biasMa: o.biasMa,
            model: o.model,
            ponState: o.ponState,
            cpu: o.cpu,
            mem: o.mem,
            uptimeSec: o.uptimeSec,
            spec: OnuSpec.resolve(o.model, userClass: next.isEmpty ? null : next),
          ));
    } else {
      _set(() {});
    }
  }

  // ───────── التقييم ─────────
  BloatReport get _bloat => BloatReport(
      baseline: _latency, loadedDown: _loadedDown, loadedUp: _loadedUp);

  /// تصنيف الاستخدام من منطق موحد قابل للاختبار (net_health.dart): ثلاث حالات + سبب.
  List<UsageVerdict> _usage() => UsageAssessor.assess(
      dl: _download,
      ul: _upload,
      ping: _latency,
      jitter: _jitter,
      failPct: _failPct,
      bloat: _bloat);

  (String, Color) _fitOf(UsageFit f) => switch (f) {
        UsageFit.fits => (UsageAssessor.fitLabel(f), _green),
        UsageFit.conditional => (UsageAssessor.fitLabel(f), _amber),
        UsageFit.notNow => (UsageAssessor.fitLabel(f), _red),
        UsageFit.unknown => (UsageAssessor.fitLabel(f), _muted),
      };

  static const _siteIcons = <String, IconData>{
    'Instagram': Icons.photo_camera_outlined,
    'Facebook': Icons.people_alt_outlined,
    'YouTube': Icons.play_circle_outline_rounded,
    'WhatsApp': Icons.chat_bubble_outline_rounded,
    'Snapchat': Icons.photo_outlined,
    'TikTok': Icons.music_video_outlined,
    'Google': Icons.search_rounded,
    'Telegram': Icons.send_outlined,
    'Netflix': Icons.movie_outlined,
    'X': Icons.tag_rounded,
  };
  static IconData _siteIcon(String name) => _siteIcons[name] ?? Icons.public_rounded;

  static const _usageIcons = {
    'video4k': Icons.live_tv_rounded,
    'calls': Icons.videocam_rounded,
    'gaming': Icons.sports_esports_rounded,
    'browsing': Icons.public_rounded,
    'upload': Icons.cloud_upload_rounded,
  };

  List<(String, IconData, (String, Color))> _suits() => [
        for (final v in _usage())
          (
            UsageAssessor.names[v.key]!,
            _usageIcons[v.key]!,
            _fitOf(v.fit),
          ),
      ];

  (String, Color) _rateSpeed(double? v) {
    if (v == null) return ('—', _muted);
    if (v >= 50) return ('ممتاز', _green);
    if (v >= 20) return ('جيد جداً', _green);
    if (v >= 8) return ('مقبول', _amber);
    return ('ضعيف', _red);
  }

  (String, Color) _ratePing(int? v) {
    if (v == null) return ('—', _muted);
    if (v <= 50) return ('جيد جداً', _green);
    if (v <= 100) return ('جيد', _green);
    if (v <= 200) return ('مقبول', _amber);
    return ('ضعيف', _red);
  }

  (String, Color) _rateJitter(int? v) {
    if (v == null) return ('—', _muted);
    if (v <= 15) return ('مستقر', _green);
    if (v <= 40) return ('مقبول', _amber);
    return ('متذبذب', _red);
  }

  (String, Color) _rateFail(double? v) {
    if (v == null) return ('—', _muted);
    if (v == 0) return ('ماكو', _green);
    if (v < 10) return ('قليل', _amber);
    return ('مرتفع', _red);
  }

  String _report() {
    final t = DateFormat('yyyy/MM/dd HH:mm', 'en')
        .format(_finishedAt ?? DateTime.now());
    final blocked = _sites.where((s) => s.blocked).map((s) => s.name).toList();
    final suits = _suits();
    return [
      'تقرير فحص الإنترنت',
      t,
      '',
      'التحميل: ${_fmt(_download)} Mbps',
      'الرفع: ${_fmt(_upload)} Mbps',
      'التأخير: ${_latency ?? '--'} ms',
      'التذبذب: ${_jitter ?? '--'} ms',
      'طلبات HTTPS الفاشلة: ${_failPct == null ? '--' : _failPct!.toStringAsFixed(0)}% (ليست فقدان حزم)',
      '',
      if (_sites.isNotEmpty)
        blocked.isEmpty
            ? 'المواقع: كلها تعمل'
            : 'فشل فحص الوصول لـ: ${blocked.join('، ')} (مو بالضرورة حجب)',
      if (_diag != null)
        _diag!.score == null
            ? 'قياسات غير كافية لتقييم صحة الشبكة'
            : 'صحة الشبكة: ${_diag!.score}/100 (${_diag!.grade}${_diag!.conclusive ? '' : '، أولي غير قطعي'}) · موثوقية القياس ${_conf?.score ?? '--'}%',
      if (_pick != null) 'الخادم: ${_pick!.down.server.name} · الاتصال: ${LinkWatch.label(_link)}',
      if (_diag != null)
        for (final f in _diag!.findings.where((x) => x.severity > 0)) '• ${f.title}: ${f.fix}',
      'مناسب لـ: ${suits.where((s) => s.$3.$1 == 'يناسب').map((s) => s.$1).join('، ')}',
      if (_onu?.rxDbm != null)
        'إشارة الألياف RX: ${_onu!.rxDbm} dBm (${_onu!.rxRating.$1})',
    ].join('\n');
  }

  String _fmt(double? v) => v == null ? '--' : v.toStringAsFixed(1);

  Color get _bg => Theme.of(context).scaffoldBackgroundColor;
  // كل ألوان الشاشة من الثيم الحالي (الستة + الفاتح) بدل لوحة ثابتة فاتح/داكن.
  ColorScheme get _cs => Theme.of(context).colorScheme;
  SemanticColors get _sem => SemanticColors.of(context);
  Color get _ink => _cs.onSurface;
  Color get _muted =>
      AppTheme.legible(_cs.onSurface.withOpacity(.62), _cs.surface, min: 3);
  Color get _surf => _cs.surface;
  Color get _line => _cs.outlineVariant;
  Color get _soft => Color.alphaBlend(_cs.onSurface.withOpacity(.04), _cs.surface);
  // دلالات القياس: جيد/تنبيه/سيئ/معلومة، وسلسلتا التحميل والرفع
  Color get _green => _sem.ok;
  Color get _amber => _sem.warn;
  Color get _red => _sem.bad;
  Color get _teal => _sem.info;
  Color get _blue => _sem.download;
  Color get _violet => _sem.upload;

  // ───────── الواجهة ─────────
  @override
  Widget build(BuildContext context) {
    // السبب الجذري للخطوط الصفراء: الشاشة تُفتح كصفحة مستقلة بلا Scaffold/Material، فلا يوجد
    // DefaultTextStyle فيرسم Flutter الافتراضي (تسطير أصفر مزدوج). Material هنا يوفّره.
    // والسبب الجذري للتداخل مع Dynamic Island: SafeArea كانت top:false بلا AppBar.
    final canPop = Navigator.of(context).canPop();
    final desktop = defaultTargetPlatform == TargetPlatform.windows;
    final controls = [
      ValueListenableBuilder<int>(
          valueListenable: _tick, builder: (_, __, ___) => _gauge()),
      _stages(),
      _modeBar(),
      const SizedBox(height: 12),
      _mainButton(),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(_error!,
              textAlign: TextAlign.center,
              style: TextStyle(color: _red, fontSize: 12)),
        ),
    ];
    final results = [
      if (_phase == _Phase.done) ..._results(),
      if (_phase == _Phase.done) ..._diagCards(),
      ..._historyCard(),
      const SizedBox(height: 16),
      _onuCard(),
    ];
    final header = Row(children: [
      if (canPop) const BackButton(),
      Flexible(
        child: Text(desktop ? 'MILANO Speed Intelligence' : 'فحص الإنترنت',
            style: TextStyle(
                color: _ink, fontSize: 16, fontWeight: FontWeight.w800)),
      ),
    ]);
    return Material(
      color: _bg,
      child: SafeArea(
        child: LayoutBuilder(builder: (context, constraints) {
          if (!desktop || constraints.maxWidth < 920) {
            return ListView(
              padding: EdgeInsets.fromLTRB(14, 8, 14, desktop ? 24 : 128),
              children: [if (canPop || desktop) header, ...controls, ...results],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: header,
              ),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: Text('يقيس الفحص اتصال هذا الجهاز. فحص ONU منفصل عن قياس السرعة.'),
              ),
              const Divider(),
              Expanded(
                child: Row(children: [
                  Expanded(
                    child: ListView(
                      key: const PageStorageKey('desktop-speed-controls'),
                      padding: const EdgeInsets.all(16),
                      children: controls,
                    ),
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(
                    flex: 2,
                    child: ListView(
                      key: const PageStorageKey('desktop-speed-results'),
                      padding: const EdgeInsets.all(16),
                      children: [
                        Text('النتائج والتشخيص',
                            style: Theme.of(context).textTheme.titleLarge),
                        if (_phase != _Phase.done)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 12),
                            child: Text('تظهر القياسات هنا بعد اكتمال الفحص.'),
                          ),
                        ...results,
                      ],
                    ),
                  ),
                ]),
              ),
            ],
          );
        }),
      ),
    );
  }

  Widget _card({required Widget child, EdgeInsets? pad, Color? color}) =>
      Container(
        padding: pad ?? EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: color ?? _surf,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: _line),
        ),
        child: child,
      );

  Color get _phaseColor => switch (_phase) {
        _Phase.ping => _amber,
        _Phase.sites => _teal,
        _Phase.upload => _violet,
        _ => _blue,
      };

  Widget _gauge() {
    final isPing = _phase == _Phase.ping;
    final value = switch (_phase) {
      _Phase.ping => _pings.isEmpty ? 0.0 : _pings.last,
      _Phase.download || _Phase.upload => _liveSpeed,
      _Phase.done => _download ?? 0,
      _ => 0.0,
    };
    final bp = isPing ? _pingTicks : _speedTicks;
    final frac = _mapTick(value, bp);
    final label = switch (_phase) {
      _Phase.ping => 'دا يفحص الاتصال',
      _Phase.sites => 'فحص المواقع',
      _Phase.download => 'دا يحمّل',
      _Phase.upload => 'دا يرفع',
      _Phase.done => 'اكتمل الفحص · التحميل',
      _ => 'جاهز نفحص',
    };
    final text = _phase == _Phase.sites
        ? '…'
        : (_phase == _Phase.idle ? '0' : value.toStringAsFixed(value >= 100 ? 0 : 1));
    // التدريج والرقم LTR دائماً (0 → الأعلى من اليسار لليمين) داخل واجهة RTL.
    return Directionality(
      textDirection: TextDirection.ltr,
      child: SizedBox(
      height: 270,
      child: Stack(alignment: Alignment.center, children: [
        Positioned.fill(
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: frac),
            duration: Duration(milliseconds: 250),
            builder: (_, f, __) => CustomPaint(
                painter: _ArcPainter(f, _phaseColor, bp, _line, _muted)),
          ),
        ),
        Column(mainAxisSize: MainAxisSize.min, children: [
          Directionality(
            textDirection: TextDirection.rtl,
            child: Text(label,
                style: TextStyle(
                    color: _phaseColor,
                    fontSize: 13,
                    fontWeight: FontWeight.w800)),
          ),
          SizedBox(height: 4),
          Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(text,
                    style: TextStyle(
                        color: _ink,
                        fontSize: 58,
                        fontWeight: FontWeight.w900,
                        height: 1.1)),
                SizedBox(width: 4),
                Text(isPing ? 'ms' : 'Mbps',
                    style: TextStyle(color: _muted, fontSize: 14)),
              ]),
          SizedBox(height: 6),
          SizedBox(
            width: 150,
            height: 34,
            child: _samples.length > 2 &&
                    (_phase == _Phase.download || _phase == _Phase.upload)
                ? CustomPaint(painter: _SparkPainter(_samples, _phaseColor))
                : null,
          ),
        ]),
      ]),
    ));
  }

  Widget _stage(String title, IconData icon, _Phase p, String? value) {
    final order = [_Phase.download, _Phase.upload, _Phase.sites, _Phase.ping];
    final cur = _phase == _Phase.done ? 99 : order.indexOf(_phase);
    final me = order.indexOf(p);
    final done = value != null && (cur > me);
    final active = _phase == p;
    final c = done ? _green : (active ? _phaseColor : _muted);
    return Expanded(
      child: Container(
        margin: EdgeInsets.symmetric(horizontal: 3),
        padding: EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: active ? c.withOpacity(.1) : _surf,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
              color: active || done ? c.withOpacity(.7) : _line),
        ),
        child: Column(children: [
          Icon(done ? Icons.check_circle_rounded : icon, color: c, size: 22),
          SizedBox(height: 4),
          Text(title,
              style: TextStyle(
                  color: _ink, fontSize: 11, fontWeight: FontWeight.w700)),
          Text(value ?? '—',
              style: TextStyle(color: c, fontSize: 10.5)),
        ]),
      ),
    );
  }

  Widget _stages() => Row(children: [
        _stage('التحميل', Icons.arrow_downward_rounded, _Phase.download,
            _download == null ? null : '${_fmt(_download)} Mbps'),
        _stage('الرفع', Icons.arrow_upward_rounded, _Phase.upload,
            _upload == null ? null : '${_fmt(_upload)} Mbps'),
        _stage('المواقع', Icons.public_rounded, _Phase.sites,
            _sites.isEmpty
                ? null
                : '${_sites.where((s) => !s.blocked).length}/${_sites.length}'),
        _stage('الاتصال', Icons.cloud_outlined, _Phase.ping,
            _latency == null ? null : '$_latency ms'),
      ]);

  Widget _modeBar() => Padding(
        padding: EdgeInsets.only(top: 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            for (final m in DiagMode.values)
              Expanded(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 3),
                  child: ChoiceChip(
                    label: SizedBox(
                        width: double.infinity,
                        child: Text(
                            m == DiagMode.quick ? 'فحص سريع' : 'فحص شامل',
                            textAlign: TextAlign.center)),
                    selected: _mode == m,
                    onSelected: _running ? null : (_) => _set(() => _mode = m),
                  ),
                ),
              ),
          ]),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: _running ? null : _pickPlan,
              icon: Icon(Icons.person_search_rounded, size: 16),
              label: Text(_planLabel == null
                  ? 'مقارنة مع باقة مشترك (اختياري)'
                  : 'الباقة: $_planLabel${_plan == null ? ' (بلا سرعة: لا مقارنة)' : ' · ${_plan!.mbps.toStringAsFixed(0)} Mbps (${_plan!.source == 'manual' ? 'يدوي' : 'API'})'}',
                  style: TextStyle(fontSize: 12)),
            ),
          ),
          if (_running && _phaseNote.isNotEmpty)
            Text(_phaseNote,
                textAlign: TextAlign.center,
                style: TextStyle(color: _muted, fontSize: 11)),
        ]),
      );

  String _serverLabel(ServerStat st) {
    final where = switch (st.locality) {
      'local' => 'محلي مؤكد (${st.colo})',
      'nearby' => 'قريب (الموقع غير مؤكد)',
      _ => st.colo != null ? 'دولي (${st.colo})' : 'دولي',
    };
    return '${st.server.name} · $where · ${st.medianMs} ms';
  }

  Color _sevColor(int s) => s >= 2 ? _red : (s == 1 ? _amber : _green);

  List<Widget> _diagCards() {
    final d = _diag;
    if (d == null) return const [];
    final c = _conf;
    final st = _stack;
    final pick = _pick;
    final sc = d.score;
    final scoreColor = sc == null || !d.conclusive
        ? _muted
        : (sc >= 80 ? _green : (sc >= 55 ? _amber : _red));
    return [
      _title('ملخص Zeus Network Intelligence'),
      _card(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Container(
              width: 76,
              height: 76,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: scoreColor, width: 5)),
              child: Text(sc == null ? '—' : '$sc',
                  style: TextStyle(
                      color: scoreColor,
                      fontSize: 26,
                      fontWeight: FontWeight.w900)),
            ),
            SizedBox(width: 14),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                        d.conclusive
                            ? 'صحة الشبكة: ${d.grade}'
                            : (sc == null
                                ? 'قياسات غير كافية للتقييم'
                                : 'تقييم أولي غير قطعي'),
                        style: TextStyle(
                            color: _ink,
                            fontSize: 15,
                            fontWeight: FontWeight.w800)),
                    SizedBox(height: 4),
                    if (c != null)
                      Text('موثوقية القياس: ${c.label} (${c.score}%)',
                          style: TextStyle(color: _muted, fontSize: 12)),
                    if (d.planRatio != null)
                      Text(
                          'السرعة مقابل الباقة: ${(d.planRatio! * 100).round()}%',
                          style: TextStyle(color: _muted, fontSize: 12)),
                  ]),
            ),
          ]),
          SizedBox(height: 10),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final e in d.parts.entries)
              _chip(
                  '${e.key}: ${e.value == null ? 'لم يُقَس' : e.value}',
                  e.value == null
                      ? _muted
                      : (e.value! >= 75 ? _green : (e.value! >= 50 ? _amber : _red))),
          ]),
          if (!d.conclusive && d.limits.isNotEmpty) ...[
            SizedBox(height: 8),
            for (final l in d.limits)
              Text('⚠ $l',
                  textAlign: TextAlign.right,
                  style: TextStyle(color: _amber, fontSize: 11.5)),
          ],
        ]),
      ),
      for (final f in d.findings.where((x) => x.severity >= 1)) ...[
        SizedBox(height: 8),
        _card(
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [
                  Icon(
                      f.severity >= 2
                          ? Icons.error_rounded
                          : (f.severity == 1
                              ? Icons.warning_amber_rounded
                              : Icons.info_rounded),
                      color: _sevColor(f.severity),
                      size: 20),
                  SizedBox(width: 8),
                  Expanded(
                      child: Text(f.title,
                          style: TextStyle(
                              color: _ink,
                              fontWeight: FontWeight.w800,
                              fontSize: 13.5))),
                  Text(
                      'ثقة ${f.confidence >= 80 ? 'عالية' : (f.confidence >= 55 ? 'متوسطة' : 'منخفضة')}',
                      style: TextStyle(color: _muted, fontSize: 11)),
                ]),
                SizedBox(height: 6),
                Text(f.cause,
                    textAlign: TextAlign.right,
                    style: TextStyle(color: _ink, fontSize: 12.5)),
                if (f.fix.isNotEmpty) ...[
                  SizedBox(height: 4),
                  Text('الحل: ${f.fix}',
                      textAlign: TextAlign.right,
                      style: TextStyle(color: _muted, fontSize: 12)),
                ],
              ]),
        ),
      ],
      if (d.reasons.isNotEmpty) ...[
        SizedBox(height: 8),
        _fold('ليش هذي الدرجة؟', [
          for (final r in d.reasons)
            Padding(
              padding: EdgeInsets.only(top: 3),
              child: Text('• $r',
                  textAlign: TextAlign.right,
                  style: TextStyle(color: _muted, fontSize: 11.5)),
            ),
        ]),
      ],
      if (d.findings.any((x) => x.severity < 1)) ...[
        SizedBox(height: 8),
        _fold('ملاحظات إضافية (${d.findings.where((x) => x.severity < 1).length})', [
          for (final f in d.findings.where((x) => x.severity < 1))
            Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text('• ${f.title}: ${f.cause}',
                  textAlign: TextAlign.right,
                  style: TextStyle(color: _muted, fontSize: 11.5)),
            ),
        ]),
      ],
      if (c != null) ...[
        SizedBox(height: 8),
        _fold('موثوقية القياس', [
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final e in c.parts.entries)
              _chip('${e.key} ${e.value}/20',
                  e.value >= 15 ? _green : (e.value >= 9 ? _amber : _red)),
          ]),
          for (final n in c.notes)
            Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text('• $n',
                  textAlign: TextAlign.right,
                  style: TextStyle(color: _muted, fontSize: 11.5)),
            ),
        ]),
      ],
      SizedBox(height: 8),
      _fold('تفاصيل متقدمة', [
          if (pick != null)
            _kv('خادم التحميل', _serverLabel(pick.down)),
          if (pick != null)
            _kv('خادم الرفع', pick.up?.name ?? 'ماكو سيرفر رفع شغّال'),
          if (pick != null && pick.down.locality == 'international')
            _kv('خادم محلي', 'ما لكينا خادم محلي مؤكد'),
          if (_intlR != null)
            _kv('سرعة دولية (${_intlR!.server})',
                '${_intlR!.mbps.toStringAsFixed(1)} Mbps'),
          if (pick != null)
            _kv('الخوادم المجرَّبة',
                pick.stats.map((x) => '${x.server.name}:${x.medianMs ?? 'فشل'}').join(' · ')),
          if (_dlR != null && _dlR!.warnings.contains('compressed'))
            _kv('تحذير', 'الخادم ضغط الرد: السرعة قد تكون مبالغاً فيها'),
          _kv('الاتصال', LinkWatch.label(_link)),
          if (_dlR != null)
            _kv('اتصالات التحميل', '${_dlR!.streams} (قياس ${(_dlR!.measuredMs / 1000).toStringAsFixed(1)} ث بعد الإحماء)'),
          if (_ulR != null)
            _kv('اتصالات الرفع', '${_ulR!.streams} (قياس ${(_ulR!.measuredMs / 1000).toStringAsFixed(1)} ث بعد الإحماء)'),
          if (st != null) ...[
            _kv('DNS (مواقع شائعة)', st.dnsMs == null ? 'لم يُقَس' : '${st.dnsMs} ms'),
            _kv('DNS (اسم غير مخزن)',
                st.dnsColdMs == null ? 'لم يُقَس' : '${st.dnsColdMs} ms'),
            _kv('IPv4', st.v4 ? '${st.v4Ms} ms' : 'غير متاح'),
            _kv('IPv6', st.v6 ? '${st.v6Ms} ms' : 'غير متاح'),
          ],
          _kv('نوع زمن الاستجابة', 'HTTPS وليس ICMP Ping'),
          if (_plan != null) _kv('مصدر سرعة الباقة', _plan!.source == 'manual' ? 'إدخال يدوي' : _plan!.source),
      ]),
    ];
  }

  /// قسم قابل للتوسيع للتفاصيل المتقدمة (مغلق افتراضياً).
  Widget _fold(String title, List<Widget> children) => _card(
        pad: EdgeInsets.zero,
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: EdgeInsets.symmetric(horizontal: 14),
            childrenPadding: EdgeInsets.fromLTRB(14, 0, 14, 12),
            title: Text(title,
                style: TextStyle(
                    color: _ink, fontWeight: FontWeight.w800, fontSize: 13.5)),
            children: children,
          ),
        ),
      );

  Widget _kv(String k, String v) => Padding(
        padding: EdgeInsets.symmetric(vertical: 2),
        child: Row(children: [
          Text(k, style: TextStyle(color: _muted, fontSize: 12)),
          SizedBox(width: 8),
          Expanded(
              child: Text(v,
                  textDirection: TextDirection.ltr,
                  textAlign: TextAlign.right,
                  style: TextStyle(color: _ink, fontSize: 12))),
        ]),
      );

  List<Widget> _historyCard() {
    final h = _history;
    if (h.isEmpty) return const [];
    String f(dynamic v, [int d = 0]) =>
        v is num ? v.toStringAsFixed(d) : '—';
    final latest = h.first;
    final prev = h.length > 1 ? h[1] : null;
    String delta(String k) {
      if (prev == null) return '';
      final a = latest[k], b = prev[k];
      if (a is! num || b is! num) return '';
      final d = a - b;
      return d == 0 ? '' : (d > 0 ? ' ▲${d.toStringAsFixed(0)}' : ' ▼${(-d).toStringAsFixed(0)}');
    }
    return [
      SizedBox(height: 12),
      _title('سجل الفحوصات'),
      _card(
        child: Column(children: [
          for (final e in h.take(6))
            Padding(
              padding: EdgeInsets.symmetric(vertical: 4),
              child: Row(children: [
                Text('${f(e['score'])}/100',
                    style: TextStyle(
                        color: _ink, fontWeight: FontWeight.w800, fontSize: 12)),
                Spacer(),
                Text(
                    '↓${f(e['dl'], 1)}  ↑${f(e['ul'], 1)}  ${f(e['ping'])}ms',
                    textDirection: TextDirection.ltr,
                    style: TextStyle(color: _muted, fontSize: 11.5)),
                SizedBox(width: 8),
                Text(
                    DateFormat('MM/dd HH:mm', 'en').format(
                        DateTime.tryParse('${e['t']}')?.toLocal() ??
                            DateTime.now()),
                    style: TextStyle(color: _muted, fontSize: 11)),
              ]),
            ),
          if (prev != null)
            Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                  'مقارنة بالفحص السابق: تحميل${delta('dl')} · رفع${delta('ul')} · درجة${delta('score')}',
                  textAlign: TextAlign.right,
                  style: TextStyle(color: _muted, fontSize: 11.5)),
            ),
        ]),
      ),
    ];
  }

  Widget _mainButton() => _running
      ? SizedBox(
          height: 52,
          child: OutlinedButton.icon(
            onPressed: _stop,
            icon: Icon(Icons.stop_rounded),
            label: Text('إيقاف الفحص'),
            style: OutlinedButton.styleFrom(
              foregroundColor: _red,
              backgroundColor: SemanticColors.soft(_red, _surf),
              side: BorderSide(color: _red.withOpacity(.45)),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
            ),
          ),
        )
      : SizedBox(
          height: 52,
          child: FilledButton.icon(
            onPressed: _run,
            icon: Icon(_phase == _Phase.done
                ? Icons.refresh_rounded
                : Icons.speed_rounded),
            label: Text(_phase == _Phase.done ? 'إعادة الفحص' : 'ابدأ الفحص'),
            style: FilledButton.styleFrom(
              backgroundColor: _blue,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
            ),
          ),
        );

  Widget _chip(String t, Color c) => Container(
        padding: EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
            color: c.withOpacity(.12),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: c.withOpacity(.5))),
        child: Text(t,
            style: TextStyle(
                color: c, fontSize: 11.5, fontWeight: FontWeight.w800)),
      );

  Widget _title(String t) => Padding(
        padding: EdgeInsets.only(top: 18, bottom: 8),
        child: Text(t,
            textAlign: TextAlign.right,
            style: TextStyle(
                color: _ink, fontSize: 16, fontWeight: FontWeight.w900)),
      );

  Widget _badge((String, Color) r) => Container(
        padding: EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
            color: r.$2.withOpacity(.14),
            borderRadius: BorderRadius.circular(8)),
        child: Text(r.$1,
            style: TextStyle(
                color: r.$2, fontSize: 10.5, fontWeight: FontWeight.w800)),
      );

  Widget _metricCard(String label, String value, String unit,
          (String, Color) rate, List<double> spark, Color color) =>
      Expanded(
        child: _card(
          child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(label, style: TextStyle(color: _muted, fontSize: 12)),
            SizedBox(height: 2),
            Row(
                mainAxisAlignment: MainAxisAlignment.end,
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(unit, style: TextStyle(color: _muted, fontSize: 11)),
                  SizedBox(width: 3),
                  Text(value,
                      style: TextStyle(
                          color: _ink,
                          fontSize: 26,
                          fontWeight: FontWeight.w900)),
                ]),
            SizedBox(height: 4),
            _badge(rate),
            SizedBox(height: 6),
            SizedBox(
                height: 30,
                width: double.infinity,
                child: spark.length > 2
                    ? CustomPaint(painter: _SparkPainter(spark, color))
                    : null),
          ]),
        ),
      );

  List<Widget> _results() {
    final timeText = _finishedAt == null
        ? '—'
        : DateFormat('HH:mm', 'en').format(_finishedAt!);
    final suits = _suits();
    return [
      _title('نتيجة الفحص'),
      Row(children: [
        Expanded(
          child: _card(
            color: _blue,
            child: _speedBig('Download', _download, Icons.arrow_downward_rounded,
                _dlSeries, true),
          ),
        ),
        SizedBox(width: 10),
        Expanded(
          child: _card(
            child: _speedBig(
                'Upload', _upload, Icons.arrow_upward_rounded, _ulSeries, false),
          ),
        ),
      ]),
      SizedBox(height: 10),
      Row(children: [
        _metricCard('التأخير HTTPS', '${_latency ?? '--'}', 'ms', _ratePing(_latency),
            _pings, _blue),
        SizedBox(width: 10),
        _metricCard(
            'التذبذب',
            '${_jitter ?? '--'}',
            'ms',
            _rateJitter(_jitter),
            [for (var i = 1; i < _pings.length; i++) (_pings[i] - _pings[i - 1]).abs()],
            _teal),
      ]),
      SizedBox(height: 10),
      _card(
        child: Row(children: [
          _badge(_rateFail(_failPct)),
          Spacer(),
          Text(
              'طلبات فاشلة ${_failPct == null ? '--' : _failPct!.toStringAsFixed(0)}% (HTTPS)',
              style: TextStyle(
                  color: _ink, fontSize: 13, fontWeight: FontWeight.w800)),
          SizedBox(width: 8),
          Text('· ${_dataMb.toStringAsFixed(1)}MB · $timeText',
              style: TextStyle(color: _muted, fontSize: 11)),
        ]),
      ),
      if (_loadedDown != null || _loadedUp != null) ..._loadedCard(),
      _title('شنو يناسب خطك؟'),
      GridView.count(
        crossAxisCount: 2,
        shrinkWrap: true,
        physics: NeverScrollableScrollPhysics(),
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
        childAspectRatio: 2.6,
        children: [
          for (final s in suits)
            _card(
              pad: EdgeInsets.symmetric(horizontal: 12),
              child: Row(children: [
                Icon(s.$2, color: s.$3.$2, size: 22),
                SizedBox(width: 8),
                Expanded(
                  child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(s.$1,
                            style: TextStyle(
                                color: _ink,
                                fontSize: 12,
                                fontWeight: FontWeight.w800)),
                        Text(s.$3.$1,
                            style: TextStyle(color: s.$3.$2, fontSize: 11)),
                      ]),
                ),
              ]),
            ),
        ],
      ),
      for (final v in _usage().where(
          (v) => v.fit == UsageFit.conditional || v.fit == UsageFit.notNow))
        Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text('${UsageAssessor.names[v.key]}: ${v.reason}',
              textAlign: TextAlign.right,
              style: TextStyle(color: _muted, fontSize: 11.5)),
        ),
      if (_sites.isNotEmpty) ...[
        _title('المواقع والألعاب'),
        _card(
          child: Column(children: [
            Wrap(spacing: 6, runSpacing: 6, children: [
              _chip('وصول ناجح ${_sites.where((x) => !x.blocked).length} من ${_sites.length}',
                  _sites.every((x) => !x.blocked) ? _green : _amber),
              for (final x in _sites.where((x) => x.blocked))
                _chip('${x.name}: ما يوصل', _red),
            ]),
            SizedBox(height: 10),
            GridView.count(
              crossAxisCount: 2,
              shrinkWrap: true,
              physics: NeverScrollableScrollPhysics(),
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              childAspectRatio: 2.7,
              children: [
                for (final x in _sites)
                  Container(
                    padding: EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: _soft,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(children: [
                      Container(
                        width: 30,
                        height: 30,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                              color: x.blocked ? _red : _teal, width: 1.5),
                        ),
                        // أيقونة محايدة حسب نوع الخدمة (ما عندنا أصول شعارات مرخّصة،
                        // وما نحمّل شعارات من الإنترنت أثناء الفحص)
                        child: Icon(_siteIcon(x.name),
                            size: 16, color: x.blocked ? _red : _teal),
                      ),
                      Spacer(),
                      Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(x.name,
                                style: TextStyle(
                                    color: _ink,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800)),
                            Text(x.blocked ? 'فشل فحص الوصول' : '${x.ms} ms',
                                style: TextStyle(
                                    color: x.blocked
                                        ? _red
                                        : (x.ms! > 800 ? _amber : _teal),
                                    fontSize: 11)),
                          ]),
                    ]),
                  ),
              ],
            ),
          ]),
        ),
      ],
      if (_regions.isNotEmpty) ..._regionCards(),
      _title('إرسال التقرير'),
      Row(children: [
        Expanded(
          child: OutlinedButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: _report()));
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('نُسخ التقرير: الصقه حيث تريد'),
                      backgroundColor: _ink,
                      behavior: SnackBarBehavior.floating,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ));
              }
            },
            icon: Icon(Icons.copy_rounded, size: 18),
            label: Text('نسخ'),
          ),
        ),
        SizedBox(width: 10),
        Expanded(
          child: FilledButton.icon(
            onPressed: () => Share.share(_report()),
            icon: Icon(Icons.share_rounded, size: 18),
            label: Text('مشاركة للمشترك'),
            style: FilledButton.styleFrom(backgroundColor: _green),
          ),
        ),
      ]),
    ];
  }

  List<Widget> _loadedCard() {
    final idle = _latency ?? 0;
    final br = _bloat;
    final (g, c, note) = switch (br.grade) {
      BloatGrade.a => ('A', _green, 'ممتاز، التأخير ثابت حتى مع الضغط'),
      BloatGrade.b => ('B', _green, 'جيد، وقد يتأخر قليلاً عند التحميل الكثيف'),
      BloatGrade.c => ('C', _amber, 'يتأخر عند الضغط، قد تتقطع المكالمات والألعاب'),
      BloatGrade.d => ('D', _red, 'تأخير كبير عند الضغط (Bufferbloat)'),
      null => ('—', _muted, 'ما اكتملت عينات كافية لدرجة مؤكدة'),
    };
    Widget bar(String l, int? v) {
      final x = v ?? 0;
      return Padding(
        padding: EdgeInsets.only(bottom: 8),
        child: Row(children: [
          SizedBox(
              width: 58,
              child: Text('$x ms',
                  style: TextStyle(color: _ink, fontSize: 12))),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: (x / 300).clamp(0.02, 1.0),
                minHeight: 7,
                backgroundColor: _line,
                color: x - idle > 60 ? _amber : _blue,
              ),
            ),
          ),
          SizedBox(width: 8),
          SizedBox(
              width: 58,
              child: Text(l,
                  textAlign: TextAlign.right,
                  style: TextStyle(color: _muted, fontSize: 12))),
        ]),
      );
    }

    return [
      _title('جودة الخط تحت الضغط'),
      _card(
        child: Column(children: [
          Row(children: [
            Container(
              width: 54,
              height: 54,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: c, width: 3)),
              child: Text(g,
                  style: TextStyle(
                      color: c, fontSize: 24, fontWeight: FontWeight.w900)),
            ),
            SizedBox(width: 12),
            Expanded(
              child: Column(children: [
                bar('بلا حمل', idle),
                bar('أثناء التحميل', _loadedDown),
                bar('أثناء الرفع', _loadedUp),
              ]),
            ),
          ]),
          Text(note,
              textAlign: TextAlign.center,
              style: TextStyle(color: c, fontSize: 12)),
          if (br.deltaDown != null || br.deltaUp != null) ...[
            SizedBox(height: 6),
            Text(
                'الفرق عن الأساسي: تحميل ${br.deltaDown == null ? '--' : '+${br.deltaDown}'} ms · رفع ${br.deltaUp == null ? '--' : '+${br.deltaUp}'} ms',
                textAlign: TextAlign.center,
                style: TextStyle(color: _muted, fontSize: 11.5)),
          ],
          if (br.grade == BloatGrade.c || br.grade == BloatGrade.d) ...[
            SizedBox(height: 8),
            for (final t in BloatReport.suggestions)
              Padding(
                padding: EdgeInsets.only(bottom: 3),
                child: Text('• $t',
                    textAlign: TextAlign.right,
                    style: TextStyle(color: _muted, fontSize: 11.5)),
              ),
          ],
        ]),
      ),
    ];
  }

  List<Widget> _regionCards() => [
        _title('خوادم المنطقة'),
        _card(
          child: Column(children: [
            for (final r in _regions)
              Padding(
                padding: EdgeInsets.only(bottom: 10),
                child: Column(children: [
                  Row(children: [
                    Text(r.ms == null ? 'ما يوصل' : '${r.ms} ms',
                        style: TextStyle(
                            color: r.ms == null ? _red : _ink,
                            fontWeight: FontWeight.w800)),
                    Spacer(),
                    Text(r.name,
                        style: TextStyle(
                            color: _ink,
                            fontSize: 13,
                            fontWeight: FontWeight.w800)),
                  ]),
                  SizedBox(height: 4),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(5),
                    child: LinearProgressIndicator(
                      value: ((r.ms ?? 400) / 400).clamp(0.03, 1.0),
                      minHeight: 6,
                      backgroundColor: _line,
                      color: r.failPct > 20 ? _red : (r.failPct > 0 ? _amber : _blue),
                    ),
                  ),
                  SizedBox(height: 3),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Text(
                        'Jitter ${r.jitter} ms · فشل ${r.failPct.toStringAsFixed(0)}%',
                        style: TextStyle(
                            color: r.failPct > 20 ? _red : _muted, fontSize: 11)),
                  ),
                ]),
              ),
          ]),
        ),
      ];

  Widget _speedBig(
      String label, double? v, IconData icon, List<double> series, bool dark) {
    final r = _rateSpeed(v);
    final fg = dark ? Colors.white : _ink;
    final sub = dark ? Colors.white70 : _muted;
    final peak = SpeedStats.peakInstant(series);
    final sustained = SpeedStats.sustainedPeak(series);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Container(
          padding: EdgeInsets.all(5),
          decoration: BoxDecoration(
              color: dark ? Colors.white24 : _soft,
              shape: BoxShape.circle),
          child: Icon(icon, color: dark ? Colors.white : _violet, size: 15),
        ),
        Spacer(),
        Text(label, style: TextStyle(color: sub, fontSize: 12)),
      ]),
      SizedBox(height: 8),
      Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(_fmt(v),
                style: TextStyle(
                    color: fg, fontSize: 30, fontWeight: FontWeight.w900)),
            SizedBox(width: 4),
            Text('Mbps', style: TextStyle(color: sub, fontSize: 11)),
          ]),
      SizedBox(height: 4),
      Row(children: [
        Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: r.$2, shape: BoxShape.circle)),
        SizedBox(width: 5),
        Text(r.$1,
            style: TextStyle(
                color: dark ? Colors.white : r.$2,
                fontSize: 12,
                fontWeight: FontWeight.w700)),
      ]),
      if (peak != null)
        Text(
            sustained == null
                ? 'ذروة لحظية ${peak.toStringAsFixed(1)} Mbps'
                : 'ذروة لحظية ${peak.toStringAsFixed(1)} · مستدامة ${sustained.toStringAsFixed(1)} Mbps',
            style: TextStyle(color: sub, fontSize: 10.5)),
      SizedBox(height: 6),
      SizedBox(
          height: 36,
          width: double.infinity,
          child: series.length > 2
              ? CustomPaint(
                  painter: _SparkPainter(
                      series, dark ? Colors.white : _violet))
              : null),
    ]);
  }

  // ───────── بطاقة الأونيو ─────────
  Widget _onuCard() {
    final o = _onu;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _title('جهاز الألياف (ONU)'),
      if (o == null)
        _card(
          child: Column(children: [
            Text(
                'اقرأ قوة الإشارة والحرارة والفولتية مباشرة من جهاز الألياف عند المشترك. اتصل بواي فاي المشترك أولاً.',
                textAlign: TextAlign.right,
                style: TextStyle(color: _muted, fontSize: 12)),
            if (_onuErr != null) ...[
              SizedBox(height: 8),
              Text(_onuErr!,
                  textAlign: TextAlign.right,
                  style: TextStyle(color: _red, fontSize: 12)),
            ],
            SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: _editOnuCreds,
                icon: Icon(Icons.key_rounded, size: 14),
                label: Text('بيانات الدخول', style: TextStyle(fontSize: 12)),
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: _editOnuIp,
                icon: Icon(Icons.edit_rounded, size: 14),
                label: Text('العنوان: $_onuIp',
                    textDirection: TextDirection.ltr,
                    style: TextStyle(fontSize: 12)),
              ),
            ),
            SizedBox(
              width: double.infinity,
              height: 46,
              child: FilledButton.icon(
                onPressed: _onuLoading ? null : () => _readOnu(),
                icon: _onuLoading
                    ? SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : Icon(Icons.sensors_rounded, size: 18),
                label: Text(_onuLoading ? 'دا يقرأ…' : 'قراءة الجهاز'),
                style: FilledButton.styleFrom(backgroundColor: _blue),
              ),
            ),
          ]),
        )
      else ...[
        _card(
          child: Column(children: [
            Row(children: [
              if (o.model != null)
                Text(o.model!, style: TextStyle(color: _muted, fontSize: 12)),
              Spacer(),
              Text('OPTICAL RADAR',
                  style: TextStyle(
                      color: _muted,
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1)),
            ]),
            SizedBox(height: 6),
            OpticalRadar(
              rxDbm: o.rxDbm,
              spec: o.spec.optical,
              readingAt: _onuAt,
              refreshing: _onuLoading,
              onRefresh: _onuLoading ? null : _readOnu,
            ),
            SizedBox(height: 8),
            Row(children: [
              _onuTile('TX', o.txDbm == null ? '--' : '${o.txDbm!.toStringAsFixed(2)} dBm', _blue),
              SizedBox(width: 8),
              _onuTile('الهامش',
                  o.marginDb == null ? '--' : '${o.marginDb!.toStringAsFixed(1)} dB', _blue),
            ]),
            SizedBox(height: 4),
            Text(
                'فئة ${o.spec.cls} (حساسية ${o.spec.sensitivity.toStringAsFixed(0)} / تشبع ${o.spec.overload.toStringAsFixed(0)} dBm)${o.spec.confirmed ? '' : ' · غير مؤكدة'}',
                style: TextStyle(color: _muted, fontSize: 11)),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: _cycleOnuClass,
                child: Text('تغيير الفئة (B+ ← C+ ← تلقائي)',
                    style: TextStyle(fontSize: 11.5)),
              ),
            ),
          ]),
        ),
        SizedBox(height: 10),
        Row(children: [
          _onuTile('الحرارة', '${o.tempC ?? '--'}°C',
              (o.tempC ?? 0) > 70 ? _red : _green),
          SizedBox(width: 8),
          _onuTile(
              'الجهد',
              o.voltageMv == null
                  ? '--'
                  : '${(o.voltageMv! / 1000).toStringAsFixed(2)} V',
              _green),
          SizedBox(width: 8),
          _onuTile('Bias', '${o.biasMa ?? '--'} mA', _green),
        ]),
        SizedBox(height: 8),
        Row(children: [
          _onuTile(
              'PON',
              o.ponState == null
                  ? '--'
                  : (o.ponOnline ? 'متصل' : o.ponState!),
              o.ponOnline ? _green : _amber),
          SizedBox(width: 8),
          _onuTile('الذاكرة', o.mem ?? '--', _blue),
          SizedBox(width: 8),
          _onuTile('المعالج', o.cpu ?? '--', _blue),
        ]),
        if (o.uptimeSec != null)
          Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
                'مدة التشغيل: ${o.uptimeSec! ~/ 86400} يوم و${(o.uptimeSec! % 86400) ~/ 3600} ساعة',
                textAlign: TextAlign.center,
                style: TextStyle(color: _muted, fontSize: 11)),
          ),
      ],
    ]);
  }

  Widget _onuTile(String l, String v, Color c) => Expanded(
        child: _card(
          pad: EdgeInsets.symmetric(vertical: 10, horizontal: 8),
          child: Column(children: [
            Text(l, style: TextStyle(color: _muted, fontSize: 11)),
            SizedBox(height: 2),
            Text(v,
                style: TextStyle(
                    color: _ink, fontSize: 15, fontWeight: FontWeight.w900)),
            SizedBox(height: 3),
            Container(
                width: 18,
                height: 3,
                decoration: BoxDecoration(
                    color: c, borderRadius: BorderRadius.circular(2))),
          ]),
        ),
      );
}

const _speedTicks = <double>[0, 1, 5, 10, 25, 50, 100, 250, 500, 1000];
const _pingTicks = <double>[0, 10, 25, 50, 100, 200, 400];

/// يحوّل القيمة لموضع على القوس (المقاطع متساوية بين العلامات).
double _mapTick(double v, List<double> bp) {
  if (v <= 0) return 0;
  for (var i = 1; i < bp.length; i++) {
    if (v <= bp[i]) {
      return ((i - 1) + (v - bp[i - 1]) / (bp[i] - bp[i - 1])) /
          (bp.length - 1);
    }
  }
  return 1;
}

class _ArcPainter extends CustomPainter {
  final double f;
  final Color color;
  final List<double> ticks;
  final Color track;
  final Color labelColor;
  _ArcPainter(this.f, this.color, this.ticks, this.track, this.labelColor);

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = math.min(size.width, size.height) / 2 - 14;
    final rect = Rect.fromCircle(center: c, radius: r);
    // التدريج LTR: الصفر أسفل اليسار والقيمة تكبر مع عقارب الساعة عبر الأعلى إلى أسفل اليمين.
    const start = 3 * math.pi / 4;
    const sweep = 3 * math.pi / 2;
    canvas.drawArc(
        rect,
        start,
        sweep,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 16
          ..strokeCap = StrokeCap.round
          ..color = track);
    for (var i = 0; i < ticks.length; i++) {
      final a = start + sweep * i / (ticks.length - 1);
      final v = ticks[i];
      final label = v >= 1000 ? '1G' : v.toStringAsFixed(0);
      final tp = TextPainter(
        text: TextSpan(
            text: label,
            style: TextStyle(color: labelColor, fontSize: 11)),
        textDirection: TextDirection.ltr,
      )..layout();
      final rr = r - 24;
      tp.paint(
          canvas,
          Offset(c.dx + rr * math.cos(a) - tp.width / 2,
              c.dy + rr * math.sin(a) - tp.height / 2));
    }
    if (f > 0.005) {
      canvas.drawArc(
          rect,
          start,
          sweep * f,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 16
            ..strokeCap = StrokeCap.round
            ..shader = SweepGradient(
              startAngle: 3 * math.pi / 4,
              endAngle: 3 * math.pi / 4 + 3 * math.pi / 2,
              colors: [color, color.withOpacity(.35)],
            ).createShader(rect));
      final a = start + sweep * f;
      final p = Offset(c.dx + r * math.cos(a), c.dy + r * math.sin(a));
      canvas.drawCircle(p, 9, Paint()..color = Colors.white);
      canvas.drawCircle(
          p,
          9,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 4
            ..color = color);
    }
  }

  @override
  bool shouldRepaint(_ArcPainter o) =>
      o.f != f || o.color != color || o.ticks != ticks || o.track != track;
}

class _SparkPainter extends CustomPainter {
  final List<double> data;
  final Color color;
  _SparkPainter(this.data, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    if (data.length < 2) return;
    final maxV = data.reduce(math.max).clamp(1.0, double.infinity);
    final path = Path();
    for (var i = 0; i < data.length; i++) {
      final x = size.width * i / (data.length - 1);
      final y = size.height - (data[i] / maxV) * (size.height - 4) - 2;
      i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    final fill = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withOpacity(.35), color.withOpacity(0)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeJoin = StrokeJoin.round
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(_SparkPainter old) =>
      old.data.length != data.length || old.color != color;
}
