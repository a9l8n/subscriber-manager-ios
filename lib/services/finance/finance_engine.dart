// المحرك المالي الموحّد: مصدر واحد لكل الإحصائيات (مقبوضات، دافعون، مصروفات، راجع، ربح...).
// منطق نقي (بلا Flutter/قاعدة بيانات): يقرأ transactions + ftthHistory ويُنتج حركات موحّدة
// بمعرّف فريد، دون احتساب العملية نفسها مرتين، ودون حذف أو تعديل أي حركة.
//
// تعريفات (موثّقة وتُعرض كما هي في التقرير):
//  • المقبوض الفعلي = تسديد (income) + تجديد نقدي (activation_paid).
//  • الدافعون = مشتركون مميّزون عندهم مقبوض بالفترة (لا علاقة له بالرصيد الحالي).
//  • التدفق النقدي يخصم مصاريف التشغيل وتعبئة البوابة من الأرصدة السائلة.
//  • صافي الربح المحاسبي (أساس الاستحقاق) = تجديدات نقدية + ديون مُنشأة (بعد استبعاد «تعديل الدين»)
//    − إعفاءات (بعد استبعاد التعديلات) + الراجع المستحق لهذا الشهر (rebateMonth، لفترة شهر كامل فقط) − مصاريف التشغيل − تكلفة استهلاك رصيد البوابة.
//    لا يتأثر بتسديد الديون السابقة إطلاقاً (تحصيل ذمم لا إيراد جديد).
//  • تسديد الدين السابق = المسدَّد حتى حدود رصيد المشترك قبل بداية الفترة؛ تصنيف معلوماتي للمقبوض.
//    مدفوعات غير قابلة للتصنيف (مشترك مجهول أو برصيدين متداخلين) تُعرض منفصلة ولا تُخمَّن.
//  • تفعيل بدين بلا «إضافة دين» مقترنة (1:1، نفس المشترك والمبلغ خلال 5 دقائق) لا يدخل الربح ويُعرض منفصلاً.
//  • الراجع المتوقع لا يدخل أي مقبوض: يُحسب خارج المحرك ويُعرض منفصلاً.
import 'finance_time.dart';
import 'smart_workflow.dart';
import 'trade_types.dart';

enum FinKind {
  payment,
  cashActivation,
  debtActivation,
  charge,
  waiver,
  expense,
  portalFunding,
  activationCost,
  rebate,

  /// تسديد دين من أرشيف دورة مغلقة: يُحدّث رصيد المشترك لكنه ليس من «مقبوضات» أي دورة،
  /// ويظهر منفصلاً في التدفق النقدي.
  archivedDebt,
  other
}

enum FinSource { local, portal }

FinKind finKindOf(Object? type) => switch ('$type') {
      'income' => FinKind.payment,
      'activation_paid' => FinKind.cashActivation,
      'activation_debt' => FinKind.debtActivation,
      'charge' => FinKind.charge,
      'waiver' => FinKind.waiver,
      'expense' => FinKind.expense,
      'portal_funding' || 'balance_purchase' || 'wallet_purchase' =>
        FinKind.portalFunding,
      'activation_cost' => FinKind.activationCost,
      'rebate' => FinKind.rebate,
      _ => FinKind.other,
    };

const portalFundingCategory = 'شراء الرصيد';

FinKind finKindForTransaction(Map transaction) {
  final kind = finKindOf(transaction['type']);
  if (kind == FinKind.expense &&
      '${transaction['category'] ?? ''}'.trim() == portalFundingCategory) {
    return FinKind.portalFunding;
  }
  return kind;
}

enum FinanceAccount {
  cash('نقد'),
  card('ماستر'),
  zainCash('زين كاش'),
  electronic('الرصيد الإلكتروني');

  const FinanceAccount(this.label);
  final String label;

  static FinanceAccount fromField(Object? value) => values.firstWhere(
        (account) => account.name == value,
        orElse: () => cash,
      );
}

