import 'package:sqflite/sqflite.dart';

import '../../services/finance/trade_types.dart';
import '../db/unit_of_work.dart';
import '../operations/financial_operation_service.dart';
import '../write/financial_write_session.dart';
import 'inventory_service.dart';

/// صنف في فاتورة شراء/بيع.
///
/// - المنتج غير المسلسل: [quantity] مطلوبة و[serials] فارغة.
/// - المنتج المسلسل: [serials] هي الوحدات (عددها = الكمية)، و[quantity] تُهمل.
class InvoiceLineInput {
  const InvoiceLineInput({
    required this.productId,
    this.quantity,
    required this.unitPrice,
    this.lineDiscount = 0,
    this.serials = const [],
    this.weight,
    this.chargeShare,
  });

  final String productId;
  final double? quantity;
  final double unitPrice;
  final double lineDiscount;
  final List<SerialInput> serials;

  /// وزن السطر كاملاً (للتوزيع حسب الوزن).
  final double? weight;

  /// حصة السطر من التكاليف (للتوزيع اليدوي).
  final double? chargeShare;
}

/// أجرة نقل أو مصروف مباشر على فاتورة شراء.
class InvoiceChargeInput {
  const InvoiceChargeInput({
    required this.kind,
    required this.amount,
    this.payment = 'cash',
    this.account = 'cash',
    this.payee,
    this.note,
  });

  /// `external_carrier` أو `owner_car` أو `direct_expense`.
  final String kind;
  final double amount;

  /// `cash` من صندوق العمل، `credit` آجل، `owner` دفعه المالك من ماله.
  final String payment;
  final String account;
  final String? payee;
  final String? note;

  Map<String, Object?> toPayload() => {
        'kind': kind,
        'amount': amount,
        'payment': payment,
        'account': account,
        if (payee != null) 'payee': payee,
      };
}

class SerialInput {
  const SerialInput(this.serial, {this.mac});

  final String serial;
  final String? mac;
}

/// سطر مرتجع مرتبط بصنف الفاتورة الأصلية: بالكمية أو بالسيريال (للوحدات).
class ReturnLineInput {
  const ReturnLineInput({required this.invoiceItemId, this.quantity, this.serial});

  final int invoiceItemId;
  final double? quantity;
  final String? serial;
}

/// نتيجة عملية فاتورة/مرتجع/دفعة: نفس عقد العمليات المالية مع معرّف الفاتورة.
class InvoiceOutcome {
  const InvoiceOutcome({
    required this.opId,
    required this.invoiceId,
    required this.state,
    required this.replayed,
    this.result,
  });

  final String opId;
  final String invoiceId;
  final OperationState state;
  final bool replayed;
  final Map<String, dynamic>? result;

  bool get committed => state == OperationState.committed;
}

/// ملخص التجارة المنفصل عن الاشتراكات (من الفواتير والسجل، لا من محرك الاشتراكات).
class TradeSummary {
  const TradeSummary({
    required this.salesTotal,
    required this.salesCost,
    required this.salesProfit,
    required this.salesReturns,
    required this.purchasesTotal,
    required this.purchaseReturns,
    required this.receivableOutstanding,
    required this.payableOutstanding,
    required this.cashIn,
    required this.cashOut,
    this.chargesPayable = 0,
    this.returnVariance = 0,
  });

  /// أجور نقل ومصاريف آجلة لم تُسدد.
  final int chargesPayable;

  /// صافي فروقات مرتجعات الشراء: موجب ربح، سالب خسارة. حساب مستقل.
  final int returnVariance;

  final int salesTotal;
  final int salesCost;
  final int salesProfit;
  final int salesReturns;
  final int purchasesTotal;
  final int purchaseReturns;
  final int receivableOutstanding;
  final int payableOutstanding;
  final int cashIn;
  final int cashOut;

  int get cashNet => cashIn - cashOut;

  Map<String, Object?> toJson() => {
        'salesTotal': salesTotal,
        'salesCost': salesCost,
        'salesProfit': salesProfit,
        'salesReturns': salesReturns,
        'purchasesTotal': purchasesTotal,
        'purchaseReturns': purchaseReturns,
        'receivableOutstanding': receivableOutstanding,
        'payableOutstanding': payableOutstanding,
        'chargesPayable': chargesPayable,
        'returnVariance': returnVariance,
        'cashIn': cashIn,
        'cashOut': cashOut,
        'cashNet': cashNet,
      };
}

/// فواتير الشراء والبيع (CS6) فوق [InventoryService] والمالية القائمة:
///
/// - الفاتورة كلها (رأس + أصناف + مخزون + صندوق/سجل + عملية) في معاملة واحدة
///   عبر [FinancialOperationService.executeLocal]، فلا فاتورة بلا أثر أو أثر بلا فاتورة.
/// - الدفع نقدي/آجل/جزئي؛ المتبقي في الفاتورة نفسها (ذمم تجارة لا ديون مشتركين).
/// - الخصم على السطر وعلى الفاتورة يُوزَّع بلا فقدان ميكرو، وتكاليف النقل
///   تُوزَّع على الأصناف وتدخل تكلفة المخزون للشراء.
/// - ربح التجارة = صافي قيمة البيع (بعد الخصم) − التكلفة الفعلية للبضاعة،
///   منفصل تماماً عن ربح الاشتراكات في `FinanceEngine`.
/// - المرتجع يعود للتكلفة الأصلية للفاتورة، ويُسوَّى أولاً مع المتبقي ثم نقداً.
class InventoryInvoiceService {
  InventoryInvoiceService({required this.db, DateTime Function()? now})
      : _now = now ?? DateTime.now;

  final Database db;
  final DateTime Function() _now;

  static const _accounts = {'cash', 'card', 'zainCash', 'electronic'};
  static const _paymentTypes = {'cash', 'credit', 'partial'};

  InventoryService get _inventory =>
      InventoryService(db: db, now: _now);

  FinancialOperationService get _operations =>
      FinancialOperationService(db: db, now: _now);

  String get _stamp => _now().toUtc().toIso8601String();

  String _newInvoiceId(String opId) => 'inv_$opId';

  // ───────── الفواتير ─────────

  Future<InvoiceOutcome> createPurchaseInvoice({
    required String opId,
    String? id,
    String? supplierId,
    String paymentType = 'cash',
    double paidAmount = 0,
    String account = 'cash',
    double discount = 0,
    double transport = 0,
    String? transportMode,
    List<InvoiceChargeInput> charges = const [],
    String allocation = 'value',
    required List<InvoiceLineInput> lines,
    String note = '',
    String? businessKey,
  }) =>
      _createInvoice(
        transportMode: transportMode,
        charges: charges,
        allocation: allocation,
        kind: 'purchase',
        opId: opId,
        id: id,
        partyId: supplierId,
        paymentType: paymentType,
        paidAmount: paidAmount,
        account: account,
        discount: discount,
        transport: transport,
        lines: lines,
        note: note,
        businessKey: businessKey,
      );

  Future<InvoiceOutcome> createSaleInvoice({
    required String opId,
    String? id,
    String? customerId,
    String paymentType = 'cash',
    double paidAmount = 0,
    String account = 'cash',
    double discount = 0,
    double transport = 0,
    required List<InvoiceLineInput> lines,
    String note = '',
    String? businessKey,
  }) =>
      _createInvoice(
        kind: 'sale',
        opId: opId,
        id: id,
        partyId: customerId,
        paymentType: paymentType,
        paidAmount: paidAmount,
        account: account,
        discount: discount,
        transport: transport,
        lines: lines,
        note: note,
        businessKey: businessKey,
      );

