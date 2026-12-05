import 'finance_time.dart';
import 'finance_values.dart';

enum WorkExpenseCategory {
  generator('المولدة'),
  maintenance('الصيانة'),
  transport('النقل'),
  hospitality('الضيافة'),
  office('مستلزمات المكتب'),
  other('صرفية أخرى');

  const WorkExpenseCategory(this.label);
  final String label;

  static WorkExpenseCategory? fromStored(Object? value) =>
      values.where((category) => category.name == value).firstOrNull;
}

enum WorkKind {
  rebate('استلام راجع الشركة'),
  planSalary('استحقاق راتب الشهر'),
  planRent('استقطاع إيجار الشهر'),
  planPower('استقطاع كهرباء الشهر'),
  salary('استلام الراتب'),
  rent('دفع الإيجار من الراجع'),
  power('دفع الكهرباء من الراجع'),
  expense('صرفية مستقلة'),
  extraDeduction('صرفية إضافية من الراجع'),
  topUp('شراء رصيد من الموجود'),
  ownerTopUp('شراء رصيد بتمويل جديد من المالك'),
  personalTopUp('شراء رصيد من جيبي، قابل للاسترجاع'),
  ownerFunding('تمويل جديد مستلم من المالك'),
  personalFunding('تمويل شخصي مستلم في الصندوق'),
  itemBuy('شراء نواعم'),
  itemSale('تحديد سعر البيع والمشترك'),
  itemReceipt('قبض فلوس النواعم'),
  profit('استلام أرباحي'),
  refund('استرجاع تمويلي'),
  ownerCapital('إرجاع رأس مال للمالك'),
  ownerRebate('تسليم راجع للمالك'),
  ownerSplit('تسليم للمالك من رأس المال والراجع'),
  cashToElectronic('تحويل نقد إلى إلكتروني'),
  electronicToCash('تحويل إلكتروني إلى نقد'),
  reversal('إلغاء موثق');

  const WorkKind(this.label);
  final String label;

  bool get acceptsExpenseCategory => this == expense || this == extraDeduction;

  String get transactionType => switch (this) {
        rebate => 'rebate',
        rent || power || expense || extraDeduction => 'expense',
        topUp || ownerTopUp || personalTopUp => 'portal_funding',
        _ => 'smart_finance',
      };
}

WorkKind? workflowKind(Map row) =>
    WorkKind.values.where((kind) => kind.name == row['workKind']).firstOrNull;

class WorkMonth {
  int rebate = 0;
  int? salaryPlan, rentPlan, powerPlan;
  bool hasRebateReceipt = false;
  int get salary => salaryPlan ?? 0;
  int get rent => rentPlan ?? 0;
  int get power => powerPlan ?? 0;
  int salaryPaid = 0, rentPaid = 0, powerPaid = 0, extra = 0, delivered = 0;
  int get deductions => salary + rent + power + extra;
  int get net => rebate - deductions;
  bool get complete =>
      hasRebateReceipt &&
      salaryPlan != null &&
      rentPlan != null &&
      powerPlan != null;
  int get ownerDue => (complete && net > 0 ? net : 0) - delivered;
}

class WorkItem {
  WorkItem(this.id, this.name, this.cost, this.price, this.subscriber);
  final String id, name;
  final int cost;
  int? price;
  String subscriber;
  int received = 0;
  int get remaining => (price ?? 0) - received;
  int get unrecovered => received < cost ? cost - received : 0;
  int get profit => received > cost ? received - cost : 0;
}

/// Derived views over the existing transactions. Nothing here writes state.
class SmartWorkflow {
  final months = <String, WorkMonth>{};
  final items = <String, WorkItem>{};
  int personalFunding = 0, personalRefunded = 0, profitPaid = 0;
  int ownerCapitalDelta = 0;
  final reversed = <String>{};

  int get salaryDue =>
      months.values.fold(0, (n, m) => n + m.salary - m.salaryPaid);
  int get profitReceived => items.values.fold(0, (n, i) => n + i.profit);
  int get personalRecoverable => personalFunding - personalRefunded;
  int get personalDue =>
      salaryDue + profitReceived - profitPaid + personalRecoverable;
  int get ownerRebateDue => months.values.fold(0, (n, m) => n + m.ownerDue);
  int itemDebtFor(String subscriber) => items.values
      .where((item) => item.subscriber == subscriber)
      .fold(0, (total, item) => total + item.remaining);

  int get itemDebt => items.values.fold(0, (n, i) => n + i.remaining);
  int get itemCostOutstanding =>
      items.values.fold(0, (n, i) => n + i.unrecovered);

  static bool needsAccount(WorkKind kind) => !const {
        WorkKind.planSalary,
        WorkKind.planRent,
        WorkKind.planPower,
        WorkKind.itemSale,
        WorkKind.ownerTopUp,
        WorkKind.personalTopUp,
        WorkKind.cashToElectronic,
        WorkKind.electronicToCash,
        WorkKind.reversal,
      }.contains(kind);