String finKindLabel(FinKind k) => switch (k) {
      FinKind.payment => 'تسديد',
      FinKind.cashActivation => 'تجديد نقدي',
      FinKind.debtActivation => 'تفعيل بدين',
      FinKind.charge => 'إضافة دين',
      FinKind.waiver => 'إعفاء',
      FinKind.expense => 'مصروف',
      FinKind.portalFunding => 'تعبئة رصيد البوابة',
      FinKind.activationCost => 'تكلفة استهلاك البوابة',
      FinKind.rebate => 'راجع الشركة',
      FinKind.archivedDebt => 'تسديد دين مؤرشف',
      FinKind.other => 'غير معروف',
    };

const Set<FinKind> finCollectedKinds = {FinKind.payment, FinKind.cashActivation};

/// FNV-1a 32 بت: بصمة ثابتة عبر التشغيلات (لا تعتمد على hashCode).
int fnv1a(String s) {
  var h = 0x811c9dc5;
  for (final c in s.codeUnits) {
    h ^= c;
    h = (h * 0x01000193) & 0xFFFFFFFF;
  }
  return h;
}

double _n(Object? v) =>
    v is num ? v.toDouble() : double.tryParse('${v ?? ''}'.replaceAll(',', '')) ?? 0;

class FinTx {
  final String uid; // معرّف فريد ثابت للعملية داخل المحرك
  final FinSource source;
  final String rawId; // id الأصلي كما خُزّن (قد يكون فارغاً لحركة قديمة)
  final String subject; // مفتاح المشترك (رقم بوابة إن وُجد وإلا رقم عميل محلي)
  final String name;
  final FinKind kind;
  final double amount;
  final DateTime? wall; // ساعة بغداد
  final String note;
  final String rebateMonth;
  final String category;
  final Map<String, dynamic> raw;
  const FinTx({
    required this.uid,
    required this.source,
    required this.rawId,
    required this.subject,
    required this.name,
    required this.kind,
    required this.amount,
    required this.wall,
    required this.note,
    required this.rebateMonth,
    required this.category,
    required this.raw,
  });

  String? get month => wall == null ? null : BaghdadTime.monthKey(wall!);
  FinanceAccount get fundingAccount => FinanceAccount.fromField(raw['fundingAccount']);
  String get type => '${raw['type'] ?? ''}';
}

class FinIssue {
  final String code; // duplicate | conflict | orphan | unattributed | unknown_type | no_date | no_id | tombstoned
  final String uid;
  final String detail;
  const FinIssue(this.code, this.uid, this.detail);
  Map<String, dynamic> toJson() => {'code': code, 'uid': uid, 'detail': detail};
}

class FinSummary {
  final FinRange range;
  final double payments, cashActivations, expenses, rebateReceived;
  final Map<FinanceAccount, double> fundingByAccount;
  final double activationCosts;
  final double waived, newCharges, priorDebtCollected;
  final double adjustCharges, adjustWaivers, rebateAccrued;
  final double unpairedDebtActivation, unclassifiedPayments;
  final double archivedDebtCollected;
  final double workLiquidAdjustment, workCashAdjustment;

  /// صافي حركة صندوق التجارة (بيع/شراء/مرتجع/تحصيل) من حركات `trade_*`.
  /// منفصل عن إيرادات الاشتراكات ولا يدخل ربحها.
  final double tradeCashNet;

  /// الجزء المدفوع نقداً فقط من حركة التجارة: وحده يدخل الصندوق النقدي.
  final double tradeCashBoxNet;
  final int archivedDebtCount;
  /// تفاصيل تحصيل الديون السابقة (الحركة + الجزء المحتسب منها): مجموعها = previousDebtCollected.
  final List<({FinTx tx, double amount})> previousCollections;
  final int paymentsCount, cashActivationsCount, debtActivationsCount;
  final int expensesCount, payers, unclassifiedCount, unpairedCount;
  const FinSummary({
    required this.range,
    required this.payments,
    required this.cashActivations,
    required this.expenses,
    this.fundingByAccount = const {},
    this.activationCosts = 0,
    required this.rebateReceived,
    required this.waived,
    required this.newCharges,
    required this.priorDebtCollected,
    required this.adjustCharges,
    required this.adjustWaivers,
    required this.rebateAccrued,
    required this.unpairedDebtActivation,
    required this.unclassifiedPayments,
    this.archivedDebtCollected = 0,
    this.workLiquidAdjustment = 0,
    this.workCashAdjustment = 0,
    this.tradeCashNet = 0,
    this.tradeCashBoxNet = 0,
    this.archivedDebtCount = 0,
    this.previousCollections = const [],
    required this.paymentsCount,
    required this.cashActivationsCount,
    required this.debtActivationsCount,
    required this.expensesCount,
    required this.payers,
    required this.unclassifiedCount,
    required this.unpairedCount,
  });