  Future<InvoiceOutcome> _createInvoice({
    required String kind,
    required String opId,
    String? id,
    String? partyId,
    required String paymentType,
    required double paidAmount,
    required String account,
    required double discount,
    required double transport,
    required List<InvoiceLineInput> lines,
    required String note,
    String? businessKey,
    String? transportMode,
    List<InvoiceChargeInput> charges = const [],
    String allocation = 'value',
  }) async {
    if (opId.trim().isEmpty) throw ArgumentError('معرّف العملية مطلوب');
    _validateCharges(transportMode, charges, allocation, transport);
    if (!_paymentTypes.contains(paymentType)) {
      throw ArgumentError('نوع الدفع غير معروف');
    }
    if (!_accounts.contains(account)) {
      throw ArgumentError('حساب الدفع غير معروف');
    }
    if (lines.isEmpty) throw ArgumentError('الفاتورة بلا أصناف');
    if (discount < 0 || transport < 0) {
      throw ArgumentError('الخصم والنقل لا يقبلان قيمة سالبة');
    }
    final invoiceId = (id ?? '').trim().isEmpty ? _newInvoiceId(opId) : id!.trim();
    final isSale = kind == 'sale';
    final payload = {
      'invoiceId': invoiceId,
      'kind': kind,
      if (partyId != null) 'partyId': partyId,
      'paymentType': paymentType,
      'paidAmount': paidAmount,
      'account': account,
      'discount': discount,
      'transport': transport,
      // تُضاف فقط عند استعمالها حتى لا تتغير بصمة طلبات سابقة.
      if (transportMode != null) 'transportMode': transportMode,
      if (charges.isNotEmpty) ...{
        'allocation': allocation,
        'charges': [for (final c in charges) c.toPayload()],
        'weights': [for (final line in lines) line.weight],
        'chargeShares': [for (final line in lines) line.chargeShare],
      },
      'lines': [
        for (final line in lines)
          {
            'productId': line.productId,
            'quantity': line.quantity,
            'unitPrice': line.unitPrice,
            'lineDiscount': line.lineDiscount,
            'serials': [for (final s in line.serials) s.serial],
            'macs': [for (final s in line.serials) s.mac],
          }
      ],
    };
    final outcome = await _operations.executeLocal(
      OperationRequest(
        opId: opId,
        kind: isSale ? 'trade_sale' : 'trade_purchase',
        subjectId: partyId,
        businessKey: businessKey,
        payload: payload,
      ),
      (session) => _applyInvoice(
        session: session,
        opId: opId,
        invoiceId: invoiceId,
        kind: kind,
        partyId: partyId,
        paymentType: paymentType,
        paidAmount: paidAmount,
        account: account,
        discountMicro: InventoryService.toMicro(discount),
        transportMicro: InventoryService.toMicro(transport),
        lines: lines,
        note: note,
        transportMode: transportMode,
        charges: charges,
        allocation: allocation,
      ),
    );
    return _outcome(outcome, invoiceId);
  }

  static const _chargeKinds = {
    'external_carrier',
    'owner_car',
    'direct_expense',
  };
  static const _allocations = {'value', 'quantity', 'weight', 'manual'};

  /// سياسة النقل المعتمدة؛ أي تركيبة قد تحتسب التكلفة مرتين تُرفض.
  static void _validateCharges(String? mode, List<InvoiceChargeInput> charges,
      String allocation, double transport) {
    if (mode != null &&
        !const {'external', 'owner_car', 'included'}.contains(mode)) {
      throw ArgumentError.value(mode, 'transportMode');
    }
    if (!_allocations.contains(allocation)) {
      throw ArgumentError.value(allocation, 'allocation');
    }
    if ((mode != null || charges.isNotEmpty) && transport != 0) {
      throw ArgumentError('لا يجمع حقل النقل القديم مع تكاليف مفصلة');
    }
    for (final charge in charges) {
      if (!_chargeKinds.contains(charge.kind)) {
        throw ArgumentError.value(charge.kind, 'charges.kind');
      }
      if (!charge.amount.isFinite ||
          InventoryService.toMicro(charge.amount) <= 0) {
        throw ArgumentError.value(charge.amount, 'charges.amount');
      }
      if (!const {'cash', 'credit', 'owner'}.contains(charge.payment)) {
        throw ArgumentError.value(charge.payment, 'charges.payment');
      }
      if (!_accounts.contains(charge.account)) {
        throw ArgumentError('حساب الدفع غير معروف');
      }
      if (charge.kind == 'owner_car' && charge.payment == 'credit') {
        throw ArgumentError('مصاريف سيارة المالك تُسجل مدفوعة فعلاً');
      }
      if (charge.payment == 'owner' &&
          charge.amount != charge.amount.roundToDouble()) {
        throw ArgumentError('ما دفعه المالك يُسجل بالدنانير الكاملة');
      }
    }
    final kinds = {for (final c in charges) c.kind}..remove('direct_expense');
    final expected = switch (mode) {
      'external' => {'external_carrier'},
      'owner_car' => {'owner_car'},
      _ => <String>{},
    };
    if (kinds.length != expected.length || !kinds.containsAll(expected)) {
      throw ArgumentError('تكاليف النقل لا تطابق نوع النقل المحدد');
    }
  }

  /// حصة كل سطر من التكاليف؛ مجموعها يساوي الأصل بالميكرو تماماً.
  static List<int> _allocateCharges(int total, String method,
      List<InvoiceLineInput> inputs, List<_ResolvedLine> resolved) {
    if (total == 0) return List<int>.filled(resolved.length, 0);
    switch (method) {
      case 'quantity':
        return allocate(total, [
          for (final line in resolved) InventoryService.toMicro(line.quantity)
        ]);
      case 'weight':
        if (inputs.any((l) => l.weight == null || !(l.weight! > 0))) {
          throw ArgumentError('التوزيع حسب الوزن يحتاج وزن كل سطر');
        }
        return allocate(total, [
          for (final line in inputs) InventoryService.toMicro(line.weight!)
        ]);
      case 'manual':
        if (inputs.any((l) => l.chargeShare == null || l.chargeShare! < 0)) {
          throw ArgumentError('التوزيع اليدوي يحتاج حصة كل سطر');
        }
        final shares = [
          for (final line in inputs)
            InventoryService.toMicro(line.chargeShare!)
        ];
        if (shares.fold<int>(0, (a, b) => a + b) != total) {
          throw ArgumentError('مجموع الحصص اليدوية لا يساوي التكاليف');
        }
        return shares;
      default:
        return allocate(total, [for (final line in resolved) line.totalMicro]);
    }
  }

