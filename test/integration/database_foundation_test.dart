// M1: أساس قاعدة البيانات العلائقية — تهيئة، مخطط، مفاتيح أجنبية، معاملات،
// اتصالات مستقلة، وحارس تكرار العمليات.
//
// يتطلب sqflite_common_ffi (الـ gate يضيفه مؤقتاً كما في اختبارات التكامل).
@Tags(['integration'])
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/db/database.dart';
import 'package:wakeel_app/data/db/migration_catalog.dart';
import 'package:wakeel_app/data/db/migration_runner.dart';
import 'package:wakeel_app/data/db/unit_of_work.dart';
import 'package:wakeel_app/data/schema/field_ownership.dart';

const _expectedTables = {
  'api_audit_log',
  'push_tokens',
  'push_queue',
  'push_disabled',
  'backup_protected',
  'api_devices',
  'api_idempotency',
  'api_identity',
  'api_pairing_codes',
  'api_device_credentials',
  'api_sessions',
  'app_documents',
  'audit_corrections',
  'backup_history',
  'backup_queue',
  'cache_entries',
  'closed_period_debtors',
  'closed_period_uids',
  'closed_periods',
  'db_meta',
  'debt_basis',
  'debt_intents',
  'debt_merge_policy',
  'debt_mirror',
  'debt_operations',
  'debt_service_exceptions',
  'deleted_operation_ids',
  'deleted_operations',
  'expenses',
  'external_activation_snapshot',
  'external_activations',
  'finance_reset_history',
  'import_quarantine',
  'import_runs',
  'inv_cost_history',
  'inv_customers',
  'inv_invoice_items',
  'inv_invoice_payments',
  'inv_invoice_returns',
  'inv_invoice_charges',
  'inv_charge_payments',
  'inv_count_proposals',
  'inv_invoices',
  'inv_movements',
  'inv_products',
  'inv_return_items',
  'inv_stock',
  'inv_suppliers',
  'inv_units',
  'inv_warranty_claims',
  'legacy_unknown_fields',
  'merge_conflicts',
  'network_fats',
  'notification_log',
  'notification_seen',
  'ont_archived_devices',
  'ont_latest',
  'ont_readings',
  'ont_tried',
  'operation_conflicts',
  'operation_events',
  'operations',
  'owner_documents',
  'owner_entries',
  'payments',
  'portal_subscriptions',
  'rebates',
  'reconciliation_rows',
  'restore_history',
  'settings',
  'subscriber_network',
  'subscribers',
  'suspended_subscriptions',
  'transactions',
  'wa_active_templates',
  'wa_comm_log',
  'wa_consent_history',
  'wa_consents',
  'wa_handled_events',
  'wa_op_review',
  'wa_outbox',
  'wa_revisions',
  'wa_rules',
  'wa_servers',
  'wa_state',
  'wa_stopped',
  'wa_templates',
};

const _expectedIndexes = {
  'ix_api_audit_at',
  'ix_api_sessions_device',
  'ix_api_sessions_expiry',
  'ix_backup_history_id',
  'ix_backup_queue_status',
  'ix_cp_cycle',
  'ix_deleted_ops_id',
  'ix_external_activations_status',
  'ix_external_activations_sub',
  'ix_import_runs_status',
  'ix_intents_status',
  'ix_inv_cost_product',
  'ix_inv_count_proposals_status',
  'ix_inv_invoice_items_invoice',
  'ix_inv_invoice_items_product',
  'ix_inv_invoice_payments_invoice',
  'ix_inv_invoice_returns_invoice',
  'ix_inv_charges_invoice',
  'ix_inv_charges_due',
  'ix_inv_charge_payments_charge',
  'ix_inv_invoices_due',
  'ix_inv_invoices_kind_created',
  'ix_inv_movements_product',
  'ix_inv_movements_source',
  'ix_inv_products_category',
  'ix_push_queue_status',
  'ix_inv_products_name',
  'ix_inv_return_items_return',
  'ix_inv_units_product_status',
  'ix_inv_warranty_status',
  'ix_inv_warranty_unit',
  'ix_ont_sub_at',
  'ix_ont_user_at',
  'ix_op_conflicts_status',
  'ix_op_events',
  'ix_ops_status',
  'ix_owner_kind',
  'ix_ps_expires',
  'ix_ps_username',
  'ix_quarantine_import',
  'ix_notif_state_at',
  'ix_sub_legacy_seq',
  'ix_sub_name',
  'ix_sub_phone',
  'ix_sub_portal',
  'ix_sub_suspended',
  'ix_sub_username',
  'ix_subnet_fat',
  'ix_tx_kind_time',
  'ix_tx_op',
  'ix_tx_portal_time',
  'ix_tx_source_seq',
  'ix_tx_sub_time',
  'ix_tx_time',
  'ix_unknown_entity',
  'ix_wa_comm',
  'ix_wa_outbox',
  'ix_wa_outbox_status_time',
  'ix_wa_outbox_sub',
  'ux_cp_op',
  'ux_inv_invoice_returns_op',
  'ux_inv_invoices_op',
  'ux_inv_products_barcode',
  'ux_inv_units_mac',
  'ux_inv_units_serial',
  'ux_notif_event',
  'ux_ops_business',
  'ux_tx_new_op',
  'ux_wa_outbox_business',
};