  double get collected => payments + cashActivations;

  double fundingFrom(FinanceAccount account) => fundingByAccount[account] ?? 0;

  double get portalFunding => fundingByAccount.values.fold(0.0, (a, b) => a + b);

  /// الأرصدة السائلة: النقد والماستر وزين كاش. رصيد البوابة أصل مدفوع مقدماً.
  double get netCashFlow =>
      collected + archivedDebtCollected + rebateReceived - expenses - portalFunding + workLiquidAdjustment + tradeCashNet;

  /// تحصيل الديون السابقة (دورات سابقة + أرشيف الدورات المقفولة): يزيد الصندوق
  /// ويخفض الدين القديم، ولا يُعدّ إيراد اشتراكات الدورة ولا ربحاً جديداً.
  double get previousDebtCollected => priorDebtCollected + archivedDebtCollected;

  /// مقبوضات اشتراكات الدورة الحالية فقط (بدون تحصيل الديون السابقة).
  double get cycleSubscriptionReceipts => collected - priorDebtCollected;

  /// صافي تدفق اشتراكات الدورة: لا يتأثر بتحصيل الديون السابقة ولا بالتفعيل بالدين
  /// ولا بالتجارة.
  double get subscriptionNetFlow =>
      cycleSubscriptionReceipts + rebateReceived - expenses - portalFunding + workLiquidAdjustment;

  /// تُخصم من الصندوق النقدي التعبئة المموّلة منه فقط.
  double get cashBoxFlow =>
      collected + archivedDebtCollected + rebateReceived - expenses -
      fundingFrom(FinanceAccount.cash) + workCashAdjustment + tradeCashBoxNet;

  /// الإيراد المحاسبي للفترة (استحقاق).
  double get accrualRevenue =>
      cashActivations +
      (newCharges - adjustCharges) -
      (waived - adjustWaivers) +
      rebateAccrued;

  /// صافي الربح المحاسبي. لا يشمل تفعيلات بدين غير مقترنة (انظر unpairedDebtActivation).
  double get recognizedCosts => expenses + activationCosts;
  double get netProfitAccrual => accrualRevenue - recognizedCosts;

  /// المقبوض الذي صُنِّف: سابق + حالي، وما لم يُصنَّف (unclassifiedPayments).
  double get collectedOnCurrent => payments - priorDebtCollected - unclassifiedPayments;
}

/// أرصدة افتتاحية لحساب «تسديد الدين السابق» (اختياري).
class FinOpening {
  final double base; // الرصيد الذي يسبق حركات السجل (افتتاحي + تسوية، أو قاعدة البوابة)
  final int cutoff; // حركات معرّفها ≤ cutoff مدمجة أصلاً في base (0 = لا قصّ)
  const FinOpening(this.base, [this.cutoff = 0]);
}

class FinanceEngine {
  final List<FinTx> txs; // المحتسبة فقط (بلا مكرر/يتيم/محذوف)
  final List<FinTx> excluded;
  final List<FinIssue> issues;
  final int localCount, portalCount;
  final Map<String, FinOpening> opening;
  final Set<String> ambiguous; // مشتركون برصيد بمخزنين معاً: لا يُصنَّف تسديدهم
  final Set<String> unpairedActs; // uid تفعيلات بدين بلا إضافة دين مقترنة
  final Map<String, FinSummary> _cache = {};
  Map<String, List<FinTx>>? _bySubject;

  FinanceEngine._(this.txs, this.excluded, this.issues, this.localCount,
      this.portalCount, this.opening, this.ambiguous, this.unpairedActs);

  static const adjustmentNote = 'تعديل الدين';

  /// تعديل دين يدوي (من setDebt) لا يُعدّ إيراداً ولا إعفاءً محاسبياً.
  static bool isAdjustment(FinTx t) =>
      (t.kind == FinKind.charge || t.kind == FinKind.waiver) &&
      t.note.contains(adjustmentNote);