  Future<Map<String, dynamic>> _applyInvoice({
    required FinancialWriteSession session,
    required String opId,
    required String invoiceId,
    required String kind,
    required String? partyId,
    required String paymentType,
    required double paidAmount,
    required String account,
    required int discountMicro,
    required int transportMicro,
    required List<InvoiceLineInput> lines,
    required String note,
    String? transportMode,
    List<InvoiceChargeInput> charges = const [],
    String allocation = 'value',
  }) async {
    final txn = session.operation;
    final isSale = kind == 'sale';
    final stamp = _stamp;

    // الطرف اختياري (بيع نقدي أو آجل بلا اسم)، لكن إن ذُكر يجب أن يكون موجوداً.
    if (partyId != null) {
      final party = await txn.query(isSale ? 'inv_customers' : 'inv_suppliers',
          where: 'id = ? AND active = 1', whereArgs: [partyId], limit: 1);
      if (party.isEmpty) {
        throw StateError(isSale
            ? 'العميل غير موجود أو معطّل'
            : 'المورد غير موجود أو معطّل');
      }
    }

    // 1) تحقق وتوسيع الأصناف (يقرأ المنتجات داخل نفس المعاملة).
    final resolved = <_ResolvedLine>[];
    for (final line in lines) {
      if (line.unitPrice < 0 || line.lineDiscount < 0) {
        throw ArgumentError('سعر الصنف والخصم لا يقبلان قيمة سالبة');
      }
      final product = await _inventory.requireProductInTxn(txn, line.productId);
      final serials = line.serials;
      final trackSerials =
          ((product['track_serials'] as num?) ?? 0).toInt() == 1;
      final double quantity;
      if (trackSerials) {
        if (serials.isEmpty) {
          throw ArgumentError('المنتج المسلسل يحتاج وحدات في الفاتورة');
        }
        final seen = <String>{};
        for (final unit in serials) {
          if (unit.serial.trim().isEmpty) throw ArgumentError('السيريال مطلوب');
          if (!seen.add(unit.serial.trim())) {
            throw ArgumentError('سيريال مكرر في الفاتورة: ${unit.serial}');
          }
        }
        quantity = serials.length.toDouble();
      } else {
        if (serials.isNotEmpty) {
          throw ArgumentError('وحدات مسلسلة لمنتج لا يتتبع السيريال');
        }
        final q = line.quantity;
        if (q == null || !(q > 0)) {
          throw ArgumentError('كمية الصنف يجب أن تكون أكبر من صفر');
        }
        quantity = q;
      }
      final unitPriceMicro = InventoryService.toMicro(line.unitPrice);
      final lineDiscountMicro = InventoryService.toMicro(line.lineDiscount);
      final grossMicro = (quantity * unitPriceMicro).round();
      if (lineDiscountMicro > grossMicro) {
        throw ArgumentError('خصم السطر أكبر من قيمته');
      }
      resolved.add(_ResolvedLine(
        productId: line.productId,
        product: product,
        quantity: quantity,
        serials: serials,
        unitPriceMicro: unitPriceMicro,
        totalMicro: grossMicro - lineDiscountMicro,
      ));
    }

    final subtotal = resolved.fold<int>(0, (sum, line) => sum + line.totalMicro);
    if (discountMicro > subtotal) {
      throw ArgumentError('خصم الفاتورة أكبر من مجموع الأصناف');
    }
    final discountShares = allocate(discountMicro,
        [for (final line in resolved) line.totalMicro]);
    final transportShares = allocate(transportMicro,
        [for (final line in resolved) line.totalMicro]);

    final chargesTotal = charges.fold<int>(
        0, (sum, c) => sum + InventoryService.toMicro(c.amount));
    final chargeShares =
        _allocateCharges(chargesTotal, allocation, lines, resolved);

    // 2) المخزون: استلام للشراء أو إخراج/بيع للوحدات، مع جمع التكلفة الفعلية.
    final items = <_ResolvedItem>[];
    var costTotal = 0;
    for (var i = 0; i < resolved.length; i++) {
      final line = resolved[i];
      final netGoods = line.totalMicro - discountShares[i];
      if (isSale) {
        costTotal += await _issueSaleLine(txn, line, netGoods, items,
            invoiceId: invoiceId, stamp: stamp);
      } else {
        final lineCost = netGoods + transportShares[i] + chargeShares[i];
        final first = items.length;
        await _receivePurchaseLine(txn, line, lineCost, netGoods, items,
            invoiceId: invoiceId, stamp: stamp);
        // حصة كل صنف من التكاليف تُحفظ تاريخياً ولا يعاد حسابها.
        final added = items.sublist(first);
        final shares = allocate(
            chargeShares[i], [for (final item in added) item.totalMicro]);
        for (var k = 0; k < added.length; k++) {
          added[k].chargeMicro = shares[k];
        }
        costTotal += lineCost;
      }
    }

    // 3) رأس الفاتورة ثم الأصناف.
    final total = subtotal - discountMicro + transportMicro;
    if (total < 0) throw ArgumentError('إجمالي الفاتورة سالب');
    final int paidMicro;
    switch (paymentType) {
      case 'cash':
        paidMicro = total;
      case 'credit':
        paidMicro = 0;
      case 'partial':
        paidMicro = InventoryService.toMicro(paidAmount);
        if (paidMicro <= 0 || paidMicro >= total) {
          throw ArgumentError('الدفع الجزئي يجب أن يكون بين صفر والإجمالي');
        }
      default:
        throw ArgumentError('نوع الدفع غير معروف');
    }
    final dueMicro = total - paidMicro;
    final numberRows = await txn.rawQuery(
        'SELECT COALESCE(MAX(number), 0) + 1 AS n FROM inv_invoices WHERE kind = ?',
        [kind]);
    final number = ((numberRows.first['n'] as num?) ?? 1).toInt();
    final profitMicro = isSale
        ? items.fold<int>(0, (sum, item) => sum + item.netTotalMicro) - costTotal
        : 0;
    await txn.insert('inv_invoices', {
      'id': invoiceId,
      'kind': kind,
      'number': number,
      'supplier_id': isSale ? null : partyId,
      'customer_id': isSale ? partyId : null,
      'status': 'posted',
      'payment_type': paymentType,
      'subtotal_micro': subtotal,
      'discount_micro': discountMicro,
      'transport_micro': transportMicro,
      'total_micro': total,
      'cost_micro': costTotal,
      'profit_micro': profitMicro,
      'paid_micro': paidMicro,
      'due_micro': dueMicro,
      'op_id': opId,
      'note': note.trim().isEmpty ? null : note.trim(),
      'created_at': stamp,
      'updated_at': stamp,
      'transport_mode': transportMode,
      'allocation_method': charges.isEmpty ? null : allocation,
      'charges_micro': chargesTotal,
    });
    for (final item in items) {
      await txn.insert('inv_invoice_items', {
        'invoice_id': invoiceId,
        'line_no': item.lineNo,
        'product_id': item.productId,
        'unit_id': item.unitId,
        'quantity': item.quantity,
        'unit_price_micro': item.unitPriceMicro,
        'unit_cost_micro': item.unitCostMicro,
        'line_discount_micro': item.lineDiscountMicro,
        'total_micro': item.totalMicro,
        'net_total_micro': item.netTotalMicro,
        'cost_total_micro': item.costTotalMicro,
        'returned_quantity': 0,
        'charge_micro': item.chargeMicro,
      });
    }

    for (var i = 0; i < charges.length; i++) {
      await _postCharge(session, charges[i],
          index: i, opId: opId, invoiceId: invoiceId, stamp: stamp);
    }

    // 4) الصندوق: حركة سجل واحدة بالمبلغ المدفوع فعلاً (لا الآجل).
    if (paidMicro > 0) {
      await txn.insert('inv_invoice_payments', {
        'invoice_id': invoiceId,
        'amount_micro': paidMicro,
        'account': account,
        'transaction_uid': '$opId:tx',
        'op_id': opId,
        'at': stamp,
        'note': 'دفعة أولى',
      });
      await session.ledger.insertEntry(
        rowUid: '$opId:tx',
        opId: opId,
        type: isSale
            ? TradeLedgerTypes.sale
            : TradeLedgerTypes.purchase,
        amount: InventoryService.fromMicro(paidMicro),
        fundingAccount: account,
        category: 'trade',
        description: isSale ? 'فاتورة بيع #$number' : 'فاتورة شراء #$number',
        extras: {'invoiceId': invoiceId, 'tradeKind': kind},
        occurredAt: _now(),
      );
    }
    return {
      'invoiceId': invoiceId,
      'kind': kind,
      'number': number,
      'totalMicro': total,
      'paidMicro': paidMicro,
      'dueMicro': dueMicro,
      'costMicro': costTotal,
      'profitMicro': profitMicro,
    };
  }

