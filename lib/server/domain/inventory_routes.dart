import '../../data/inventory/count_proposal_service.dart';
import '../../data/inventory/inventory_invoice_service.dart';
import '../../data/inventory/inventory_service.dart';
import '../../data/inventory/party_service.dart';
import '../api_server.dart';
import '../api_tokens.dart';
import '../permissions.dart';
import 'domain_support.dart';

Map<String, Object?> _productJson(Map<String, Object?> row) => {
      'id': row['id'],
      'name': row['name'],
      'category': row['category'],
      'barcode': row['barcode'],
      'unit': row['unit'],
      'salePrice': row['sale_price'],
      'trackSerials': ((row['track_serials'] as num?) ?? 0).toInt() == 1,
      'minStock': row['min_stock'],
      'warrantyDays': row['warranty_days'],
      'active': ((row['active'] as num?) ?? 1).toInt() == 1,
      'revision': row['revision'],
      'createdAt': row['created_at'],
      'updatedAt': row['updated_at'],
    };

int? _optionalWarrantyDays(Map<String, Object?> body) {
  final value = body['warrantyDays'];
  if (value == null) return null;
  if (value is! int || value < 0 || value > 3650) {
    throw ApiError.badRequest('الحقل "warrantyDays" يجب أن يكون بين 0 و3650');
  }
  return value;
}

Map<String, Object?> _partyJson(Map<String, Object?> row) => {
      'id': row['id'],
      'name': row['name'],
      'phone': row['phone'],
      'note': row['note'],
      'active': ((row['active'] as num?) ?? 1).toInt() == 1,
      'revision': row['revision'],
      'createdAt': row['created_at'],
      'updatedAt': row['updated_at'],
    };