  static bool _sameContent(FinTx a, FinTx b) =>
      a.kind == b.kind &&
      a.raw['workKind'] == b.raw['workKind'] &&
      a.raw['workRef'] == b.raw['workRef'] &&
      a.raw['workMonth'] == b.raw['workMonth'] &&
      a.raw['salePrice'] == b.raw['salePrice'] &&
      a.raw['capitalPart'] == b.raw['capitalPart'] &&
      a.raw['workExpenseCategory'] == b.raw['workExpenseCategory'] &&
      a.raw['workSubscriber'] == b.raw['workSubscriber'] &&
      a.raw['itemName'] == b.raw['itemName'] &&
      (a.kind != FinKind.portalFunding || a.fundingAccount == b.fundingAccount) &&
      (workflowKind(a.raw) == null ||
          a.raw['fundingAccount'] == b.raw['fundingAccount']) &&
      (a.amount - b.amount).abs() < 0.000001 &&
      a.subject == b.subject &&
      ((a.wall == null && b.wall == null) ||
          (a.wall != null && b.wall != null && a.wall!.isAtSameMomentAs(b.wall!)));

  static const _dateKeys = ['createdAt', 'timestamp', 'operationDate', 'date', 'time'];

  static DateTime? _wallOf(Map t) {
    for (final k in _dateKeys) {
      final w = BaghdadTime.parse(t[k]);
      if (w != null) return w;
    }
    return null;
  }