  /// أثر تكلفة واحدة: صندوق (cash) أو التزام (credit) أو دفتر المالك (owner).
  Future<void> _postCharge(
    FinancialWriteSession session,
    InvoiceChargeInput charge, {
    required int index,
    required String opId,
    required String invoiceId,
    required String stamp,
  }) async {
    final amount = InventoryService.toMicro(charge.amount);
    final chargeId = 'chg_${opId}_$index';
    final credit = charge.payment == 'credit';
    await session.operation.insert('inv_invoice_charges', {
      'id': chargeId,
      'invoice_id': invoiceId,
      'kind': charge.kind,
      'amount_micro': amount,
      'payment': charge.payment,
      'account': charge.account,
      'payee': charge.payee,
      'note': charge.note,
      'paid_micro': credit ? 0 : amount,
      'due_micro': credit ? amount : 0,
      'op_id': opId,
      'created_at': stamp,
    });
    if (charge.payment == 'cash') {
      await _chargeCash(session, chargeId, amount, charge.account,
          opId: opId, entryId: '$opId|charge$index', invoiceId: invoiceId,
          stamp: stamp);
    } else if (charge.payment == 'owner') {
      await session.owner.insertEntry(
        id: '$opId|owner$index',
        kind: 'paidOnBehalf',
        amount: charge.amount,
        date: stamp,
        note: 'تكلفة فاتورة شراء دفعها المالك',
      );
    }
  }

  /// حركة الصندوق لتكلفة. لكل حركة معرّف عملية خاص: المحرك يعدّ تكرار المعرّف
  /// نفس الحركة.
  Future<void> _chargeCash(
    FinancialWriteSession session,
    String chargeId,
    int amount,
    String account, {
    required String opId,
    required String entryId,
    required String invoiceId,
    required String stamp,
  }) async {
    await session.operation.insert('inv_charge_payments', {
      'charge_id': chargeId,
      'amount_micro': amount,
      'account': account,
      'transaction_uid': '$entryId:tx',
      'op_id': opId,
      'at': stamp,
    });
    await session.ledger.insertEntry(
      rowUid: '$entryId:tx',
      opId: entryId,
      type: TradeLedgerTypes.charge,
      amount: InventoryService.fromMicro(amount),
      fundingAccount: account,
      category: 'trade',
      description: 'نقل/مصروف على بضاعة',
      extras: {'invoiceId': invoiceId, 'chargeId': chargeId},
      occurredAt: _now(),
    );
  }

  /// تسديد أجرة آجلة: حركة صندوق فقط، لا تمس تكلفة البضاعة.
  Future<InvoiceOutcome> payCharge({
    required String opId,
    required String chargeId,
    required double amount,
    String account = 'cash',
    String? businessKey,
  }) async {
    if (opId.trim().isEmpty) throw ArgumentError('معرّف العملية مطلوب');
    if (!_accounts.contains(account)) throw ArgumentError('حساب الدفع غير معروف');
    final micro = InventoryService.toMicro(amount);
    if (!(amount > 0) || micro <= 0) {
      throw ArgumentError('المبلغ يجب أن يكون أكبر من صفر');
    }
    var invoiceId = '';
    final rows = await db.query('inv_invoice_charges',
        where: 'id = ?', whereArgs: [chargeId], limit: 1);
    if (rows.isEmpty) throw StateError('التكلفة غير موجودة');
    invoiceId = '${rows.first['invoice_id']}';
    final outcome = await _operations.executeLocal(
      OperationRequest(
        opId: opId,
        kind: 'trade_charge_payment',
        subjectId: chargeId,
        amount: amount,
        businessKey: businessKey,
        payload: {'chargeId': chargeId, 'amount': amount, 'account': account},
      ),
      (session) async {
        final current = (await session.operation.query('inv_invoice_charges',
                where: 'id = ?', whereArgs: [chargeId], limit: 1))
            .first;
        final due = (current['due_micro'] as num).toInt();
        if (micro > due) throw StateError('المبلغ أكبر من المتبقي');
        await session.operation.update(
          'inv_invoice_charges',
          {
            'due_micro': due - micro,
            'paid_micro': (current['paid_micro'] as num).toInt() + micro,
          },
          where: 'id = ?',
          whereArgs: [chargeId],
        );
        await _chargeCash(session, chargeId, micro, account,
            opId: opId,
            entryId: opId,
            invoiceId: invoiceId,
            stamp: _stamp);
        return {'chargeId': chargeId, 'dueAfterMicro': due - micro};
      },
    );
    return _outcome(outcome, invoiceId);
  }

  Future<List<Map<String, Object?>>> invoiceCharges(String invoiceId) =>
      db.query('inv_invoice_charges',
          where: 'invoice_id = ?', whereArgs: [invoiceId], orderBy: 'id ASC');

  /// إخراج أصناف البيع من المخزون وتسجيل تكلفتها الفعلية.
  Future<int> _issueSaleLine(
    UnitOfWorkTxn txn,
    _ResolvedLine line,
    int netGoods,
    List<_ResolvedItem> items, {
    required String invoiceId,
    required String stamp,
  }) async {
    final trackSerials = line.serials.isNotEmpty;
    if (trackSerials) {
      final n = line.serials.length;
      var cost = 0;
      for (var i = 0; i < n; i++) {
        final serial = line.serials[i].serial.trim();
        final issue = await _inventory.sellUnitInTxn(txn,
            serial: serial,
            source: 'sale_invoice',
            sourceId: invoiceId,
            note: 'فاتورة بيع');
        final warrantyDays =
            ((line.product['warranty_days'] as num?) ?? 0).toInt();
        if (warrantyDays > 0) {
          final start = _now();
          await txn.update(
            'inv_units',
            {
              'warranty_start': start.toUtc().toIso8601String(),
              'warranty_end': start
                  .add(Duration(days: warrantyDays))
                  .toUtc()
                  .toIso8601String(),
            },
            where: 'id = ?',
            whereArgs: ['u_$serial'],
          );
        }
        cost += InventoryService.toMicro(issue.totalCost);
        final lineNo = items.length + 1;
        items.add(_ResolvedItem(
          lineNo: lineNo,
          productId: line.productId,
          unitId: 'u_$serial',
          quantity: 1,
          unitPriceMicro: line.unitPriceMicro,
          unitCostMicro: InventoryService.toMicro(issue.unitCost),
          lineDiscountMicro: 0,
          totalMicro: line.unitPriceMicro,
          netTotalMicro: 0, // يُوزَّع بعد معرفة خصم الفاتورة
          costTotalMicro: InventoryService.toMicro(issue.totalCost),
        ));
      }
      _distributeLineValues(items.sublist(items.length - n),
          line: line, netGoods: netGoods);
      return cost;
    }
    final issue = await _inventory.issueStockInTxn(txn,
        productId: line.productId,
        quantity: line.quantity,
        source: 'sale_invoice',
        sourceId: invoiceId,
        note: 'فاتورة بيع');
    final costMicro = InventoryService.toMicro(issue.totalCost);
    items.add(_ResolvedItem(
      lineNo: items.length + 1,
      productId: line.productId,
      unitId: null,
      quantity: line.quantity,
      unitPriceMicro: line.unitPriceMicro,
      unitCostMicro: InventoryService.toMicro(issue.unitCost),
      lineDiscountMicro: 0,
      totalMicro: line.totalMicro,
      netTotalMicro: netGoods,
      costTotalMicro: costMicro,
    ));
    return costMicro;
  }

