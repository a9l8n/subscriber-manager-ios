// منطق تحديث البوابة بلا اعتماد على Flutter أو قاعدة البيانات (قابل للاختبار بساعة افتراضية):
//  • طلب واحد جارٍ في كل وقت، والطلبات الصامتة المتزامنة تُدمج فيه.
//  • طلب المستخدم أثناء تحديث جارٍ يُجدول له تحديث واحد بعد الجاري (فلا يرى بيانات أقدم).
//  • «جيل» (epoch): تسجيل الخروج/تبديل الحساب يبطل أي رد قديم فلا يُكتب فوق البيانات الحديثة.
import 'dart:async';

class RefreshGate {
  int _epoch = 0;
  Future<void>? _flight;
  Future<void>? _queued;

  int get epoch => _epoch;
  bool get inFlight => _flight != null;

  /// هل الرد الذي بدأ بجيل [token] قديم؟
  bool isStale(int token) => token != _epoch;

  /// يبطل كل الردود الجارية (تسجيل خروج / تبديل حساب).
  void invalidate() => _epoch++;

  Future<void> run(Future<void> Function(bool silent) impl,
      {bool silent = false}) {
    final running = _flight;
    if (running == null) {
      _flight = impl(silent).whenComplete(() => _flight = null);
      return _flight!;
    }
    // طلب صامت أثناء تحديث جارٍ: يكفيه الجاري.
    if (silent) return running;
    // طلب المستخدم: تحديث واحد بعد الجاري، وكل الطلبات المتأخرة تشترك فيه.
    return _queued ??= running.then((_) {
      _queued = null;
      return run(impl);
    }, onError: (Object error, StackTrace stack) {
      _queued = null;
      return run(impl);
    });
  }
}

/// نتيجة تصنيف فشل التحديث.
class RefreshFailure {
  /// رسالة تظهر للمستخدم (null = فشل صامت بلا رسالة)
  final String? error;
  const RefreshFailure(this.error);
}

const refreshExpiredSessionMsg = 'انتهت جلسة الدخول؛ أعد ربط حساب الوكيل';
const refreshGenericFailMsg = 'ما نجح تحديث البيانات من البوابة، تحقق من الاتصال';

/// خطأ بوابة: الصامت لا يُظهر رسالة إلا عند انتهاء الجلسة (401). غير الصامت يُظهر دائماً.
/// خطأ آخر (شبكة/غير متوقع): الصامت بلا رسالة.
RefreshFailure classifyRefreshFailure(
    {required bool isApi, int? status, required bool silent}) {
  if (isApi) {
    if (!silent || status == 401) {
      return RefreshFailure(
          status == 401 ? refreshExpiredSessionMsg : refreshGenericFailMsg);
    }
    return const RefreshFailure(null);
  }
  return RefreshFailure(silent ? null : refreshGenericFailMsg);
}

/// تأخير تنفيذ (debounce): آخر استدعاء فقط ينفَّذ بعد المدة.
class Debouncer {
  final Duration delay;
  Timer? _t;
  Debouncer(this.delay);
  bool get pending => _t?.isActive ?? false;
  void run(void Function() action) {
    _t?.cancel();
    _t = Timer(delay, action);
  }

  void cancel() => _t?.cancel();
}