  /// [customerToSubject]: رقم العميل المحلي → مفتاح المشترك الموحّد.
  /// [names]: مفتاح المشترك → الاسم. [tombstones]: معرّفات عمليات محذوفة معتمدة.
  factory FinanceEngine.build({
    required Iterable<Map> transactions,
    required Iterable<Map> history,
    Map<String, String> customerToSubject = const {},
    Map<String, String> names = const {},
    Set<String> tombstones = const {},
    Map<String, FinOpening> opening = const {},
    Set<String> ambiguous = const {},
  }) {
    final counted = <FinTx>[];
    final excluded = <FinTx>[];
    final issues = <FinIssue>[];
    final byKey = <String, FinTx>{};
    final noIdSeen = <String, int>{};
    var localCount = 0, portalCount = 0;
    final reversals = {
      for (final entry in transactions)
        if (workflowKind(entry) == WorkKind.reversal &&
            !tombstones.contains(entry['id']) && !tombstones.contains(entry['opId']))
          entry['workRef'],
    };

    void take(Map t, FinSource src) {
      if (src == FinSource.local) {
        localCount++;
      } else {
        portalCount++;
      }
      final rawId = '${t['id'] ?? ''}'.trim();
      final opId = '${t['opId'] ?? ''}'.trim();
      var kind = finKindForTransaction(t);
      if (kind == FinKind.payment && '${t['archiveCycleId'] ?? ''}'.trim().isNotEmpty) {
        kind = FinKind.archivedDebt;
      }
      final cid = src == FinSource.local
          ? '${t['customerId'] ?? ''}'.trim()
          : '${t['subId'] ?? ''}'.trim();
      final subject = src == FinSource.local ? (customerToSubject[cid] ?? cid) : cid;
      final wall = _wallOf(t);
      final amount = _n(t['amount'] ?? t['value'] ?? t['total']);
      final name = '${t['customerName'] ?? names[subject] ?? ''}'.trim();
      String uid;
      if (opId.isNotEmpty) {
        uid = opId;
      } else if (rawId.isNotEmpty) {
        uid = 'id:$rawId';
      } else {
        final sig =
            '${src.name}|${t['type']}|$amount|${t['createdAt'] ?? t['date'] ?? ''}|$subject|${t['description'] ?? ''}';
        final n = (noIdSeen[sig] ?? 0) + 1;
        noIdSeen[sig] = n;
        uid = 'noid:${fnv1a(sig).toRadixString(36)}#$n';
      }
      final f = FinTx(
        uid: uid,
        source: src,
        rawId: rawId,
        subject: subject,
        name: name,
        kind: kind,
        amount: amount,
        wall: wall,
        note: '${t['description'] ?? t['note'] ?? ''}',
        rebateMonth: '${t['rebateMonth'] ?? ''}',
        category: '${t['category'] ?? ''}',
        raw: t is Map<String, dynamic> ? t : Map<String, dynamic>.from(t),
      );

      if (!amount.isFinite) {
        excluded.add(f);
        issues.add(FinIssue('invalid_amount', uid, 'مبلغ غير صالح'));
        return;
      }
      if (tombstones.contains(uid) ||
          (rawId.isNotEmpty && tombstones.contains(rawId)) ||
          (opId.isNotEmpty && tombstones.contains(opId))) {
        excluded.add(f);
        issues.add(FinIssue('tombstoned', uid, 'حركة محذوفة معتمدة لم تُحتسب'));
        return;
      }
      if (src == FinSource.portal && subject.startsWith('local:')) {
        excluded.add(f);
        issues.add(FinIssue('orphan', uid,
            'حركة بمخزن البوابة بمعرّف عميل محلي (خلل قديم): لا تُحتسب ولا تُحذف'));
        return;
      }
      if (rawId.isEmpty && opId.isEmpty) {
        issues.add(FinIssue('no_id', uid, 'حركة بلا معرّف: تُحتسب ولا يمكن إثبات تكرارها'));
      }
      if (kind == FinKind.other &&
          workflowKind(t) == null &&
          !TradeLedgerTypes.isTrade(t['type'])) {
        issues.add(FinIssue('unknown_type', uid, 'نوع غير معروف "${t['type']}" لا يدخل أي مجموع'));
      }
      if (wall == null) {
        issues.add(FinIssue('no_date', uid, 'بلا تاريخ صالح: لا تدخل مجموع أي فترة'));
      }
      final needsSubject = kind == FinKind.payment ||
          kind == FinKind.archivedDebt ||
          kind == FinKind.cashActivation ||
          kind == FinKind.debtActivation ||
          kind == FinKind.charge ||
          kind == FinKind.waiver;
      if (needsSubject && subject.isEmpty) {
        issues.add(FinIssue('unattributed', uid, 'لا يمكن تحديد المشترك صاحب الحركة'));
      }

      final key = opId.isNotEmpty ? opId : (rawId.isNotEmpty ? 'id:$rawId' : '');
      if (key.isNotEmpty) {
        final prev = byKey[key];
        if (prev != null) {
          if (_sameContent(prev, f)) {
            excluded.add(f);
            issues.add(FinIssue('duplicate', uid,
                'نفس المعرّف والنوع والمبلغ والمشترك والوقت (${prev.source.name}/${f.source.name}): تُحتسب مرة واحدة'));
            return;
          }
          issues.add(FinIssue('conflict', uid,
              'نفس المعرّف لكن محتوى مختلف (${prev.kind.name} ${prev.amount} ≠ ${f.kind.name} ${f.amount}): الاثنتان محتسبتان للمراجعة'));
        } else {
          byKey[key] = f;
        }
      }
      if (workflowKind(t) != null && reversals.contains(t['id'])) {
        excluded.add(f);
      } else {
        counted.add(f);
      }
    }

    for (final t in transactions) {
      take(t, FinSource.local);
    }
    for (final h in history) {
      take(h, FinSource.portal);
    }
    // مطابقة 1:1: كل تفعيل بدين يستهلك إضافة دين واحدة (نفس المشترك والمبلغ ≤ 5 دقائق).
    final unpaired = <String>{};
    final chargesBySubject = <String, List<FinTx>>{};
    for (final t in counted) {
      if (t.kind == FinKind.charge && t.subject.isNotEmpty && t.wall != null) {
        chargesBySubject.putIfAbsent(t.subject, () => []).add(t);
      }
    }
    final used = <String>{};
    final acts = _stableSort(
      [
        for (final t in counted)
          if (t.kind == FinKind.debtActivation && t.amount > 0) t
      ],
      (a, b) => compareWallAsc(a.wall, b.wall),
    );
    for (final a in acts) {
      FinTx? best;
      Duration? bestGap;
      if (a.subject.isNotEmpty && a.wall != null) {
        for (final c in chargesBySubject[a.subject] ?? const <FinTx>[]) {
          if (used.contains(c.uid) || (c.amount - a.amount).abs() > 0.0001) continue;
          final gap = c.wall!.difference(a.wall!).abs();
          if (gap <= const Duration(minutes: 5) && (bestGap == null || gap < bestGap)) {
            best = c;
            bestGap = gap;
          }
        }
      }
      if (best != null) {
        used.add(best.uid);
      } else {
        unpaired.add(a.uid);
        issues.add(FinIssue('unpaired_debt_activation', a.uid,
            'تفعيل بدين ${a.amount} بلا إضافة دين مقترنة: لا يدخل الربح ويحتاج مراجعة'));
      }
    }
    return FinanceEngine._(counted, excluded, issues, localCount, portalCount,
        opening, ambiguous, unpaired);
  }