  /// استلام أصناف الشراء في المخزون بتكلفة صافية دقيقة لكل وحدة.
  Future<void> _receivePurchaseLine(
    UnitOfWorkTxn txn,
    _ResolvedLine line,
    int lineCost,
    int netGoods,
    List<_ResolvedItem> items, {
    required String invoiceId,
    required String stamp,
  }) async {
    if (line.serials.isNotEmpty) {
      final n = line.serials.length;
      final base = lineCost ~/ n;
      final remainder = lineCost % n;
      final receipts = await _inventory.receiveSerializedUnitsInTxn(
        txn,
        productId: line.productId,
        units: [
          for (final unit in line.serials)
            (serial: unit.serial.trim(), mac: unit.mac)
        ],
        unitCost: 0,
        source: 'purchase_invoice',
        sourceId: invoiceId,
        note: 'فاتورة شراء',
        exactUnitCostMicro: base,
        exactExtraCostMicro: remainder,
      );
      for (var i = 0; i < n; i++) {
        final unitCostMicro = InventoryService.toMicro(receipts[i].unitCost);
        items.add(_ResolvedItem(
          lineNo: items.length + 1,
          productId: line.productId,
          unitId: 'u_${line.serials[i].serial.trim()}',
          quantity: 1,
          unitPriceMicro: line.unitPriceMicro,
          unitCostMicro: unitCostMicro,
          lineDiscountMicro: 0,
          totalMicro: line.unitPriceMicro,
          netTotalMicro: 0,
          costTotalMicro: unitCostMicro,
        ));
      }
      _distributeLineValues(items.sublist(items.length - n),
          line: line, netGoods: netGoods);
      return;
    }
    final receipt = await _inventory.receiveStockInTxn(
      txn,
      productId: line.productId,
      quantity: line.quantity,
      unitCost: 0,
      source: 'purchase_invoice',
      sourceId: invoiceId,
      note: 'فاتورة شراء',
      exactAddedMicro: lineCost,
    );
    final costMicro = InventoryService.toMicro(receipt.totalCost);
    items.add(_ResolvedItem(
      lineNo: items.length + 1,
      productId: line.productId,
      unitId: null,
      quantity: line.quantity,
      unitPriceMicro: line.unitPriceMicro,
      unitCostMicro: InventoryService.toMicro(receipt.unitCost),
      lineDiscountMicro: 0,
      totalMicro: line.totalMicro,
      netTotalMicro: netGoods,
      costTotalMicro: costMicro,
    ));
  }

  /// يُوزَّع خصم السطر والفاتورة على أصناف السطر المسلسل بلا فقدان ميكرو.
  void _distributeLineValues(List<_ResolvedItem> lineItems,
      {required _ResolvedLine line, required int netGoods}) {
    final n = lineItems.length;
    if (n == 0) return;
    final grossTotal = lineItems.fold<int>(0, (sum, item) => sum + item.totalMicro);
    final lineDiscount = grossTotal - line.totalMicro;
    final invoiceDiscount = line.totalMicro - netGoods;
    final lineShares = allocate(lineDiscount, [for (final i in lineItems) i.totalMicro]);
    final invShares = allocate(invoiceDiscount, [for (final i in lineItems) i.totalMicro]);
    for (var i = 0; i < n; i++) {
      final item = lineItems[i];
      item.lineDiscountMicro = lineShares[i];
      item.netTotalMicro = item.totalMicro - lineShares[i] - invShares[i];
    }
  }

  // ───────── المرتجعات ─────────

  Future<InvoiceOutcome> returnInvoiceItems({
    required String opId,
    required String invoiceId,
    required List<ReturnLineInput> lines,
    String account = 'cash',
    String note = '',
    String? businessKey,
  }) async {
    if (opId.trim().isEmpty) throw ArgumentError('معرّف العملية مطلوب');
    if (!_accounts.contains(account)) throw ArgumentError('حساب الدفع غير معروف');
    if (lines.isEmpty) throw ArgumentError('المرتجع بلا أصناف');
    // سطران لنفس الصنف يقرآن نفس الكمية المتبقية فيتجاوزانها معاً.
    final itemIds = <int>{};
    for (final line in lines) {
      if (!itemIds.add(line.invoiceItemId)) {
        throw ArgumentError('صنف مكرر في نفس المرتجع');
      }
    }
    final returnId = 'ret_$opId';
    final outcome = await _operations.executeLocal(
      OperationRequest(
        opId: opId,
        kind: 'trade_return',
        subjectId: invoiceId,
        businessKey: businessKey,
        payload: {
          'invoiceId': invoiceId,
          'returnId': returnId,
          'lines': [
            for (final line in lines)
              {
                'invoiceItemId': line.invoiceItemId,
                'quantity': line.quantity,
                'serial': line.serial,
              }
          ],
        },
      ),
      (session) => _applyReturn(
        session: session,
        opId: opId,
        invoiceId: invoiceId,
        returnId: returnId,
        lines: lines,
        account: account,
        note: note,
      ),
    );
    return _outcome(outcome, invoiceId);
  }