  SmartWorkflow(Iterable<Map> rows, {int? legacyCapital}) {
    final ordered =
        rows.where((row) => workflowKind(row) != null).indexed.toList()
          ..sort((left, right) {
            final a = BaghdadTime.parse(left.$2['createdAt']);
            final b = BaghdadTime.parse(right.$2['createdAt']);
            final byTime = a == null || b == null
                ? (a == null ? (b == null ? 0 : 1) : -1)
                : a.compareTo(b);
            return byTime != 0 ? byTime : left.$1.compareTo(right.$1);
          });
    final entries = ordered.map((row) => row.$2);
    reversed.addAll(entries
        .where((r) => workflowKind(r) == WorkKind.reversal)
        .map((r) => '${r['workRef']}'));
    for (final r in entries) {
      final kind = workflowKind(r)!;
      final id = '${r['id']}';
      if (kind == WorkKind.reversal || reversed.contains(id)) continue;
      final amount = readWholeDinars(r['amount']);
      final wall = BaghdadTime.parse(r['createdAt']);
      if (amount == null || wall == null) continue;
      final monthKey = r['workMonth'] as String? ?? BaghdadTime.monthKey(wall);
      final m = months.putIfAbsent(monthKey, WorkMonth.new);
      final ref = '${r['workRef'] ?? ''}';
      final item = items[ref];
      switch (kind) {
        case WorkKind.rebate:
          m.rebate += amount;
          m.hasRebateReceipt = true;
        case WorkKind.planSalary:
          m.salaryPlan = amount;
        case WorkKind.planRent:
          m.rentPlan = amount;
        case WorkKind.planPower:
          m.powerPlan = amount;
        case WorkKind.salary:
          if (amount > m.salary - m.salaryPaid)
            throw StateError('المبلغ أكبر من الراتب المتاح لهذا الشهر');
          m.salaryPaid += amount;
        case WorkKind.rent:
          if (amount > m.rent - m.rentPaid)
            throw StateError('المبلغ أكبر من الإيجار المتفق عليه المتبقي');
          m.rentPaid += amount;
        case WorkKind.power:
          if (amount > m.power - m.powerPaid)
            throw StateError('المبلغ أكبر من الكهرباء المتفق عليها المتبقية');
          m.powerPaid += amount;
        case WorkKind.extraDeduction:
          m.extra += amount;
        case WorkKind.personalTopUp || WorkKind.personalFunding:
          personalFunding += amount;
        case WorkKind.ownerTopUp || WorkKind.ownerFunding:
          ownerCapitalDelta += amount;
        case WorkKind.itemBuy:
          items[id] = WorkItem(id, '${r['itemName']}', amount,
              readWholeDinars(r['salePrice']), '${r['workSubscriber'] ?? ''}');
        case WorkKind.itemSale:
          if (item == null || amount < item.received)
            throw StateError('راجع أصل النواعم والمبالغ المستلمة');
          item.price = amount;
          item.subscriber = '${r['workSubscriber'] ?? ''}';
        case WorkKind.itemReceipt:
          if (item == null || item.price == null || amount > item.remaining) {
            throw StateError('حدّد سعر البيع وتحقق من المبلغ المتبقي');
          }
          item.received += amount;
        case WorkKind.profit:
          if (amount > profitReceived - profitPaid)
            throw StateError('المبلغ أكبر من الأرباح المقبوضة المتاحة');
          profitPaid += amount;
        case WorkKind.refund:
          if (amount > personalRecoverable)
            throw StateError('المبلغ أكبر من التمويل المتبقي');
          personalRefunded += amount;
        case WorkKind.ownerCapital:
          if (legacyCapital != null &&
              amount > legacyCapital + ownerCapitalDelta)
            throw StateError('المبلغ أكبر من رأس المال المسجّل');
          ownerCapitalDelta -= amount;
        case WorkKind.ownerRebate:
          if (amount > m.ownerDue)
            throw StateError('المبلغ أكبر من صافي الراجع المتاح لهذا الشهر');
          m.delivered += amount;
        case WorkKind.ownerSplit:
          final capital = readWholeDinars(r['capitalPart']);
          if (capital == null ||
              capital == 0 ||
              capital >= amount ||
              (legacyCapital != null &&
                  capital > legacyCapital + ownerCapitalDelta) ||
              amount - capital > m.ownerDue) {
            throw StateError('راجع حصة رأس المال وصافي الراجع المتاحين');
          }
          ownerCapitalDelta -= capital;
          m.delivered += amount - capital;
        case WorkKind.topUp ||
              WorkKind.expense ||
              WorkKind.cashToElectronic ||
              WorkKind.electronicToCash ||
              WorkKind.reversal:
          break;
      }
    }
    if (months.values.any((m) =>
        m.ownerDue < 0 ||
        m.salary < m.salaryPaid ||
        m.rent < m.rentPaid ||
        m.power < m.powerPaid)) {
      throw StateError(
          'التعديل يتعارض مع دفعات مسجّلة. راجع الحركات المرتبطة أولاً');
    }
  }

  /// Signed cash, electronic and portal differences from one recorded movement.
  static (int, int, int) effect(Map row) {
    final amount = readWholeDinars(row['amount']) ?? 0;
    final electronic = row['fundingAccount'] == 'electronic';
    (int, int, int) liquid(int value, [int portal = 0]) =>
        electronic ? (0, value, portal) : (value, 0, portal);
    return switch (workflowKind(row)) {
      WorkKind.rebate ||
      WorkKind.ownerFunding ||
      WorkKind.personalFunding ||
      WorkKind.itemReceipt =>
        liquid(amount),
      WorkKind.salary ||
      WorkKind.rent ||
      WorkKind.power ||
      WorkKind.expense ||
      WorkKind.extraDeduction ||
      WorkKind.itemBuy ||
      WorkKind.profit ||
      WorkKind.refund ||
      WorkKind.ownerCapital ||
      WorkKind.ownerRebate ||
      WorkKind.ownerSplit =>
        liquid(-amount),
      WorkKind.topUp => liquid(-amount, amount),
      WorkKind.ownerTopUp || WorkKind.personalTopUp => (0, 0, amount),
      WorkKind.cashToElectronic => (-amount, amount, 0),
      WorkKind.electronicToCash => (amount, -amount, 0),
      _ => (0, 0, 0),
    };
  }
}