  Map<String, List<FinTx>> get _subjects {
    final m = _bySubject;
    if (m != null) return m;
    final out = <String, List<FinTx>>{};
    for (final t in txs) {
      if (t.subject.isEmpty) continue;
      out.putIfAbsent(t.subject, () => []).add(t);
    }
    return _bySubject = out;
  }

  /// حركات ضمن فترة/أنواع/مشترك، الأحدث أولاً. تُستعمل لعرض ما يكوّن أي مبلغ.
  List<FinTx> query({FinRange? range, Set<FinKind>? kinds, String? subject}) {
    final src = subject == null ? txs : (_subjects[subject] ?? const <FinTx>[]);
    final out = [
      for (final t in src)
        if ((kinds == null || kinds.contains(t.kind)) &&
            (range == null || (t.wall != null && range.contains(t.wall!))))
          t
    ];
    out.sort((a, b) {
      final x = a.wall, y = b.wall;
      if (x == null && y == null) return 0;
      if (x == null) return 1;
      if (y == null) return -1;
      return y.compareTo(x);
    });
    return out;
  }

  double _balanceBefore(String subject, DateTime from) {
    final o = opening[subject];
    var bal = o?.base ?? 0;
    final cut = o?.cutoff ?? 0;
    for (final t in _subjects[subject] ?? const <FinTx>[]) {
      if (t.wall == null || !t.wall!.isBefore(from)) continue;
      if (cut > 0 && (int.tryParse(t.rawId) ?? 0) <= cut) continue;
      switch (t.kind) {
        case FinKind.charge:
          bal += t.amount;
        case FinKind.payment || FinKind.waiver || FinKind.archivedDebt:
          bal -= t.amount;
        default:
          break;
      }
    }
    return bal;
  }