  Future<Map<String, dynamic>> _applyReturn({
    required FinancialWriteSession session,
    required String opId,
    required String invoiceId,
    required String returnId,
    required List<ReturnLineInput> lines,
    required String account,
    required String note,
  }) async {
    final txn = session.operation;
    final stamp = _stamp;
    final invoiceRows = await txn.query('inv_invoices',
        where: 'id = ?', whereArgs: [invoiceId], limit: 1);
    if (invoiceRows.isEmpty) throw StateError('الفاتورة غير موجودة');
    final invoice = invoiceRows.first;
    if ('${invoice['status']}' != 'posted') {
      throw StateError('الفاتورة ملغاة');
    }
    final isSale = '${invoice['kind']}' == 'sale';
    var valueTotal = 0;
    var costTotal = 0;
    final resolvedReturns = <_ResolvedReturn>[];
    for (final line in lines) {
      final itemRows = await txn.query('inv_invoice_items',
          where: 'id = ? AND invoice_id = ?',
          whereArgs: [line.invoiceItemId, invoiceId],
          limit: 1);
      if (itemRows.isEmpty) {
        throw StateError('الصنف ${line.invoiceItemId} لا ينتمي لهذه الفاتورة');
      }
      final item = itemRows.first;
      final itemQty = (item['quantity'] as num).toDouble();
      final returned = (item['returned_quantity'] as num?)?.toDouble() ?? 0;
      final remaining = itemQty - returned;
      final unitId = '${item['unit_id'] ?? ''}'.trim();
      final double quantity;
      String? serial;
      if (unitId.isNotEmpty) {
        if (line.serial == null || line.serial!.trim().isEmpty) {
          throw ArgumentError('الوحدة المسلسلة تُرجع بالسيريال');
        }
        serial = line.serial!.trim();
        if (unitId != 'u_$serial') {
          throw StateError('السيريال لا يطابق صنف الفاتورة');
        }
        quantity = 1;
      } else {
        quantity = line.quantity ?? 0;
        if (!(quantity > 0)) {
          throw ArgumentError('كمية المرتجع يجب أن تكون أكبر من صفر');
        }
      }
      if (quantity > remaining + 0.000001) {
        throw StateError('الكمية المرتجعة أكبر من المتبقي في الفاتورة');
      }
      final newReturned = returned + quantity;
      final valueShare = cumulativeShare(
              (item['net_total_micro'] as num).toInt(), newReturned, itemQty) -
          cumulativeShare(
              (item['net_total_micro'] as num).toInt(), returned, itemQty);
      final costShare = cumulativeShare(
              (item['cost_total_micro'] as num).toInt(), newReturned, itemQty) -
          cumulativeShare(
              (item['cost_total_micro'] as num).toInt(), returned, itemQty);
      resolvedReturns.add(_ResolvedReturn(
        item: item,
        serial: serial,
        quantity: quantity,
        valueMicro: valueShare,
        costMicro: costShare,
      ));
      valueTotal += valueShare;
      costTotal += costShare;
    }

    // المخزون أولاً: مرتجع البيع يعود بتكلفته الأصلية، ومرتجع الشراء يخرج
    // بالتكلفة الدفترية الحالية ويُسجل فرقه عن المسترد في حساب مستقل.
    var bookTotal = 0;
    for (final entry in resolvedReturns) {
      final item = entry.item;
      final productId = '${item['product_id']}';
      if (isSale) {
        if (entry.serial != null) {
          await _inventory.returnUnitInTxn(txn,
              serial: entry.serial!,
              source: 'sale_return',
              sourceId: returnId,
              note: note);
        } else {
          await _inventory.returnQuantityInTxn(txn,
              productId: productId,
              quantity: entry.quantity,
              originalUnitCost: 0,
              source: 'sale_return',
              sourceId: returnId,
              note: note,
              exactReturnedMicro: entry.costMicro);
        }
      } else {
        if (entry.serial != null) {
          final issue = await _inventory.reverseReceiptUnitInTxn(txn,
              serial: entry.serial!,
              source: 'purchase_return',
              sourceId: returnId,
              note: note);
          bookTotal += InventoryService.toMicro(issue.totalCost);
        } else {
          final issue = await _inventory.reverseReceiptQuantityInTxn(txn,
              productId: productId,
              quantity: entry.quantity,
              originalUnitCost: 0,
              source: 'purchase_return',
              sourceId: returnId,
              note: note,
              atBookCost: true);
          bookTotal += InventoryService.toMicro(issue.totalCost);
        }
      }
    }

    // تحديث الأصناف والرأس: يُسوَّى المتبقي أولاً ثم يُرد الفائض نقداً.
    for (final entry in resolvedReturns) {
      await txn.update(
        'inv_invoice_items',
        {'returned_quantity': ((entry.item['returned_quantity'] as num?) ?? 0) + entry.quantity},
        where: 'id = ?',
        whereArgs: [entry.item['id']],
      );
    }
    final oldTotal = (invoice['total_micro'] as num).toInt();
    final oldPaid = (invoice['paid_micro'] as num).toInt();
    final oldCost = (invoice['cost_micro'] as num).toInt();
    final oldProfit = (invoice['profit_micro'] as num).toInt();
    final newTotal = oldTotal - valueTotal;
    if (newTotal < 0) throw StateError('قيمة المرتجع أكبر من الفاتورة');
    final cashRefund = oldPaid > newTotal ? oldPaid - newTotal : 0;
    final newPaid = oldPaid - cashRefund;
    final newDue = newTotal - newPaid;
    await txn.update(
      'inv_invoices',
      {
        'total_micro': newTotal,
        'returned_total_micro':
            ((invoice['returned_total_micro'] as num?) ?? 0).toInt() + valueTotal,
        'returned_cost_micro':
            ((invoice['returned_cost_micro'] as num?) ?? 0).toInt() + costTotal,
        'paid_micro': newPaid,
        'due_micro': newDue,
        // التكلفة تنقص مع الإيراد دائماً؛ الأصل محفوظ في returned_cost_micro.
        'cost_micro': oldCost - costTotal,
        'profit_micro': isSale ? oldProfit - (valueTotal - costTotal) : oldProfit,
        'updated_at': stamp,
      },
      where: 'id = ?',
      whereArgs: [invoiceId],
    );
    await txn.insert('inv_invoice_returns', {
      'id': returnId,
      'invoice_id': invoiceId,
      'kind': isSale ? 'sale_return' : 'purchase_return',
      'total_micro': valueTotal,
      'cost_micro': isSale ? costTotal : bookTotal,
      'variance_micro': isSale ? 0 : valueTotal - bookTotal,
      'refund_micro': cashRefund,
      'op_id': opId,
      'note': note.trim().isEmpty ? null : note.trim(),
      'at': stamp,
    });
    for (final entry in resolvedReturns) {
      await txn.insert('inv_return_items', {
        'return_id': returnId,
        'invoice_item_id': entry.item['id'],
        'unit_id': (entry.item['unit_id'] ?? '').toString().isEmpty
            ? null
            : entry.item['unit_id'],
        'quantity': entry.quantity,
        'unit_price_micro': (entry.item['unit_price_micro'] as num).toInt(),
        'unit_cost_micro': (entry.item['unit_cost_micro'] as num).toInt(),
        'total_micro': entry.valueMicro,
        'cost_total_micro': entry.costMicro,
      });
    }
    if (cashRefund > 0) {
      await txn.insert('inv_invoice_payments', {
        'invoice_id': invoiceId,
        'amount_micro': -cashRefund,
        'account': account,
        'transaction_uid': '$opId:tx',
        'op_id': opId,
        'at': stamp,
        'note': 'رد مرتجع',
      });
      await session.ledger.insertEntry(
        rowUid: '$opId:tx',
        opId: opId,
        type: isSale
            ? TradeLedgerTypes.saleRefund
            : TradeLedgerTypes.purchaseRefund,
        amount: InventoryService.fromMicro(cashRefund),
        fundingAccount: account,
        category: 'trade',
        description: isSale ? 'رد مرتجع بيع' : 'مرتجع شراء مستلم',
        extras: {'invoiceId': invoiceId, 'returnId': returnId},
        occurredAt: _now(),
      );
    }
    return {
      'invoiceId': invoiceId,
      'returnId': returnId,
      'valueMicro': valueTotal,
      'costMicro': costTotal,
      'refundMicro': cashRefund,
      'varianceMicro': isSale ? 0 : valueTotal - bookTotal,
      'dueAfterMicro': newDue,
      'profitAfterMicro': isSale ? oldProfit - (valueTotal - costTotal) : oldProfit,
    };
  }

  // ───────── الدفعات اللاحقة ─────────

  Future<InvoiceOutcome> payInvoice({
    required String opId,
    required String invoiceId,
    required double amount,
    String account = 'cash',
    String note = '',
    String? businessKey,
  }) async {
    if (opId.trim().isEmpty) throw ArgumentError('معرّف العملية مطلوب');
    if (!_accounts.contains(account)) throw ArgumentError('حساب الدفع غير معروف');
    if (!(amount > 0)) throw ArgumentError('المبلغ يجب أن يكون أكبر من صفر');
    final outcome = await _operations.executeLocal(
      OperationRequest(
        opId: opId,
        kind: 'trade_payment',
        subjectId: invoiceId,
        amount: amount,
        businessKey: businessKey,
        payload: {'invoiceId': invoiceId, 'amount': amount, 'account': account},
      ),
      (session) => _applyPayment(
        session: session,
        opId: opId,
        invoiceId: invoiceId,
        amountMicro: InventoryService.toMicro(amount),
        account: account,
        note: note,
      ),
    );
    return _outcome(outcome, invoiceId);
  }