/// المورّدون والعملاء بنفس العقد: قراءة، إنشاء بمعرّف حتمي، تعديل بقفل إصدار.
List<ApiRoute> _partyRoutes(
    DomainServices services, PartyKind kind, String collection) {
  PartyService parties() =>
      PartyService(db: services.db, now: services.clock);

  return [
    ApiRoute(
      method: 'GET',
      path: '/api/v1/inventory/$collection',
      permission: Permission.inventoryRead,
      handler: (ctx) async {
        final limit = queryInt(ctx, 'limit', fallback: 50, min: 1, max: 200);
        final offset =
            queryInt(ctx, 'offset', fallback: 0, min: 0, max: 1 << 30);
        final page = await parties().list(kind,
            query: ctx.query['q'] ?? '',
            includeInactive: ctx.query['all'] == '1',
            limit: limit,
            offset: offset);
        return ApiResult(200, {
          'items': [for (final row in page.items) _partyJson(row)],
          'total': page.total,
          'limit': limit,
          'offset': offset,
        });
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/inventory/$collection',
      permission: Permission.inventoryWrite,
      idempotent: true,
      handler: (ctx) async {
        final body = ctx.requireObjectBody();
        final name = ctx.requireString(body, 'name');
        final hash = await ApiTokens.hash(
            'milano-inventory-${kind.name}\n${ctx.requireAuth.deviceId}\n${requireIdempotencyKey(ctx)}');
        try {
          final row = await parties().create(
            kind,
            id: '${kind.name.substring(0, 3)}_${hash.substring(0, 16)}',
            name: name,
            phone: ctx.optionalString(body, 'phone'),
            note: ctx.optionalString(body, 'note'),
          );
          return ApiResult(201, _partyJson(row));
        } catch (error) {
          _inventoryError(error);
        }
      },
    ),
    ApiRoute(
      method: 'PATCH',
      path: '/api/v1/inventory/$collection/:id',
      permission: Permission.inventoryWrite,
      idempotent: true,
      handler: (ctx) async {
        final id = (ctx.pathParams['id'] ?? '').trim();
        if (id.isEmpty) throw ApiError.badRequest('المعرّف مطلوب');
        final body = ctx.requireObjectBody();
        final revision = body['expectedRevision'];
        if (revision is! int || revision < 0) {
          throw ApiError.badRequest(
              'الحقل "expectedRevision" مطلوب ويجب أن يكون رقماً غير سالب');
        }
        final active = body['active'];
        if (active != null && active is! bool) {
          throw ApiError.badRequest('الحقل "active" يجب أن يكون true أو false');
        }
        try {
          final row = await parties().update(
            kind,
            id,
            expectedRevision: revision,
            name: ctx.optionalString(body, 'name'),
            phone: ctx.optionalString(body, 'phone'),
            note: ctx.optionalString(body, 'note'),
            active: active as bool?,
          );
          return ApiResult(200, _partyJson(row));
        } catch (error) {
          _inventoryError(error);
        }
      },
    ),
  ];
}

/// الاستلام اليدوي (`/receipts`) لا يجوز أن يكرر استلام فاتورة شراء: فاتورة
/// الشراء تُدخل المخزون بنفسها داخل معاملتها الذرية (source=purchase_invoice).
/// نرفض المصدر المحجوز وأي sourceId يطابق فاتورة موجودة، فلا يُضاف الرصيد مرتين.
Future<void> assertManualReceiptAllowed(
    dynamic db, String source, String? sourceId) async {
  if (source == 'purchase_invoice') {
    throw ApiError.badRequest(
        'مصدر "purchase_invoice" محجوز: فاتورة الشراء تستلم مخزونها تلقائياً');
  }
  final id = (sourceId ?? '').trim();
  if (id.isEmpty) return;
  final rows = await db.query('inv_invoices',
      columns: ['id'], where: 'id = ?', whereArgs: [id], limit: 1) as List;
  if (rows.isNotEmpty) {
    throw ApiError.badRequest(
        'هذه الفاتورة استلمت مخزونها تلقائياً؛ لا يجوز استلامها يدوياً مرة ثانية');
  }
}

Map<String, Object?> _proposalJson(Map<String, Object?> r) => {
      'id': r['id'],
      'productId': r['product_id'],
      'countedQuantity': r['counted_quantity'],
      'recordedQuantity': r['recorded_quantity'],
      'unitCost': r['unit_cost'],
      'reason': r['reason'],
      'status': r['status'],
      'proposedBy': r['proposed_by'],
      'proposedAt': r['proposed_at'],
      'decidedBy': r['decided_by'],
      'decidedAt': r['decided_at'],
      'decisionNote': r['decision_note'],
    };

Map<String, Object?> _receiptJson(StockReceipt receipt) => {
      'quantity': receipt.quantity,
      'unitCost': receipt.unitCost,
      'extraCost': receipt.extraCost,
      'totalCost': receipt.totalCost,
      'avgCost': receipt.avgCost,
      'quantityAfter': receipt.quantityAfter,
    };

Map<String, Object?> _issueJson(StockIssue issue) => {
      'quantity': issue.quantity,
      'unitCost': issue.unitCost,
      'totalCost': issue.totalCost,
      'quantityAfter': issue.quantityAfter,
    };

Map<String, Object?> _invoiceJson(Map<String, Object?> row) => {
      'id': row['id'],
      'kind': row['kind'],
      'number': row['number'],
      'supplierId': row['supplier_id'],
      'customerId': row['customer_id'],
      'status': row['status'],
      'paymentType': row['payment_type'],
      'subtotalMicro': row['subtotal_micro'],
      'discountMicro': row['discount_micro'],
      'transportMicro': row['transport_micro'],
      'transportMode': row['transport_mode'],
      'allocationMethod': row['allocation_method'],
      'chargesMicro': row['charges_micro'],
      'totalMicro': row['total_micro'],
      'costMicro': row['cost_micro'],
      'profitMicro': row['profit_micro'],
      'returnedTotalMicro': row['returned_total_micro'],
      'returnedCostMicro': row['returned_cost_micro'],
      'paidMicro': row['paid_micro'],
      'dueMicro': row['due_micro'],
      'opId': row['op_id'],
      'note': row['note'],
      'createdAt': row['created_at'],
      'updatedAt': row['updated_at'],
    };

Map<String, Object?> _invoiceItemJson(Map<String, Object?> row) => {
      'id': row['id'],
      'invoiceId': row['invoice_id'],
      'lineNo': row['line_no'],
      'productId': row['product_id'],
      'unitId': row['unit_id'],
      'quantity': row['quantity'],
      'unitPriceMicro': row['unit_price_micro'],
      'unitCostMicro': row['unit_cost_micro'],
      'lineDiscountMicro': row['line_discount_micro'],
      'totalMicro': row['total_micro'],
      'netTotalMicro': row['net_total_micro'],
      'costTotalMicro': row['cost_total_micro'],
      'returnedQuantity': row['returned_quantity'],
    };

/// خطأ عملية فاتورة: أخطاء الإدخال/الحالة صريحة، وأخطاء العمليات المعروفة
/// تتحول بعقد الـAPI نفسه (تعارض تكرار، لقطة قديمة...).
Never _invoiceError(Object error) {
  if (error is ApiError) throw error;
  if (error is ArgumentError || error is StateError) {
    _inventoryError(error);
  }
  throw writeErrorToApi(error);
}

Map<String, Object?> _invoiceOutcomeJson(InvoiceOutcome outcome) {
  if (!outcome.committed) {
    throw ApiError(409, 'operation_pending',
        'الفاتورة لم تُعتمد بعد؛ لا تُعاد تلقائياً حتى تُحسم.');
  }
  return {
    'operationId': outcome.opId,
    'invoiceId': outcome.invoiceId,
    'state': outcome.state.name,
    'replayed': outcome.replayed,
    'result': outcome.result,
  };
}

List<InvoiceLineInput> _invoiceLines(Map<String, Object?> body) {
  final raw = body['items'] ?? body['lines'];
  if (raw is! List || raw.isEmpty) {
    throw ApiError.badRequest('الحقل "items" يجب أن يكون قائمة أصناف غير فارغة');
  }
  final lines = <InvoiceLineInput>[];
  for (final entry in raw) {
    if (entry is! Map) throw ApiError.badRequest('كل صنف يجب أن يكون كائناً');
    final item = Map<String, Object?>.from(entry);
    final serialsRaw = item['serials'];
    final serials = <SerialInput>[];
    if (serialsRaw != null) {
      if (serialsRaw is! List) {
        throw ApiError.badRequest('الحقل "serials" يجب أن يكون قائمة');
      }
      for (final serial in serialsRaw) {
        if (serial is Map) {
          final value = '${serial['serial'] ?? ''}'.trim();
          if (value.isEmpty) throw ApiError.badRequest('السيريال مطلوب');
          final mac = '${serial['mac'] ?? ''}'.trim();
          serials.add(SerialInput(value, mac: mac.isEmpty ? null : mac));
        } else {
          final value = '$serial'.trim();
          if (value.isEmpty) throw ApiError.badRequest('السيريال مطلوب');
          serials.add(SerialInput(value));
        }
      }
    }
    lines.add(InvoiceLineInput(
      productId: '${item['productId'] ?? ''}'.trim(),
      quantity: optionalAmount(item, 'quantity'),
      unitPrice: optionalAmount(item, 'unitPrice') ?? 0,
      lineDiscount: optionalAmount(item, 'lineDiscount') ?? 0,
      serials: serials,
      weight: optionalAmount(item, 'weight'),
      chargeShare: optionalAmount(item, 'chargeShare'),
    ));
  }
  return lines;
}

List<InvoiceChargeInput> _invoiceCharges(Map<String, Object?> body) {
  final raw = body['charges'];
  if (raw == null) return const [];
  if (raw is! List || raw.length > 20) {
    throw ApiError.badRequest('الحقل "charges" يجب أن يكون قائمة (حتى 20)');
  }
  return [
    for (final entry in raw)
      if (entry is Map)
        InvoiceChargeInput(
          kind: '${entry['kind'] ?? ''}',
          amount: optionalAmount(Map<String, Object?>.from(entry), 'amount') ??
              (throw ApiError.badRequest('مبلغ التكلفة مطلوب')),
          payment: '${entry['payment'] ?? 'cash'}',
          account: '${entry['account'] ?? 'cash'}',
          payee: entry['payee']?.toString(),
          note: entry['note']?.toString(),
        )
      else
        throw ApiError.badRequest('كل تكلفة يجب أن تكون كائناً'),
  ];
}

List<ReturnLineInput> _returnLines(Map<String, Object?> body) {
  final raw = body['items'];
  if (raw is! List || raw.isEmpty) {
    throw ApiError.badRequest('الحقل "items" يجب أن يكون قائمة أصناف غير فارغة');
  }
  final lines = <ReturnLineInput>[];
  for (final entry in raw) {
    if (entry is! Map) throw ApiError.badRequest('كل صنف يجب أن يكون كائناً');
    final item = Map<String, Object?>.from(entry);
    final id = item['invoiceItemId'];
    if (id is! int || id <= 0) {
      throw ApiError.badRequest('الحقل "invoiceItemId" مطلوب');
    }
    final serial = '${item['serial'] ?? ''}'.trim();
    lines.add(ReturnLineInput(
      invoiceItemId: id,
      quantity: optionalAmount(item, 'quantity'),
      serial: serial.isEmpty ? null : serial,
    ));
  }
  return lines;
}

/// يحوّل أخطاء خدمة المخزون المعروفة إلى أخطاء API صريحة.
Never _inventoryError(Object error) {
  if (error is ArgumentError) {
    final name = error.name;
    throw ApiError.badRequest(
        name == null ? 'قيمة غير صالحة في الطلب' : 'قيمة غير صالحة: $name');
  }
  if (error is StateError) {
    throw ApiError(409, 'inventory_conflict', '${error.message}');
  }
  throw error;
}

/// مسارات CS6 الأساسية: المنتجات، الأرصدة، الاستلام/الإخراج/المرتجع/الجرد،
/// الوحدات المسلسلة، والحركات. لا واجهات ولا تصاميم جديدة هنا.
List<ApiRoute> inventoryRoutes(DomainServices services) {
  InventoryService inventory() =>
      InventoryService(db: services.db, now: services.clock);

  InventoryInvoiceService invoices() =>
      InventoryInvoiceService(db: services.db, now: services.clock);

  return [
    ..._partyRoutes(services, PartyKind.supplier, 'suppliers'),
    ..._partyRoutes(services, PartyKind.customer, 'customers'),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/inventory/invoices/:id/charges',
      permission: Permission.inventoryRead,
      handler: (ctx) async {
        final rows = await invoices()
            .invoiceCharges((ctx.pathParams['id'] ?? '').trim());
        return ApiResult(200, {
          'items': [
            for (final row in rows)
              {
                'id': row['id'],
                'kind': row['kind'],
                'amountMicro': row['amount_micro'],
                'payment': row['payment'],
                'payee': row['payee'],
                'paidMicro': row['paid_micro'],
                'dueMicro': row['due_micro'],
              }
          ],
        });
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/inventory/charges/:id/payments',
      permission: Permission.inventoryWrite,
      idempotent: true,
      handler: (ctx) async {
        final body = ctx.requireObjectBody();
        final amount = optionalAmount(body, 'amount');
        if (amount == null) throw ApiError.badRequest('الحقل "amount" مطلوب');
        try {
          final outcome = await invoices().payCharge(
            opId: await ApiOperationId.derive(
                deviceId: ctx.requireAuth.deviceId,
                idempotencyKey: requireIdempotencyKey(ctx)),
            chargeId: (ctx.pathParams['id'] ?? '').trim(),
            amount: amount,
            account: ctx.optionalString(body, 'account') ?? 'cash',
          );
          return ApiResult(200, _invoiceOutcomeJson(outcome));
        } catch (error) {
          _invoiceError(error);
        }
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/inventory/products',
      permission: Permission.inventoryRead,
      handler: (ctx) async {
        final limit = queryInt(ctx, 'limit', fallback: 50, min: 1, max: 200);
        final offset = queryInt(ctx, 'offset', fallback: 0, min: 0, max: 1 << 30);
        final page =
            await inventory().products(query: ctx.query['q'] ?? '', limit: limit, offset: offset);
        return ApiResult(200, {
          'items': [for (final row in page.items) _productJson(row)],
          'total': page.total,
          'limit': limit,
          'offset': offset,
        });
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/inventory/products',
      permission: Permission.inventoryWrite,
      idempotent: true,
      handler: (ctx) async {
        final body = ctx.requireObjectBody();
        final name = ctx.requireString(body, 'name');
        final trackRaw = body['trackSerials'];
        if (trackRaw != null && trackRaw is! bool) {
          throw ApiError.badRequest(
              'الحقل "trackSerials" يجب أن يكون true أو false');
        }
        final salePrice =
            optionalAmount(body, 'salePrice') ?? 0;
        final minStock = optionalAmount(body, 'minStock') ?? 0;
        // معرّف حتمي من (الجهاز، مفتاح التكرار): نفس الطلب لا ينشئ منتجين.
        final id = ctx.optionalString(body, 'id')?.trim().isNotEmpty == true
            ? ctx.optionalString(body, 'id')!.trim()
            : 'prd_${(await ApiTokens.hash('milano-inventory-product\n${ctx.requireAuth.deviceId}\n${requireIdempotencyKey(ctx)}')).substring(0, 16)}';
        try {
          final row = await inventory().createProduct(
            id: id,
            name: name,
            category: ctx.optionalString(body, 'category'),
            barcode: ctx.optionalString(body, 'barcode'),
            unit: ctx.optionalString(body, 'unit') ?? 'piece',
            salePrice: salePrice,
            trackSerials: trackRaw == true,
            minStock: minStock,
            warrantyDays: _optionalWarrantyDays(body) ?? 0,
          );
          return ApiResult(201, _productJson(row));
        } catch (error) {
          _inventoryError(error);
        }
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/inventory/products/:id',
      permission: Permission.inventoryRead,
      handler: (ctx) async {
        final id = (ctx.pathParams['id'] ?? '').trim();
        if (id.isEmpty) throw ApiError.badRequest('معرّف المنتج مطلوب');
        try {
          final row = await inventory().product(id);
          final stock = await inventory().stockOf(id);
          return ApiResult(200, {
            'product': _productJson(row),
            'stock': {
              'quantity': stock.quantity,
              'avgCost': stock.avgCost,
            },
          });
        } catch (error) {
          _inventoryError(error);
        }
      },
    ),
    ApiRoute(
      method: 'PATCH',
      path: '/api/v1/inventory/products/:id',
      permission: Permission.inventoryWrite,
      idempotent: true,
      handler: (ctx) async {
        final id = (ctx.pathParams['id'] ?? '').trim();
        if (id.isEmpty) throw ApiError.badRequest('معرّف المنتج مطلوب');
        final body = ctx.requireObjectBody();
        final revision = body['expectedRevision'];
        if (revision is! int || revision < 0) {
          throw ApiError.badRequest(
              'الحقل "expectedRevision" مطلوب ويجب أن يكون رقماً غير سالب');
        }
        final trackRaw = body['trackSerials'];
        if (trackRaw != null && trackRaw is! bool) {
          throw ApiError.badRequest(
              'الحقل "trackSerials" يجب أن يكون true أو false');
        }
        final activeRaw = body['active'];
        if (activeRaw != null && activeRaw is! bool) {
          throw ApiError.badRequest('الحقل "active" يجب أن يكون true أو false');
        }
        try {
          final row = await inventory().updateProduct(
            id,
            expectedRevision: revision,
            name: ctx.optionalString(body, 'name'),
            category: ctx.optionalString(body, 'category'),
            barcode: ctx.optionalString(body, 'barcode'),
            salePrice: optionalAmount(body, 'salePrice'),
            minStock: optionalAmount(body, 'minStock'),
            active: activeRaw as bool?,
            trackSerials: trackRaw as bool?,
            warrantyDays: _optionalWarrantyDays(body),
          );
          return ApiResult(200, _productJson(row));
        } catch (error) {
          _inventoryError(error);
        }
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/inventory/stock',
      permission: Permission.inventoryRead,
      handler: (ctx) async {
        final limit = queryInt(ctx, 'limit', fallback: 100, min: 1, max: 500);
        final offset = queryInt(ctx, 'offset', fallback: 0, min: 0, max: 1 << 30);
        final rows = await inventory().stockPage(limit: limit, offset: offset);
        return ApiResult(200, {
          'limit': limit,
          'offset': offset,
          'items': [
            for (final row in rows)
              {
                'productId': row['product_id'],
                'name': row['name'],
                'category': row['category'],
                'unit': row['unit'],
                'trackSerials': ((row['track_serials'] as num?) ?? 0).toInt() == 1,
                'quantity': row['quantity'],
                'avgCost': InventoryService.fromMicro(
                    ((row['avg_cost_micro'] as num?) ?? 0).toInt()),
                'updatedAt': row['updated_at'],
              }
          ],
        });
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/inventory/receipts',
      permission: Permission.inventoryWrite,
      idempotent: true,
      handler: (ctx) async {
        final body = ctx.requireObjectBody();
        final productId = ctx.requireString(body, 'productId');
        final source = ctx.optionalString(body, 'source') ?? 'api';
        final sourceId = ctx.optionalString(body, 'sourceId');
        final note = ctx.optionalString(body, 'note');
        final extraCost = optionalAmount(body, 'extraCost') ?? 0;
        final serialsRaw = body['serials'];
        await assertManualReceiptAllowed(services.db, source, sourceId);
        try {
          if (serialsRaw != null) {
            if (serialsRaw is! List || serialsRaw.isEmpty) {
              throw ApiError.badRequest(
                  'الحقل "serials" يجب أن يكون قائمة غير فارغة');
            }
            final units = <({String serial, String? mac})>[];
            for (final item in serialsRaw) {
              if (item is! Map) {
                throw ApiError.badRequest('كل وحدة يجب أن تكون كائناً');
              }
              final serial = '${item['serial'] ?? ''}'.trim();
              if (serial.isEmpty) {
                throw ApiError.badRequest('سيريال الوحدة مطلوب');
              }
              units.add((
                serial: serial,
                mac: '${item['mac'] ?? ''}'.trim().isEmpty
                    ? null
                    : '${item['mac']}'.trim(),
              ));
            }
            final receipts = await inventory().receiveSerializedUnits(
              productId: productId,
              units: units,
              unitCost: requireAmount(body, 'unitCost', allowZero: true),
              extraCost: extraCost,
              source: source,
              sourceId: sourceId,
              note: note,
            );
            return ApiResult(200, {
              'items': [for (final receipt in receipts) _receiptJson(receipt)],
            });
          }
          final receipt = await inventory().receiveStock(
            productId: productId,
            quantity: requireAmount(body, 'quantity'),
            unitCost: requireAmount(body, 'unitCost', allowZero: true),
            extraCost: extraCost,
            source: source,
            sourceId: sourceId,
            note: note,
          );
          return ApiResult(200, _receiptJson(receipt));
        } catch (error) {
          _inventoryError(error);
        }
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/inventory/issues',
      permission: Permission.inventoryWrite,
      idempotent: true,
      handler: (ctx) async {
        final body = ctx.requireObjectBody();
        final source = ctx.optionalString(body, 'source') ?? 'api';
        final sourceId = ctx.optionalString(body, 'sourceId');
        final note = ctx.optionalString(body, 'note');
        final serial = ctx.optionalString(body, 'serial');
        try {
          final issue = serial != null && serial.trim().isNotEmpty
              ? await inventory().sellUnit(
                  serial: serial, source: source, sourceId: sourceId, note: note)
              : await inventory().issueStock(
                  productId: ctx.requireString(body, 'productId'),
                  quantity: requireAmount(body, 'quantity'),
                  source: source,
                  sourceId: sourceId,
                  note: note);
          return ApiResult(200, _issueJson(issue));
        } catch (error) {
          _inventoryError(error);
        }
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/inventory/returns',
      permission: Permission.inventoryWrite,
      idempotent: true,
      handler: (ctx) async {
        final body = ctx.requireObjectBody();
        final source = ctx.optionalString(body, 'source') ?? 'api_return';
        final sourceId = ctx.optionalString(body, 'sourceId');
        final note = ctx.optionalString(body, 'note');
        final serial = ctx.optionalString(body, 'serial');
        try {
          final receipt = serial != null && serial.trim().isNotEmpty
              ? await inventory().returnUnit(
                  serial: serial, source: source, sourceId: sourceId, note: note)
              : await inventory().returnQuantity(
                  productId: ctx.requireString(body, 'productId'),
                  quantity: requireAmount(body, 'quantity'),
                  originalUnitCost:
                      requireAmount(body, 'originalUnitCost', allowZero: true),
                  source: source,
                  sourceId: sourceId,
                  note: note);
          return ApiResult(200, _receiptJson(receipt));
        } catch (error) {
          _inventoryError(error);
        }
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/inventory/counts',
      // التسجيل يكفيه inventory.count؛ التسوية الفعلية على الرصيد تتطلب inventory.adjust
      // (يُفحص هنا على السيرفر): من لا يملكها يُسجَّل له مقترح بانتظار الاعتماد فقط.
      permission: Permission.inventoryCount,
      idempotent: true,
      handler: (ctx) async {
        final body = ctx.requireObjectBody();
        final counted = body['countedQuantity'];
        if (counted is! num || counted < 0) {
          throw ApiError.badRequest(
              'الحقل "countedQuantity" مطلوب ويجب أن يكون رقماً غير سالب');
        }
        final unitCost = optionalAmount(body, 'unitCost');
        // سبب الجرد إلزامي؛ المنفذ يُسجَّل.
        final reason = ctx.requireString(body, 'note');
        final auth = ctx.requireAuth;
        try {
          if (!auth.can(Permission.inventoryAdjust)) {
            final opId = await ApiOperationId.derive(
                deviceId: auth.deviceId, idempotencyKey: requireIdempotencyKey(ctx));
            final row = await CountProposalService(db: services.db, now: services.clock).propose(
              id: 'cp_$opId',
              productId: ctx.requireString(body, 'productId'),
              countedQuantity: counted.toDouble(),
              unitCost: unitCost,
              reason: reason,
              by: auth.deviceId,
            );
            return ApiResult(202, {'status': 'pending_approval', 'proposal': _proposalJson(row)});
          }
          final result = await inventory().countAdjustment(
            productId: ctx.requireString(body, 'productId'),
            countedQuantity: counted.toDouble(),
            unitCost: unitCost,
            source: ctx.optionalString(body, 'source') ?? 'count',
            sourceId: ctx.optionalString(body, 'sourceId'),
            note: reason,
          );
          return ApiResult(200, {
            'difference': result.difference,
            'avgCost': result.avgCost,
            'quantityAfter': result.quantityAfter,
          });
        } catch (error) {
          _inventoryError(error);
        }
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/inventory/counts/proposals',
      permission: Permission.inventoryRead,
      handler: (ctx) async {
        final status = (ctx.query['status'] ?? '').trim();
        final rows = await CountProposalService(db: services.db, now: services.clock)
            .list(status: status.isEmpty ? null : status);
        return ApiResult(200, {'items': [for (final r in rows) _proposalJson(r)]});
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/inventory/counts/proposals/:id/decision',
      // اعتماد التسوية صلاحية منفصلة تُفحص على السيرفر.
      permission: Permission.inventoryAdjust,
      idempotent: true,
      handler: (ctx) async {
        final body = ctx.requireObjectBody();
        final approve = body['approve'];
        if (approve is! bool) throw ApiError.badRequest('الحقل "approve" مطلوب (true/false)');
        try {
          final row = await CountProposalService(db: services.db, now: services.clock).decide(
            id: (ctx.pathParams['id'] ?? '').trim(),
            approve: approve,
            by: ctx.requireAuth.deviceId,
            note: ctx.optionalString(body, 'note') ?? '',
          );
          return ApiResult(200, {'proposal': _proposalJson(row)});
        } catch (error) {
          _inventoryError(error);
        }
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/inventory/units',
      permission: Permission.inventoryRead,
      handler: (ctx) async {
        final limit = queryInt(ctx, 'limit', fallback: 100, min: 1, max: 500);
        final rows = await inventory().units(
          productId: (ctx.query['productId'] ?? '').trim().isEmpty
              ? null
              : ctx.query['productId']!.trim(),
          status: (ctx.query['status'] ?? '').trim().isEmpty
              ? null
              : ctx.query['status']!.trim(),
          query: ctx.query['q'],
          limit: limit,
        );
        return ApiResult(200, {
          'items': [
            for (final row in rows)
              {
                'id': row['id'],
                'productId': row['product_id'],
                'serial': row['serial'],
                'mac': row['mac'],
                'unitCost': InventoryService.fromMicro(
                    ((row['unit_cost_micro'] as num?) ?? 0).toInt()),
                'status': row['status'],
                'warrantyStart': row['warranty_start'],
                'warrantyEnd': row['warranty_end'],
                'revision': row['revision'],
              }
          ],
        });
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/inventory/movements',
      permission: Permission.inventoryRead,
      handler: (ctx) async {
        final productId = (ctx.query['productId'] ?? '').trim();
        if (productId.isEmpty) {
          throw ApiError.badRequest('الاستعلام "productId" مطلوب');
        }
        final limit = queryInt(ctx, 'limit', fallback: 100, min: 1, max: 500);
        final rows = await inventory().movements(productId, limit: limit);
        return ApiResult(200, {
          'items': [
            for (final row in rows)
              {
                'id': row['id'],
                'productId': row['product_id'],
                'unitId': row['unit_id'],
                'kind': row['kind'],
                'quantity': row['quantity'],
                'unitCost': row['unit_cost_micro'] == null
                    ? null
                    : InventoryService.fromMicro(
                        (row['unit_cost_micro'] as num).toInt()),
                'totalCost': row['total_cost_micro'] == null
                    ? null
                    : InventoryService.fromMicro(
                        (row['total_cost_micro'] as num).toInt()),
                'source': row['source'],
                'sourceId': row['source_id'],
                'at': row['at'],
                'note': row['note'],
              }
          ],
        });
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/inventory/cost-history',
      permission: Permission.inventoryRead,
      handler: (ctx) async {
        final productId = (ctx.query['productId'] ?? '').trim();
        if (productId.isEmpty) {
          throw ApiError.badRequest('الاستعلام "productId" مطلوب');
        }
        final limit = queryInt(ctx, 'limit', fallback: 100, min: 1, max: 500);
        final rows = await inventory().costHistory(productId, limit: limit);
        return ApiResult(200, {
          'items': [
            for (final row in rows)
              {
                'id': row['id'],
                'productId': row['product_id'],
                'unitId': row['unit_id'],
                'quantity': row['quantity'],
                'unitCost': InventoryService.fromMicro(
                    ((row['unit_cost_micro'] as num?) ?? 0).toInt()),
                'avgAfter': InventoryService.fromMicro(
                    ((row['avg_after_micro'] as num?) ?? 0).toInt()),
                'qtyAfter': row['qty_after'],
                'source': row['source'],
                'sourceId': row['source_id'],
                'at': row['at'],
              }
          ],
        });
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/inventory/trade-summary',
      permission: Permission.inventoryRead,
      handler: (ctx) async => ApiResult(200, (await invoices().tradeSummary()).toJson()),
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/inventory/purchase-invoices',
      permission: Permission.inventoryWrite,
      idempotent: true,
      handler: (ctx) async {
        final body = ctx.requireObjectBody();
        final opId = await ApiOperationId.derive(
            deviceId: ctx.requireAuth.deviceId,
            idempotencyKey: requireIdempotencyKey(ctx));
        try {
          final outcome = await invoices().createPurchaseInvoice(
            opId: opId,
            id: ctx.optionalString(body, 'id'),
            supplierId: ctx.optionalString(body, 'supplierId'),
            transportMode: ctx.optionalString(body, 'transportMode'),
            charges: _invoiceCharges(body),
            allocation: ctx.optionalString(body, 'allocation') ?? 'value',
            paymentType: ctx.optionalString(body, 'paymentType') ?? 'cash',
            paidAmount: optionalAmount(body, 'paidAmount') ?? 0,
            account: ctx.optionalString(body, 'account') ?? 'cash',
            discount: optionalAmount(body, 'discount') ?? 0,
            transport: optionalAmount(body, 'transport') ?? 0,
            lines: _invoiceLines(body),
            note: ctx.optionalString(body, 'note') ?? '',
          );
          return ApiResult(201, _invoiceOutcomeJson(outcome));
        } catch (error) {
          _invoiceError(error);
        }
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/inventory/sale-invoices',
      permission: Permission.inventoryWrite,
      idempotent: true,
      handler: (ctx) async {
        final body = ctx.requireObjectBody();
        final opId = await ApiOperationId.derive(
            deviceId: ctx.requireAuth.deviceId,
            idempotencyKey: requireIdempotencyKey(ctx));
        try {
          final outcome = await invoices().createSaleInvoice(
            opId: opId,
            id: ctx.optionalString(body, 'id'),
            customerId: ctx.optionalString(body, 'customerId'),
            paymentType: ctx.optionalString(body, 'paymentType') ?? 'cash',
            paidAmount: optionalAmount(body, 'paidAmount') ?? 0,
            account: ctx.optionalString(body, 'account') ?? 'cash',
            discount: optionalAmount(body, 'discount') ?? 0,
            transport: optionalAmount(body, 'transport') ?? 0,
            lines: _invoiceLines(body),
            note: ctx.optionalString(body, 'note') ?? '',
          );
          return ApiResult(201, _invoiceOutcomeJson(outcome));
        } catch (error) {
          _invoiceError(error);
        }
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/inventory/invoices',
      permission: Permission.inventoryRead,
      handler: (ctx) async {
        final limit = queryInt(ctx, 'limit', fallback: 50, min: 1, max: 200);
        final offset = queryInt(ctx, 'offset', fallback: 0, min: 0, max: 1 << 30);
        final kind = (ctx.query['kind'] ?? '').trim();
        final page = await invoices().invoices(
            kind: kind.isEmpty ? null : kind, limit: limit, offset: offset);
        return ApiResult(200, {
          'items': [for (final row in page.items) _invoiceJson(row)],
          'total': page.total,
          'limit': limit,
          'offset': offset,
        });
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/inventory/invoices/:id',
      permission: Permission.inventoryRead,
      handler: (ctx) async {
        final id = (ctx.pathParams['id'] ?? '').trim();
        if (id.isEmpty) throw ApiError.badRequest('معرّف الفاتورة مطلوب');
        try {
          final row = await invoices().invoice(id);
          return ApiResult(200, {
            'invoice': _invoiceJson(row),
            'items': [
              for (final item in await invoices().invoiceItems(id))
                _invoiceItemJson(item)
            ],
            'payments': await invoices().invoicePayments(id),
            'returns': await invoices().invoiceReturns(id),
          });
        } catch (error) {
          _invoiceError(error);
        }
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/inventory/invoices/:id/returns',
      permission: Permission.inventoryWrite,
      idempotent: true,
      handler: (ctx) async {
        final id = (ctx.pathParams['id'] ?? '').trim();
        if (id.isEmpty) throw ApiError.badRequest('معرّف الفاتورة مطلوب');
        final body = ctx.requireObjectBody();
        final opId = await ApiOperationId.derive(
            deviceId: ctx.requireAuth.deviceId,
            idempotencyKey: requireIdempotencyKey(ctx));
        try {
          final outcome = await invoices().returnInvoiceItems(
            opId: opId,
            invoiceId: id,
            lines: _returnLines(body),
            account: ctx.optionalString(body, 'account') ?? 'cash',
            note: ctx.optionalString(body, 'note') ?? '',
          );
          return ApiResult(200, _invoiceOutcomeJson(outcome));
        } catch (error) {
          _invoiceError(error);
        }
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/inventory/invoices/:id/payments',
      permission: Permission.inventoryWrite,
      idempotent: true,
      handler: (ctx) async {
        final id = (ctx.pathParams['id'] ?? '').trim();
        if (id.isEmpty) throw ApiError.badRequest('معرّف الفاتورة مطلوب');
        final body = ctx.requireObjectBody();
        final opId = await ApiOperationId.derive(
            deviceId: ctx.requireAuth.deviceId,
            idempotencyKey: requireIdempotencyKey(ctx));
        try {
          final outcome = await invoices().payInvoice(
            opId: opId,
            invoiceId: id,
            amount: requireAmount(body, 'amount'),
            account: ctx.optionalString(body, 'account') ?? 'cash',
            note: ctx.optionalString(body, 'note') ?? '',
          );
          return ApiResult(200, _invoiceOutcomeJson(outcome));
        } catch (error) {
          _invoiceError(error);
        }
      },
    ),
    ApiRoute(
      method: 'GET',
      path: '/api/v1/inventory/warranty-claims',
      permission: Permission.inventoryRead,
      handler: (ctx) async {
        final status = (ctx.query['status'] ?? '').trim();
        final limit = queryInt(ctx, 'limit', fallback: 100, min: 1, max: 500);
        final rows = await invoices()
            .warrantyClaims(status: status.isEmpty ? null : status, limit: limit);
        return ApiResult(200, {
          'items': [
            for (final row in rows)
              {
                'id': row['id'],
                'unitId': row['unit_id'],
                'invoiceId': row['invoice_id'],
                'status': row['status'],
                'openedAt': row['opened_at'],
                'resolvedAt': row['resolved_at'],
                'note': row['note'],
                'revision': row['revision'],
              }
          ],
        });
      },
    ),
    ApiRoute(
      method: 'POST',
      path: '/api/v1/inventory/warranty-claims',
      permission: Permission.inventoryWrite,
      idempotent: true,
      handler: (ctx) async {
        final body = ctx.requireObjectBody();
        final serial = ctx.requireString(body, 'serial');
        final id = ctx.optionalString(body, 'id')?.trim().isNotEmpty == true
            ? ctx.optionalString(body, 'id')!.trim()
            : 'wc_${(await ApiTokens.hash('milano-warranty-claim\n${ctx.requireAuth.deviceId}\n${requireIdempotencyKey(ctx)}')).substring(0, 16)}';
        try {
          final row = await invoices().openWarrantyClaim(
            id: id,
            serial: serial,
            invoiceId: ctx.optionalString(body, 'invoiceId'),
            note: ctx.optionalString(body, 'note') ?? '',
          );
          return ApiResult(201, {
            'id': row['id'],
            'unitId': row['unit_id'],
            'status': row['status'],
            'revision': row['revision'],
          });
        } catch (error) {
          _invoiceError(error);
        }
      },
    ),
    ApiRoute(
      method: 'PATCH',
      path: '/api/v1/inventory/warranty-claims/:id',
      permission: Permission.inventoryWrite,
      idempotent: true,
      handler: (ctx) async {
        final id = (ctx.pathParams['id'] ?? '').trim();
        if (id.isEmpty) throw ApiError.badRequest('معرّف المطالبة مطلوب');
        final body = ctx.requireObjectBody();
        final status = ctx.requireString(body, 'status');
        final revision = body['expectedRevision'];
        if (revision is! int || revision < 0) {
          throw ApiError.badRequest(
              'الحقل "expectedRevision" مطلوب ويجب أن يكون رقماً غير سالب');
        }
        try {
          final row = await invoices().resolveWarrantyClaim(
            id,
            status: status,
            expectedRevision: revision,
            note: ctx.optionalString(body, 'note') ?? '',
          );
          return ApiResult(200, {
            'id': row['id'],
            'status': row['status'],
            'revision': row['revision'],
            'resolvedAt': row['resolved_at'],
          });
        } catch (error) {
          _invoiceError(error);
        }
      },
    ),
  ];
}
