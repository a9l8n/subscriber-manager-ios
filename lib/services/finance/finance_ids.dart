import 'dart:math' as math;

/// معرّف مالي فريد وثابت لكل عملية جديدة: op_<وقت>_<تسلسل>_<عشوائي>.
/// التسلسل داخل العملية الواحدة يضمن عدم التصادم حتى لو تساوى الميكروثانية.
class FinanceIds {
  static int _seq = 0;
  static final math.Random _rnd = math.Random();

  static String next([DateTime? now]) {
    final t = (now ?? DateTime.now()).microsecondsSinceEpoch;
    _seq = (_seq + 1) % 1000000;
    return 'op_${t.toRadixString(36)}_${_seq.toRadixString(36)}_${_rnd.nextInt(1 << 24).toRadixString(36)}';
  }
}