  Future<Map<String, dynamic>> _applyPayment({
    required FinancialWriteSession session,
    required String opId,
    required String invoiceId,
    required int amountMicro,
    required String account,
    required String note,
  }) async {
    final txn = session.operation;
    final stamp = _stamp;
    final rows = await txn.query('inv_invoices',
        where: 'id = ?', whereArgs: [invoiceId], limit: 1);
    if (rows.isEmpty) throw StateError('الفاتورة غير موجودة');
    final invoice = rows.first;
    if ('${invoice['status']}' != 'posted') throw StateError('الفاتورة ملغاة');
    final due = (invoice['due_micro'] as num).toInt();
    if (amountMicro > due) throw StateError('المبلغ أكبر من المتبقي');
    final isSale = '${invoice['kind']}' == 'sale';
    final newPaid = (invoice['paid_micro'] as num).toInt() + amountMicro;
    final newDue = due - amountMicro;
    final changed = await txn.update(
      'inv_invoices',
      {'paid_micro': newPaid, 'due_micro': newDue, 'updated_at': stamp},
      where: 'id = ? AND due_micro = ?',
      whereArgs: [invoiceId, due],
    );
    if (changed != 1) throw StateError('تغيّرت الفاتورة أثناء الدفع');
    await txn.insert('inv_invoice_payments', {
      'invoice_id': invoiceId,
      'amount_micro': amountMicro,
      'account': account,
      'transaction_uid': '$opId:tx',
      'op_id': opId,
      'at': stamp,
      'note': note.trim().isEmpty ? null : note.trim(),
    });
    await session.ledger.insertEntry(
      rowUid: '$opId:tx',
      opId: opId,
      type: isSale
          ? TradeLedgerTypes.receivableCollection
          : TradeLedgerTypes.payablePayment,
      amount: InventoryService.fromMicro(amountMicro),
      fundingAccount: account,
      category: 'trade',
      description: isSale ? 'تحصيل فاتورة بيع' : 'دفع فاتورة شراء',
      extras: {'invoiceId': invoiceId},
      occurredAt: _now(),
    );
    return {
      'invoiceId': invoiceId,
      'amountMicro': amountMicro,
      'dueAfterMicro': newDue,
      'paidAfterMicro': newPaid,
    };
  }

  // ───────── الاستعلام والملخص ─────────

  Future<Map<String, Object?>> invoice(String id) async {
    final rows = await db.query('inv_invoices',
        where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) throw StateError('الفاتورة غير موجودة');
    return rows.first;
  }

  Future<List<Map<String, Object?>>> invoiceItems(String invoiceId) =>
      db.query('inv_invoice_items',
          where: 'invoice_id = ?', whereArgs: [invoiceId], orderBy: 'line_no ASC');

  Future<List<Map<String, Object?>>> invoicePayments(String invoiceId) =>
      db.query('inv_invoice_payments',
          where: 'invoice_id = ?', whereArgs: [invoiceId], orderBy: 'id ASC');

  Future<List<Map<String, Object?>>> invoiceReturns(String invoiceId) =>
      db.query('inv_invoice_returns',
          where: 'invoice_id = ?', whereArgs: [invoiceId], orderBy: 'at ASC');

  Future<({int total, List<Map<String, Object?>> items})> invoices({
    String? kind,
    String? partyId,
    int limit = 50,
    int offset = 0,
  }) async {
    final where = <String>[
      if (kind != null) 'kind = ?',
      if (partyId != null) '(supplier_id = ? OR customer_id = ?)',
    ];
    final args = <Object?>[
      if (kind != null) kind,
      if (partyId != null) ...[partyId, partyId],
    ];
    final whereSql = where.isEmpty ? null : where.join(' AND ');
    final count = await db.rawQuery(
        'SELECT COUNT(*) AS n FROM inv_invoices${whereSql == null ? '' : ' WHERE $whereSql'}',
        args);
    final items = await db.query('inv_invoices',
        where: whereSql,
        whereArgs: args.isEmpty ? null : args,
        orderBy: 'created_at DESC, id DESC',
        limit: limit,
        offset: offset);
    return (
      total: ((count.first['n'] as num?) ?? 0).toInt(),
      items: items,
    );
  }

  /// ملخص التجارة: أرباحها منفصلة عن الاشتراكات، والنقد من حركات `trade_*`.
  Future<TradeSummary> tradeSummary() async {
    Future<int> scalar(String sql, [List<Object?> args = const []]) async {
      final rows = await db.rawQuery(sql, args);
      return ((rows.first.values.first as num?) ?? 0).toInt();
    }

    final salesTotal = await scalar(
        "SELECT COALESCE(SUM(total_micro), 0) FROM inv_invoices WHERE kind = 'sale' AND status = 'posted'");
    final salesCost = await scalar(
        "SELECT COALESCE(SUM(cost_micro), 0) FROM inv_invoices WHERE kind = 'sale' AND status = 'posted'");
    final salesProfit = await scalar(
        "SELECT COALESCE(SUM(profit_micro), 0) FROM inv_invoices WHERE kind = 'sale' AND status = 'posted'");
    final salesReturns = await scalar(
        "SELECT COALESCE(SUM(total_micro), 0) FROM inv_invoice_returns WHERE kind = 'sale_return'");
    final purchasesTotal = await scalar(
        "SELECT COALESCE(SUM(total_micro), 0) FROM inv_invoices WHERE kind = 'purchase' AND status = 'posted'");
    final purchaseReturns = await scalar(
        "SELECT COALESCE(SUM(total_micro), 0) FROM inv_invoice_returns WHERE kind = 'purchase_return'");
    final receivable = await scalar(
        "SELECT COALESCE(SUM(due_micro), 0) FROM inv_invoices WHERE kind = 'sale' AND status = 'posted'");
    final payable = await scalar(
        "SELECT COALESCE(SUM(due_micro), 0) FROM inv_invoices WHERE kind = 'purchase' AND status = 'posted'");
    // النقد من دفعات الفواتير نفسها بالميكرو الدقيق (تُكتب مع حركة السجل في
    // معاملة واحدة): دفعة موجبة = دفع الفاتورة، وسالبة = رد مرتجعها.
    Future<int> payments(String kind, String sign) => scalar(
        'SELECT COALESCE(SUM(ABS(p.amount_micro)), 0) FROM inv_invoice_payments p '
        'JOIN inv_invoices i ON i.id = p.invoice_id '
        'WHERE i.kind = ? AND p.amount_micro $sign 0',
        [kind]);
    final cashIn =
        await payments('sale', '>') + await payments('purchase', '<');
    final chargesPaid = await scalar(
        'SELECT COALESCE(SUM(amount_micro), 0) FROM inv_charge_payments');
    final cashOut = await payments('purchase', '>') +
        await payments('sale', '<') +
        chargesPaid;
    return TradeSummary(
      salesTotal: salesTotal,
      salesCost: salesCost,
      salesProfit: salesProfit,
      salesReturns: salesReturns,
      purchasesTotal: purchasesTotal,
      purchaseReturns: purchaseReturns,
      receivableOutstanding: receivable,
      payableOutstanding: payable,
      cashIn: cashIn,
      cashOut: cashOut,
      chargesPayable: await scalar(
          'SELECT COALESCE(SUM(due_micro), 0) FROM inv_invoice_charges'),
      returnVariance: await scalar(
          'SELECT COALESCE(SUM(variance_micro), 0) FROM inv_invoice_returns'),
    );
  }

  // ───────── الضمان ─────────

