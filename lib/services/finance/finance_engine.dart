// المحرك المالي الموحّد: مصدر واحد لكل الإحصائيات (مقبوضات، دافعون، مصروفات، راجع، ربح...).
// منطق نقي (بلا Flutter/قاعدة بيانات): يقرأ transactions + ftthHistory ويُنتج حركات موحّدة
// بمعرّف فريد، دون احتساب العملية نفسها مرتين، ودون حذف أو تعديل أي حركة.
//
// تعريفات (موثّقة وتُعرض كما هي في التقرير):
//  • المقبوض الفعلي = تسديد (income) + تجديد نقدي (activation_paid).
//  • الدافعون = مشتركون مميّزون عندهم مقبوض بالفترة (لا علاقة له بالرصيد الحالي).
//  • صافي التدفق النقدي = المقبوض + الراجع المستلم فعلاً − المصروفات.
//  • صافي الربح = (المقبوض − تسديد الديون السابقة) + الراجع المستلم − المصروفات.
//    تسديد الدين السابق = المسدَّد حتى حدود رصيد المشترك قبل بداية الفترة؛ يُعرض منفصلاً ولا يُعدّ ربحاً جديداً.
//  • الراجع المتوقع لا يدخل أي مقبوض: يُحسب خارج المحرك ويُعرض منفصلاً.
import 'finance_time.dart';

enum FinKind {
  payment,
  cashActivation,
  debtActivation,
  charge,
  waiver,
  expense,
  rebate,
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
      'rebate' => FinKind.rebate,
      _ => FinKind.other,
    };

String finKindLabel(FinKind k) => switch (k) {
      FinKind.payment => 'تسديد',
      FinKind.cashActivation => 'تجديد نقدي',
      FinKind.debtActivation => 'تفعيل بدين',
      FinKind.charge => 'إضافة دين',
      FinKind.waiver => 'إعفاء',
      FinKind.expense => 'مصروف',
      FinKind.rebate => 'راجع الشركة',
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
  final double waived, newCharges, priorDebtCollected;
  final int paymentsCount, cashActivationsCount, debtActivationsCount;
  final int expensesCount, payers;
  const FinSummary({
    required this.range,
    required this.payments,
    required this.cashActivations,
    required this.expenses,
    required this.rebateReceived,
    required this.waived,
    required this.newCharges,
    required this.priorDebtCollected,
    required this.paymentsCount,
    required this.cashActivationsCount,
    required this.debtActivationsCount,
    required this.expensesCount,
    required this.payers,
  });

  double get collected => payments + cashActivations;
  double get netCashFlow => collected + rebateReceived - expenses;
  double get netProfit => (collected - priorDebtCollected) + rebateReceived - expenses;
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
  final Map<String, FinSummary> _cache = {};
  Map<String, List<FinTx>>? _bySubject;

  FinanceEngine._(this.txs, this.excluded, this.issues, this.localCount,
      this.portalCount, this.opening);

  static bool _sameContent(FinTx a, FinTx b) =>
      a.kind == b.kind &&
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
  }) {
    final counted = <FinTx>[];
    final excluded = <FinTx>[];
    final issues = <FinIssue>[];
    final byKey = <String, FinTx>{};
    final noIdSeen = <String, int>{};
    var localCount = 0, portalCount = 0;

    void take(Map t, FinSource src) {
      if (src == FinSource.local) {
        localCount++;
      } else {
        portalCount++;
      }
      final rawId = '${t['id'] ?? ''}'.trim();
      final opId = '${t['opId'] ?? ''}'.trim();
      final kind = finKindOf(t['type']);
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
      if (kind == FinKind.other) {
        issues.add(FinIssue('unknown_type', uid, 'نوع غير معروف "${t['type']}" لا يدخل أي مجموع'));
      }
      if (wall == null) {
        issues.add(FinIssue('no_date', uid, 'بلا تاريخ صالح: لا تدخل مجموع أي فترة'));
      }
      final needsSubject = kind == FinKind.payment ||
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
      counted.add(f);
    }

    for (final t in transactions) {
      take(t, FinSource.local);
    }
    for (final h in history) {
      take(h, FinSource.portal);
    }
    return FinanceEngine._(
        counted, excluded, issues, localCount, portalCount, opening);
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
        case FinKind.payment || FinKind.waiver:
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
    var pc = 0, ac = 0, dc = 0, ec = 0;
    final payers = <String>{};
    final paidBySubject = <String, double>{};
    for (final t in txs) {
      final w = t.wall;
      if (w == null || !r.contains(w)) continue;
      switch (t.kind) {
        case FinKind.payment:
          payments += t.amount;
          pc++;
          payers.add(t.subject.isEmpty ? 'tx:${t.uid}' : t.subject);
          if (t.subject.isNotEmpty) {
            paidBySubject[t.subject] = (paidBySubject[t.subject] ?? 0) + t.amount;
          }
        case FinKind.cashActivation:
          act += t.amount;
          ac++;
          payers.add(t.subject.isEmpty ? 'tx:${t.uid}' : t.subject);
        case FinKind.debtActivation:
          dc++;
        case FinKind.charge:
          ch += t.amount;
        case FinKind.waiver:
          wv += t.amount;
        case FinKind.expense:
          exp += t.amount;
          ec++;
        case FinKind.rebate:
          reb += t.amount;
        case FinKind.other:
          break;
      }
    }
    var prior = 0.0;
    paidBySubject.forEach((s, paid) {
      final bal = _balanceBefore(s, r.from);
      if (bal > 0) prior += paid < bal ? paid : bal;
    });
    return _cache[r.key] = FinSummary(
      range: r,
      payments: payments,
      cashActivations: act,
      expenses: exp,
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
    // تفعيل بدين بلا «إضافة دين» مقترنة (نفس المشترك والمبلغ خلال 5 دقائق): قد يعني دين لم يُسجَّل.
    final unpaired = <Map<String, dynamic>>[];
    for (final d in txs) {
      if (d.kind != FinKind.debtActivation || d.wall == null) continue;
      if (d.subject.isEmpty || d.amount <= 0) continue;
      final hit = (_subjects[d.subject] ?? const <FinTx>[]).any((c) =>
          c.kind == FinKind.charge &&
          c.wall != null &&
          (c.amount - d.amount).abs() < 0.0001 &&
          c.wall!.difference(d.wall!).abs() <= const Duration(minutes: 5));
      if (!hit && unpaired.length < 200) {
        unpaired.add({'uid': d.uid, 'subject': d.subject, 'amount': d.amount});
      }
    }
    return {
      'unpairedDebtActivations': unpaired,
      'localCount': localCount,
      'portalCount': portalCount,
      'countedCount': txs.length,
      'excludedCount': excluded.length,
      'totals': {
        'payments': sum(FinKind.payment),
        'cashActivations': sum(FinKind.cashActivation),
        'expenses': sum(FinKind.expense),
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