  FinSummary summarize(FinRange r) {
    final hit = _cache[r.key];
    if (hit != null) return hit;
    var payments = 0.0, act = 0.0, exp = 0.0, reb = 0.0, wv = 0.0, ch = 0.0;
    var adjCh = 0.0, adjWv = 0.0, unpairedAmt = 0.0, unclAmt = 0.0;
    var pc = 0, ac = 0, dc = 0, ec = 0, unclN = 0, unpN = 0, arcN = 0;
    var arcAmt = 0.0, prior = 0.0;
    final funding = <FinanceAccount, double>{};
    var activationCosts = 0.0;
    var workLiquidAdjustment = 0.0, workCashAdjustment = 0.0;
    var tradeCashNet = 0.0;
    var tradeCashBoxNet = 0.0;
    final payers = <String>{};
    final reductions = <FinTx>[];
    final prevList = <({FinTx tx, double amount})>[];
    for (final t in txs) {
      final w = t.wall;
      if (w == null || !r.contains(w)) continue;
      if (workflowKind(t.raw) != null) {
        final (cash, electronic, _) = SmartWorkflow.effect(t.raw);
        final oldLiquid = switch (t.kind) {
          FinKind.rebate => t.amount,
          FinKind.expense || FinKind.portalFunding => -t.amount,
          _ => 0.0,
        };
        final oldCash = t.kind == FinKind.portalFunding &&
                t.fundingAccount != FinanceAccount.cash
            ? 0.0 : oldLiquid;
        workLiquidAdjustment += cash + electronic - oldLiquid;
        workCashAdjustment += cash - oldCash;
      }
      switch (t.kind) {
        case FinKind.payment:
          payments += t.amount;
          pc++;
          payers.add(t.subject.isEmpty ? 'tx:${t.uid}' : t.subject);
          if (t.raw['priorDebtPayment'] == true) {
            prior += t.amount;
            prevList.add((tx: t, amount: t.amount));
            if (t.subject.isNotEmpty) reductions.add(t);
          } else if (t.subject.isEmpty || ambiguous.contains(t.subject)) {
            unclAmt += t.amount;
            unclN++;
          } else {
            reductions.add(t);
          }
        case FinKind.archivedDebt:
          arcAmt += t.amount;
          arcN++;
          prevList.add((tx: t, amount: t.amount));
          if (t.subject.isNotEmpty) reductions.add(t);
        case FinKind.cashActivation:
          act += t.amount;
          ac++;
          payers.add(t.subject.isEmpty ? 'tx:${t.uid}' : t.subject);
        case FinKind.debtActivation:
          dc++;
          if (unpairedActs.contains(t.uid)) {
            unpairedAmt += t.amount;
            unpN++;
          }
        case FinKind.charge:
          ch += t.amount;
          if (isAdjustment(t)) adjCh += t.amount;
        case FinKind.waiver:
          wv += t.amount;
          if (t.subject.isNotEmpty) reductions.add(t);
          if (isAdjustment(t)) adjWv += t.amount;
        case FinKind.expense:
          exp += t.amount;
          ec++;
        case FinKind.portalFunding:
          funding.update(t.fundingAccount, (amount) => amount + t.amount,
              ifAbsent: () => t.amount);
        case FinKind.activationCost:
          activationCosts += t.amount;
        case FinKind.rebate:
          reb += t.amount;
        case FinKind.other:
          final signed = TradeLedgerTypes.inflows.contains(t.type)
              ? t.amount
              : TradeLedgerTypes.outflows.contains(t.type)
                  ? -t.amount
                  : 0.0;
          tradeCashNet += signed;
          if (t.fundingAccount == FinanceAccount.cash) tradeCashBoxNet += signed;
      }
    }
    final priorLeft = <String, double>{};
    final sortedReductions = _stableSort(reductions, (a, b) {
      final dates = compareWallAsc(a.wall, b.wall);
      if (dates != 0) return dates;
      // With indistinguishable timestamps, honor explicit archived allocations first.
      return (a.kind == FinKind.payment ? 1 : 0)
          .compareTo(b.kind == FinKind.payment ? 1 : 0);
    });
    reductions
      ..clear()
      ..addAll(sortedReductions);
    for (final tx in reductions) {
      final left = priorLeft.putIfAbsent(tx.subject, () {
        final balance = _balanceBefore(tx.subject, r.from);
        return balance > 0 ? balance : 0;
      });
      final used = tx.amount < left ? tx.amount : left;
      priorLeft[tx.subject] = left - used;
      if (tx.kind == FinKind.payment && tx.raw['priorDebtPayment'] != true) {
        prior += used;
        if (used > 0) prevList.add((tx: tx, amount: used));
      }
    }
    // الراجع المستحق: لفترة شهر تقويمي كامل فقط (لا يمكن نسبته ليوم/أسبوع).
    var accrued = 0.0;
    if (r.from.day == 1 &&
        r.from.hour == 0 &&
        r.to == DateTime.utc(r.from.year, r.from.month + 1, 1)) {
      accrued = rebateForMonth(BaghdadTime.monthKey(r.from));
    }
    return _cache[r.key] = FinSummary(
      range: r,
      adjustCharges: adjCh,
      adjustWaivers: adjWv,
      rebateAccrued: accrued,
      unpairedDebtActivation: unpairedAmt,
      unclassifiedPayments: unclAmt,
      unclassifiedCount: unclN,
      archivedDebtCollected: arcAmt,
      workLiquidAdjustment: workLiquidAdjustment,
      workCashAdjustment: workCashAdjustment,
      tradeCashNet: tradeCashNet,
      tradeCashBoxNet: tradeCashBoxNet,
      archivedDebtCount: arcN,
      previousCollections: List.unmodifiable(prevList),
      unpairedCount: unpN,
      payments: payments,
      cashActivations: act,
      expenses: exp,
      fundingByAccount: Map.unmodifiable(funding),
      activationCosts: activationCosts,
      rebateReceived: reb,
      waived: wv,
      newCharges: ch,
      priorDebtCollected: prior,
      paymentsCount: pc,
      cashActivationsCount: ac,
      debtActivationsCount: dc,
      expensesCount: ec,
      payers: payers.length,
    );
  }