  /// فتح مطالبة ضمان على وحدة مسلسلة (اختياري: ربطها بفاتورة البيع).
  Future<Map<String, Object?>> openWarrantyClaim({
    required String id,
    required String serial,
    String? invoiceId,
    String note = '',
  }) =>
      UnitOfWork(db).run((txn) async {
        final unit = await _inventory.unitBySerialInTxn(txn, serial);
        // وحدة في المخزون = مطالبة على المورد؛ المُرجعة له لم تعد عندنا.
        if ('${unit['status']}' == 'returned') {
          throw StateError('الوحدة أُرجعت للمورد؛ لا مطالبة ضمان عليها');
        }
        if (invoiceId != null) {
          final linked = await txn.rawQuery(
              'SELECT 1 FROM inv_invoice_items x JOIN inv_invoices i '
              'ON i.id = x.invoice_id WHERE x.invoice_id = ? AND x.unit_id = ? '
              'LIMIT 1',
              [invoiceId, unit['id']]);
          if (linked.isEmpty) {
            throw StateError('الوحدة ليست ضمن الفاتورة المحددة');
          }
        }
        final open = await txn.query('inv_warranty_claims',
            where: "unit_id = ? AND status = 'open'",
            whereArgs: [unit['id']],
            limit: 1);
        if (open.isNotEmpty) throw StateError('للوحدة مطالبة ضمان مفتوحة');
        final stamp = _stamp;
        try {
          await txn.insert('inv_warranty_claims', {
            'id': id,
            'unit_id': unit['id'],
            'invoice_id': invoiceId,
            'status': 'open',
            'opened_at': stamp,
            'note': note.trim().isEmpty ? null : note.trim(),
            'revision': 0,
          });
        } on DatabaseException catch (error) {
          if (error.isUniqueConstraintError()) {
            throw StateError('مطالبة الضمان موجودة مسبقاً');
          }
          rethrow;
        }
        return (await txn.query('inv_warranty_claims',
                where: 'id = ?', whereArgs: [id], limit: 1))
            .first;
      });

  /// حسم مطالبة ضمان بقفل إصدار؛ الحالة النهائية لا تُغيَّر مرة أخرى.
  Future<Map<String, Object?>> resolveWarrantyClaim(
    String id, {
    required String status,
    required int expectedRevision,
    String note = '',
  }) =>
      UnitOfWork(db).run((txn) async {
        const allowed = {'repaired', 'replaced', 'refunded', 'rejected'};
        if (!allowed.contains(status)) {
          throw ArgumentError('حالة مطالبة غير معروفة');
        }
        final rows = await txn.query('inv_warranty_claims',
            where: 'id = ?', whereArgs: [id], limit: 1);
        if (rows.isEmpty) throw StateError('المطالبة غير موجودة');
        final row = rows.first;
        if ('${row['status']}' != 'open') {
          throw StateError('المطالبة محسومة مسبقاً');
        }
        final revision = (row['revision'] as num?)?.toInt() ?? 0;
        if (revision != expectedRevision) throw StateError('stale_revision');
        final changed = await txn.update(
          'inv_warranty_claims',
          {
            'status': status,
            'resolved_at': _stamp,
            if (note.trim().isNotEmpty) 'note': note.trim(),
            'revision': revision + 1,
          },
          where: "id = ? AND status = 'open' AND revision = ?",
          whereArgs: [id, revision],
        );
        if (changed != 1) throw StateError('تغيّرت المطالبة أثناء الحسم');
        return (await txn.query('inv_warranty_claims',
                where: 'id = ?', whereArgs: [id], limit: 1))
            .first;
      });

  Future<List<Map<String, Object?>>> warrantyClaims(
          {String? status, int limit = 100}) =>
      db.query('inv_warranty_claims',
          where: status == null ? null : 'status = ?',
          whereArgs: status == null ? null : [status],
          orderBy: 'opened_at DESC, id DESC',
          limit: limit);

  // ───────── أدوات حساب دقيقة ─────────

  /// توزيع [total] على [weights] بأعداد صحيحة: مجموع الناتج = total دائماً،
  /// والباقي يذهب لأصحاب أكبر كسر ثم للأقدم. لا يضيع ميكرو واحد.
  static List<int> allocate(int total, List<int> weights) {
    if (weights.isEmpty) return const [];
    if (total == 0) return List<int>.filled(weights.length, 0);
    if (total < 0) {
      return [for (final value in allocate(-total, weights)) -value];
    }
    final sum = weights.fold<int>(0, (a, b) => a + b);
    if (sum == 0) {
      final base = total ~/ weights.length;
      final remainder = total % weights.length;
      return [
        for (var i = 0; i < weights.length; i++) base + (i < remainder ? 1 : 0)
      ];
    }
    final shares = List<int>.filled(weights.length, 0);
    final remainders = <(int, int)>[];
    var assigned = 0;
    for (var i = 0; i < weights.length; i++) {
      final product = BigInt.from(total) * BigInt.from(weights[i]);
      final quotient = product ~/ BigInt.from(sum);
      shares[i] = quotient.toInt();
      assigned += shares[i];
      remainders.add(((product - quotient * BigInt.from(sum)).toInt(), i));
    }
    final left = total - assigned;
    remainders.sort((a, b) {
      final byRemainder = b.$1.compareTo(a.$1);
      return byRemainder != 0 ? byRemainder : a.$2.compareTo(b.$2);
    });
    for (var i = 0; i < left; i++) {
      shares[remainders[i].$2] += 1;
    }
    return shares;
  }

  /// الجزء التراكمي من [total] عند [part] من [whole] (أرضية).
  /// عند part == whole يعيد total بالضبط، فمجموع الفروق لا يفقد قيمة.
  static int cumulativeShare(int total, num part, num whole) {
    if (part <= 0) return 0;
    if (part >= whole) return total;
    if (part is int && whole is int) {
      return (BigInt.from(total) * BigInt.from(part) ~/ BigInt.from(whole))
          .toInt();
    }
    return (total * (part / whole)).floor();
  }

  InvoiceOutcome _outcome(OperationOutcome outcome, String invoiceId) =>
      InvoiceOutcome(
        opId: outcome.opId,
        invoiceId: outcome.result?['invoiceId']?.toString() ?? invoiceId,
        state: outcome.state,
        replayed: outcome.replayed,
        result: outcome.result,
      );
}

class _ResolvedLine {
  _ResolvedLine({
    required this.productId,
    required this.product,
    required this.quantity,
    required this.serials,
    required this.unitPriceMicro,
    required this.totalMicro,
  });

  final String productId;
  final Map<String, Object?> product;
  final double quantity;
  final List<SerialInput> serials;
  final int unitPriceMicro;
  final int totalMicro;
}

class _ResolvedItem {
  _ResolvedItem({
    required this.lineNo,
    required this.productId,
    required this.unitId,
    required this.quantity,
    required this.unitPriceMicro,
    required this.unitCostMicro,
    required this.lineDiscountMicro,
    required this.totalMicro,
    required this.netTotalMicro,
    required this.costTotalMicro,
  });

  int chargeMicro = 0;

  final int lineNo;
  final String productId;
  final String? unitId;
  final double quantity;
  final int unitPriceMicro;
  final int unitCostMicro;
  int lineDiscountMicro;
  final int totalMicro;
  int netTotalMicro;
  final int costTotalMicro;
}

class _ResolvedReturn {
  _ResolvedReturn({
    required this.item,
    required this.serial,
    required this.quantity,
    required this.valueMicro,
    required this.costMicro,
  });

  final Map<String, Object?> item;
  final String? serial;
  final double quantity;
  final int valueMicro;
  final int costMicro;
}