const _expectedViews = {
  'dq_duplicate_portal_ids',
  'dq_no_id_transactions',
  'dq_orphan_transactions',
};

/// كاتب في عزل مستقل تماماً (مثل محرك Flutter ثانٍ): اتصال خاص، كتابة،
/// إبلاغ، إبقاء المعاملة مفتوحة، ثم إنهاء.
Future<void> _writerIsolate(List<Object?> args) async {
  final send = args[0] as SendPort;
  final path = args[1] as String;
  final key = args[2] as String;
  final holdMs = args[3] as int;
  sqfliteFfiInit();
  final db = await databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(
      singleInstance: false,
      onConfigure: WakeelDatabase.configure,
    ),
  );
  try {
    await UnitOfWork(db).run((txn) async {
      await txn.insert('settings',
          {'key': key, 'value_json': '1', 'updated_at': 'now'});
      send.send('inserted');
      await Future<void>.delayed(Duration(milliseconds: holdMs));
    });
    send.send('committed');
  } catch (error) {
    send.send('error:$error');
  } finally {
    await db.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late String dbPath;
  final opened = <WakeelDatabase>[];

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('wakeel_m1_');
    dbPath = '${tempDir.path}${Platform.pathSeparator}wakeel_data_v2.db';
  });

  tearDown(() async {
    for (final db in opened) {
      try {
        await db.close();
      } catch (_) {}
    }
    opened.clear();
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  Future<WakeelDatabase> openMigrated() async {
    final db = await WakeelDatabase.open(path: dbPath);
    opened.add(db);
    await MigrationRunner(db: db.db, migrations: kMigrations).run();
    return db;
  }

  Future<Database> openIndependent() => databaseFactory.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          singleInstance: false,
          onConfigure: WakeelDatabase.configure,
        ),
      );

  test('تهيئة قاعدة جديدة: الإعدادات والمخطط', () async {
    final wakeel = await openMigrated();
    final pragmas = await wakeel.pragmas();
    pragmas.verify();
    expect(pragmas.journalMode.toLowerCase(), 'wal');
    expect(pragmas.foreignKeys, 1);
    expect(pragmas.synchronous, 2);
    expect(pragmas.busyTimeout, WakeelDatabase.busyTimeoutMs);
    expect(pragmas.schemaVersion, kMigrations.last.version);
    expect(await wakeel.db.rawQuery('PRAGMA integrity_check'),
        [
          {'integrity_check': 'ok'}
        ]);
    expect(await wakeel.db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
  });

  test('التحقق من الجداول والفهارس والعروض والأعمدة', () async {
    final wakeel = await openMigrated();
    final db = wakeel.db;

    final tables = {
      for (final row in await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'"))
        '${row['name']}',
    };
    expect(tables, {..._expectedTables, 'schema_migrations'});

    final indexes = {
      for (final row in await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='index' AND name NOT LIKE 'sqlite_%'"))
        '${row['name']}',
    };
    expect(indexes, _expectedIndexes);

    final views = {
      for (final row in await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='view'"))
        '${row['name']}',
    };
    expect(views, _expectedViews);

    final txColumns = {
      for (final row in await db.rawQuery('PRAGMA table_info(transactions)'))
        '${row['name']}',
    };
    expect(
        txColumns,
        containsAll([
          'row_uid',
          'origin',
          'op_id',
          'amount',
          'occurred_at_raw',
          'occurred_at_utc',
          'subscriber_id',
          'portal_subscription_id',
          'raw_json',
        ]));

    final fks = await db.rawQuery('PRAGMA foreign_key_list(payments)');
    expect(fks, hasLength(1));
    expect('${fks.first['table']}', 'transactions');
    expect('${fks.first['on_delete']}', 'RESTRICT');

    // كل مالك من نوع «عمود» موجود فعلاً في المخطط.
    for (final entry
        in FieldOwnership.entries.where((e) => e.kind == OwnerKind.column)) {
      final parts = entry.owner.split('.');
      if (parts.length != 2) continue;
      final columns = {
        for (final row in await db.rawQuery('PRAGMA table_info(${parts[0]})'))
          '${row['name']}',
      };
      expect(columns, contains(parts[1]),
          reason: 'بيان الملكية يشير إلى عمود غير موجود: ${entry.key} → ${entry.owner}');
    }
  });

  test('تهيئة متكررة بلا تكرار', () async {
    final first = await openMigrated();
    await first.close();
    opened.remove(first);

    final second = await WakeelDatabase.open(path: dbPath);
    opened.add(second);
    final report =
        await MigrationRunner(db: second.db, migrations: kMigrations).run();
    expect(report.applied, isEmpty);
    expect(await second.db.query('schema_migrations'), hasLength(kMigrations.length));
    expect((await second.pragmas()).schemaVersion, kMigrations.last.version);
  });

  test('فرض المفاتيح الأجنبية ومنع الحذف المتسلسل', () async {
    final wakeel = await openMigrated();
    final db = wakeel.db;

    await db.insert('transactions', {
      'row_uid': 'tx-1',
      'legacy_seq': 1,
      'origin': 'new',
      'id': 'T1',
      'op_id': 'op-1',
      'kind': 'income',
      'raw_type': 'income',
      'amount': 1000.0,
      'source': 'local',
      'raw_json': '{}',
      'created_at': '2026-01-01T00:00:00Z',
    });
    await db.insert('payments', {'transaction_uid': 'tx-1'});
    expect(await db.query('payments'), hasLength(1));

    await expectLater(
      db.insert('payments', {'transaction_uid': 'missing'}),
      throwsA(isA<DatabaseException>()),
    );
    await expectLater(
      db.delete('transactions', where: 'row_uid = ?', whereArgs: ['tx-1']),
      throwsA(isA<DatabaseException>()),
    );
  });

  test('تراجع المعاملة الكامل عند الفشل', () async {
    final wakeel = await openMigrated();
    final uow = UnitOfWork(wakeel.db);

    await expectLater(
      uow.run((txn) async {
        await txn.insert('settings',
            {'key': 'k1', 'value_json': '1', 'updated_at': 'now'});
        await txn.claimOperation(
            opId: 'op-rollback', kind: 'payment', payloadHash: 'h');
        throw StateError('boom');
      }),
      throwsStateError,
    );

    expect(
        await wakeel.db
            .query('settings', where: 'key = ?', whereArgs: ['k1']),
        isEmpty);
    expect(
        await wakeel.db.query('operations',
            where: 'op_id = ?', whereArgs: ['op-rollback']),
        isEmpty);
  });

  test('اتصالات مستقلة: قراءة متقاطعة وإعدادات كل اتصال', () async {
    final wakeel = await openMigrated();
    final second = await openIndependent();
    addTearDown(second.close);

    await UnitOfWork(wakeel.db).run((txn) async {
      await txn.insert('settings',
          {'key': 'from-a', 'value_json': '1', 'updated_at': 'now'});
    });
    expect(
        await second.query('settings',
            where: 'key = ?', whereArgs: ['from-a']),
        hasLength(1));

    expect(await second.rawQuery('PRAGMA busy_timeout'), [
      {'timeout': WakeelDatabase.busyTimeoutMs}
    ]);
    expect(await second.rawQuery('PRAGMA foreign_keys'), [
      {'foreign_keys': 1}
    ]);
  });

  test('كتابة متداخلة حقيقية بين عزلتين مستقلتين', () async {
    final wakeel = await openMigrated();
    final receive = ReceivePort();
    addTearDown(receive.close);
    final inserted = Completer<void>();
    final committed = Completer<void>();
    receive.listen((message) {
      if (message == 'inserted' && !inserted.isCompleted) inserted.complete();
      if (message == 'committed' && !committed.isCompleted) committed.complete();
      if ('$message'.startsWith('error') && !committed.isCompleted) {
        committed.completeError(StateError('$message'));
      }
    });
    final isolate = await Isolate.spawn(_writerIsolate,
        [receive.sendPort, dbPath, 'overlap-iso', 400]);
    addTearDown(isolate.kill);
    await inserted.future;

    // العزل الأول يمسك معاملة كتابة مفتوحة الآن؛ هذه الكتابة يجب أن تنتظرها.
    final watch = Stopwatch()..start();
    await UnitOfWork(wakeel.db).run((txn) async {
      await txn.insert('settings',
          {'key': 'overlap-main', 'value_json': '1', 'updated_at': 'now'});
    });
    watch.stop();
    await committed.future;

    expect(watch.elapsedMilliseconds, greaterThanOrEqualTo(100),
        reason: 'الكتابة الثانية لم تنتظر الأولى — ليست متداخلة فعلياً');
    final keys = {
      for (final row in await wakeel.db.query('settings')) '${row['key']}',
    };
    expect(keys, containsAll(['overlap-iso', 'overlap-main']));
  });

  test('حارس تكرار العمليات عبر اتصالين', () async {
    final wakeel = await openMigrated();
    final second = await openIndependent();
    addTearDown(second.close);
    final uowA = UnitOfWork(wakeel.db);
    final uowB = UnitOfWork(second);

    await uowA.run((txn) async {
      await txn.claimOperation(
          opId: 'op-dup', kind: 'payment', payloadHash: 'hash-1');
      await txn.completeOperation('op-dup', resultJson: '{"ok":true}');
    });

    await expectLater(
      uowB.run((txn) async {
        await txn.claimOperation(
            opId: 'op-dup', kind: 'payment', payloadHash: 'hash-1');
      }),
      throwsA(isA<DuplicateOperationException>()),
    );

    final row = await uowB.run((txn) => txn.operation('op-dup'));
    expect(row?['status'], 'committed');
    expect(row?['payload_hash'], 'hash-1');
  });
}
