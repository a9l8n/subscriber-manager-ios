/// عمليات الدين الآمنة: لا تُنفَّذ نفس العملية مرتين، والمجموع يُحسب بعد الحفظ الفعلي
/// من مصدر البيانات المحلي (وليس من قيمة قديمة)، والرسالة تُبنى من نتيجتها فقط.
/// ملف Dart صرف (بلا Flutter) حتى يمكن اختباره.
library;

class DebtOpResult {
  final double previous; // الدين قبل العملية
  final double added; // المضاف (موجب = دين، سالب = تسديد)
  final double total; // الإجمالي بعد الحفظ، محسوباً من المصدر الحالي
  final bool applied; // false = العملية كانت مسجلة سابقاً (إعادة محاولة)
  const DebtOpResult(this.previous, this.added, this.total, this.applied);
}

/// فشل حفظ الدين بعد نجاح التفعيل. [opId] يُستعمل لإعادة محاولة الحفظ فقط.
class DebtSaveException implements Exception {
  final String opId;
  final Object cause;
  const DebtSaveException(this.opId, this.cause);
  @override
  String toString() => 'DebtSaveException($opId)';
}

class DebtOpRunner {
  /// سجل العمليات المنفَّذة: opId ← {previous, added}. يُحفظ مع بيانات التطبيق.
  final Map<String, Map<String, dynamic>> done;
  final int keep;
  DebtOpRunner(this.done, {this.keep = 300});

  bool has(String opId) => done.containsKey(opId);

  /// ينفّذ العملية مرة واحدة فقط لكل [opId].
  /// - أول مرة: يسجّل [previous] ثم يطبّق [apply] ثم يحفظ بـ[persist].
  /// - إعادة المحاولة: لا يطبّق مرة ثانية، لكنه يعيد الحفظ لضمان الاستمرارية.
  /// إذا فشل [persist] يُرمى [DebtSaveException] وتبقى العملية مسجلة (لا تتكرر).
  Future<DebtOpResult> run({
    required String opId,
    required double amount, // موجب = دين، سالب = تسديد
    required double Function() currentDebt,
    required void Function() apply,
    required Future<void> Function() persist,
  }) async {
    if (!amount.isFinite) throw ArgumentError.value(amount, 'amount');
    final rec = done[opId];
    if (rec != null) {
      try {
        await persist();
      } catch (e) {
        throw DebtSaveException(opId, e);
      }
      return DebtOpResult(
        (rec['previous'] as num).toDouble(),
        (rec['added'] as num).toDouble(),
        currentDebt(),
        false,
      );
    }
    final previous = currentDebt();
    apply();
    done[opId] = {
      'previous': previous,
      'added': amount,
      'at': DateTime.now().toIso8601String(),
    };
    while (done.length > keep) {
      done.remove(done.keys.first);
    }
    try {
      await persist();
    } catch (e) {
      throw DebtSaveException(opId, e);
    }
    return DebtOpResult(previous, amount, currentDebt(), true);
  }
}

/// تفعيل ثم تسجيل دين: التفعيل (الخصم من المحفظة) لا يُعاد أبداً إذا نجح،
/// وفشل حفظ الدين يمكن إعادة محاولته بنفس [opId] دون أي تفعيل أو خصم جديد.
class ActivationDebtFlow {
  final Set<String> activated;
  ActivationDebtFlow([Set<String>? activated]) : activated = activated ?? {};

  Future<DebtOpResult> run({
    required String opId,
    required Future<void> Function() activate,
    required Future<DebtOpResult> Function() recordDebt,
  }) async {
    if (!activated.contains(opId)) {
      await activate(); // أي استثناء هنا = لم يُفعَّل، ولا يُسجَّل شيء
      activated.add(opId);
    }
    return recordDebt();
  }
}