  /// الراجع المسجَّل عن شهر محاسبي معيّن (حقل rebateMonth)، بغض النظر عن تاريخ التسجيل.
  double rebateForMonth(String month) {
    var s = 0.0;
    for (final t in txs) {
      if (t.kind == FinKind.rebate && t.rebateMonth == month) s += t.amount;
    }
    return s;
  }

  /// يوم → مجموع المقبوض (لمخطط الأيام) بتوقيت بغداد.
  List<double> collectedByDay(int days, [DateTime? now]) {
    final today = BaghdadTime.startOfDay(BaghdadTime.nowWall(now));
    final out = List<double>.filled(days, 0);
    for (final t in txs) {
      final w = t.wall;
      if (w == null || !finCollectedKinds.contains(t.kind)) continue;
      final diff = today.difference(BaghdadTime.startOfDay(w)).inDays;
      if (diff >= 0 && diff < days) out[days - 1 - diff] += t.amount;
    }
    return out;
  }

  /// تقرير المطابقة (جزء المحرك). يُكمله AppState بالديون والراجع المتوقع.
  Map<String, dynamic> reconciliation({Map<String, dynamic> extra = const {}}) {
    double sum(FinKind k) =>
        txs.where((t) => t.kind == k).fold<double>(0, (a, t) => a + t.amount);
    Iterable<Map<String, dynamic>> pick(String code) =>
        issues.where((i) => i.code == code).map((i) => i.toJson());
    final unpaired = [
      for (final i in issues)
        if (i.code == 'unpaired_debt_activation') i.toJson()
    ];
    final adjustments = txs.where(isAdjustment).length;
    return {
      'unpairedDebtActivations': unpaired,
      'debtAdjustmentsDetected': adjustments,
      'ambiguousSubjects': ambiguous.toList(),
      'localCount': localCount,
      'portalCount': portalCount,
      'countedCount': txs.length,
      'excludedCount': excluded.length,
      'totals': {
        'payments': sum(FinKind.payment),
        'cashActivations': sum(FinKind.cashActivation),
        'archivedDebtPayments': sum(FinKind.archivedDebt),
        'expenses': sum(FinKind.expense),
        'portalFunding': sum(FinKind.portalFunding),
        'activationCosts': sum(FinKind.activationCost),
        'rebateReceived': sum(FinKind.rebate),
        'charges': sum(FinKind.charge),
        'waivers': sum(FinKind.waiver),
        'debtActivationsRecorded': sum(FinKind.debtActivation),
      },
      'duplicates': pick('duplicate').toList(),
      'conflicts': pick('conflict').toList(),
      'unattributed': pick('unattributed').toList(),
      'orphans': pick('orphan').toList(),
      'noDate': pick('no_date').toList(),
      'noId': pick('no_id').length,
      'unknownType': pick('unknown_type').toList(),
      'tombstoned': pick('tombstoned').toList(),
      ...extra,
    };
  }
}

/// ترتيب كلي متسق ومتعدٍّ للتواريخ: الأقدم أولاً، والمجهول (null) آخراً.
/// لا يعيد أبداً نتيجة غير متسقة (كان `x == null ? 1 : -1` يخالف التعدّي
/// عندما يكون الطرفان null فيسبب Stack Overflow في الفرز السريع).
int compareWallAsc(DateTime? a, DateTime? b) {
  if (identical(a, b)) return 0;
  if (a == null && b == null) return 0;
  if (a == null) return 1;
  if (b == null) return -1;
  return a.compareTo(b);
}

/// فرز مستقر: عند تساوي [compare] يُحتفظ بترتيب المصدر التاريخي.
List<T> _stableSort<T>(List<T> items, int Function(T a, T b) compare) {
  final indexed = [for (var i = 0; i < items.length; i++) (i, items[i])];
  indexed.sort((a, b) {
    final result = compare(a.$2, b.$2);
    return result != 0 ? result : a.$1.compareTo(b.$1);
  });
  return [for (final entry in indexed) entry.$2];
}
