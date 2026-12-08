import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import '../data/db/unit_of_work.dart';
import 'api_tokens.dart';

/// محاولة كتابة على سيرفر غير مؤهّل للكتابة (احتياطي أو مُسيَّج).
class WriteFencedException implements Exception {
  const WriteFencedException(this.message);

  final String message;

  @override
  String toString() => 'WriteFencedException($message)';
}

/// رمز التحويل غير صالح أو أقدم من حالة القاعدة.
class InvalidHandoverToken implements Exception {
  const InvalidHandoverToken(this.message);

  final String message;

  @override
  String toString() => 'InvalidHandoverToken($message)';
}

class ServerRoleState {
  const ServerRoleState({
    required this.role,
    required this.epoch,
    required this.fenced,
    required this.instanceId,
    this.foreignCopy = false,
    this.reason,
  });

  final String role; // primary | backup
  final int epoch;
  final bool fenced;
  final String instanceId;

  /// القاعدة مسجّلة باسم حاسبة أخرى (نسخة مستعادة هنا).
  final bool foreignCopy;
  final String? reason;

  bool get writable => role == 'primary' && !fenced && !foreignCopy;

  Map<String, Object?> toJson() => {
        'role': role,
        'epoch': epoch,
        'fenced': fenced,
        'writable': writable,
        'instanceId': instanceId,
        'foreignCopy': foreignCopy,
        if (reason != null) 'reason': reason,
      };
}

/// حالة الدور والكاتب الوحيد بين حاسبتين (CS7).
///
/// - الحالة تُحفظ في `db_meta` داخل نفس قاعدة التشغيل، فلا تُنسى بعد إعادة التشغيل.
/// - [instanceId] هوية **الحاسبة** وتُحفظ خارج القاعدة ([machineIdFor])، فلا
///   تنتقل مع النسخة الاحتياطية: نسخة مستعادة على حاسبة أخرى لا تكتب حتى
///   تُرقّى، ومصدر رمز التحويل لا يستطيع استهلاكه بنفسه.
/// - التحويل اليدوي: الرئيسي يُسيَّج (`fence`) ويصدر رمز تحويل موقّعاً بـHMAC،
///   والاحتياطي لا يُرقّى إلا برمز صالح برقم جيل أكبر. ثم كل كتابة على الجانب
///   المُسيَّج تُرفض من بوابة مركزية.
/// - **الحد المعلن بصراحة:** الرمز يثبت أن الرئيسي سُجّل عليه السياج، ولا يثبت
///   أن الحاسبة نفسها متوقفة. لذلك يبقى إيقاف/عزل الرئيسي إجراء مالك يدوياً،
///   ولا تحويل تلقائياً. لا يُدّعى حل Split Brain كاملاً بلا سلطة مشتركة.
class ServerRoleController {
  ServerRoleController({
    required this.db,
    this.instanceId = 'server',
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final Database db;
  final String instanceId;
  final DateTime Function() _now;

  static const _roleKey = 'server_role';
  static const _epochKey = 'server_writer_epoch';
  static const _fencedKey = 'server_fenced';
  static const _reasonKey = 'server_fence_reason';
  static const _secretKey = 'server_handover_secret';
  static const _instanceKey = 'server_instance_id';
  static const _changedAtKey = 'server_role_changed_at';

  /// هوية هذه الحاسبة لقاعدة محددة: ملف مجاور لا يدخل في النسخ الاحتياطي.
  static Future<String> machineIdFor(String databasePath) async {
    final file = File('$databasePath.node');
    if (await file.exists()) {
      final value = (await file.readAsString()).trim();
      if (value.isNotEmpty) return value;
    }
    final random = Random.secure();
    final value = List.generate(
            16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
    await file.writeAsString(value, flush: true);
    return value;
  }

  Future<String?> _meta(String key) async {
    final rows = await db.query('db_meta',
        where: 'key = ?', whereArgs: [key], limit: 1);
    return rows.isEmpty ? null : '${rows.first['value']}';
  }

  /// إدراج أو استبدال: تحديث صف غائب كان يمر بصمت. كل تغيير دور يُختم بوقته.
  Future<void> _put(UnitOfWorkTxn txn, String key, String value) async {
    await txn.insert('db_meta', {'key': key, 'value': value},
        conflictAlgorithm: ConflictAlgorithm.replace);
    if (key == _reasonKey) {
      await _put(txn, _changedAtKey, _now().toUtc().toIso8601String());
    }
  }

  Future<String> _secret(UnitOfWorkTxn txn) async {
    final rows = await txn.query('db_meta',
        where: 'key = ?', whereArgs: [_secretKey], limit: 1);
    if (rows.isNotEmpty) return '${rows.first['value']}';
    final secret = ApiTokens.newToken();
    await txn.insert('db_meta', {'key': _secretKey, 'value': secret});
    return secret;
  }

  /// يهيّئ المفاتيح مرة واحدة (الافتراضي: رئيسي، الجيل صفر، غير مُسيَّج).
  Future<ServerRoleState> initialize({String role = 'primary'}) =>
      UnitOfWork(db).run((txn) async {
        for (final entry in {
          _roleKey: role,
          _epochKey: '0',
          _fencedKey: '0',
          _instanceKey: instanceId,
        }.entries) {
          final rows = await txn.query('db_meta',
              where: 'key = ?', whereArgs: [entry.key], limit: 1);
          if (rows.isEmpty) {
            await txn.insert('db_meta', {'key': entry.key, 'value': entry.value});
          }
        }
        await _secret(txn);
        return _readInTxn(txn);
      });

  Future<ServerRoleState> read() async {
    final existing = await _meta(_roleKey);
    if (existing == null) return initialize();
    return UnitOfWork(db).run(_readInTxn);
  }

  Future<ServerRoleState> _readInTxn(UnitOfWorkTxn txn) async {
    Future<String> value(String key, String fallback) async {
      final rows = await txn.query('db_meta',
          where: 'key = ?', whereArgs: [key], limit: 1);
      return rows.isEmpty ? fallback : '${rows.first['value']}';
    }

    final reason = await value(_reasonKey, '');
    return ServerRoleState(
      role: await value(_roleKey, 'primary'),
      epoch: int.tryParse(await value(_epochKey, '0')) ?? 0,
      fenced: (await value(_fencedKey, '0')) == '1',
      instanceId: instanceId,
      foreignCopy: await value(_instanceKey, instanceId) != instanceId,
      reason: reason.isEmpty ? null : reason,
    );
  }

  /// أي كتابة تمر من هنا. يفشل مغلقاً إذا لم تكن القاعدة مهيأة أو كان الدور
  /// احتياطياً أو مُسيَّجاً.
  Future<void> requireWritable() async {
    final state = await read();
    if (!state.writable) {
      throw WriteFencedException(state.role != 'primary' || state.foreignCopy
          ? 'هذه الحاسبة احتياطية؛ لا تكتب حتى تحويل مؤهّل.'
          : 'السيرفر مُسيَّج للتحويل اليدوي؛ لا يقبل كتابات.');
    }
  }

  /// يسيّج الرئيسي ويصدر رمز تحويل. لا يغيّر الجيل (الاحتياطي هو من يرفعه).
  Future<({ServerRoleState state, String token})> fenceForHandover({
    required String reason,
  }) =>
      UnitOfWork(db).run((txn) async {
        final state = await _readInTxn(txn);
        if (state.role != 'primary' || state.foreignCopy) {
          throw WriteFencedException('الاحتياطي لا يصدر رمز تحويل.');
        }
        final secret = await _secret(txn);
        if (!state.fenced) {
          await _put(txn, _fencedKey, '1');
          await _put(txn, _reasonKey, reason.trim());
        }
        final token = await _sign(
            epoch: state.epoch, instanceId: instanceId, secret: secret);
        return (state: await _readInTxn(txn), token: token);
      });

  /// ترقية الاحتياطي برمز صالح. ترفض إن كان الجيل في القاعدة أحدث من الرمز
  /// (رمز مستهلك) أو إن كانت الحاسبة رئيسية غير مُسيَّجة أصلاً.
  Future<ServerRoleState> promote({required String token}) =>
      UnitOfWork(db).run((txn) async {
        final state = await _readInTxn(txn);
        if (state.writable) {
          throw const InvalidHandoverToken(
              'هذه الحاسبة رئيسية بالفعل؛ لا تُرقّى بلا سياج.');
        }
        final secret = await _secret(txn);
        final parsed = await _verify(token, secret: secret);
        if (parsed.instanceId == instanceId) {
          throw const InvalidHandoverToken(
              'الحاسبة التي أصدرت الرمز لا تستهلكه؛ ألغِ التحويل بدل ذلك.');
        }
        if (parsed.epoch < state.epoch) {
          throw const InvalidHandoverToken('الرمز أقدم من جيل القاعدة.');
        }
        final nextEpoch = parsed.epoch + 1;
        await _put(txn, _roleKey, 'primary');
        await _put(txn, _fencedKey, '0');
        await _put(txn, _epochKey, '$nextEpoch');
        await _put(txn, _instanceKey, instanceId);
        await _put(txn, _reasonKey,
            'رُقّي يدوياً بعد رمز تحويل ${parsed.epoch}');
        return _readInTxn(txn);
      });

  /// ترقية طارئة حين يتعذر رمز التحويل (الرئيسي معطل). السيرفر لا يستطيع إثبات
  /// العزل؛ المشغّل يقرّ به صراحةً بعد فصل الرئيسي فعلياً، ويُسجَّل السبب.
  /// **حد معلن:** الرئيسي القديم لا يعلم بهذا؛ يجب ألا يُشغَّل إلا بدور احتياطي.
  Future<ServerRoleState> promoteAfterIsolation({
    required String reason,
    required bool primaryIsolationConfirmed,
  }) =>
      UnitOfWork(db).run((txn) async {
        if (!primaryIsolationConfirmed || reason.trim().isEmpty) {
          throw const WriteFencedException(
              'الترقية الطارئة تتطلب تأكيد عزل الرئيسي وسبباً.');
        }
        final state = await _readInTxn(txn);
        if (state.writable) {
          throw const WriteFencedException('هذه الحاسبة رئيسية بالفعل.');
        }
        // حاسبة سيّجت نفسها لتحويل لا تتجاوز سياجها بهذا الطريق.
        if (state.fenced && !state.foreignCopy) {
          throw const WriteFencedException(
              'هذه الحاسبة مُسيَّجة لتحويل؛ استعمل إلغاء التحويل.');
        }
        await _put(txn, _roleKey, 'primary');
        await _put(txn, _fencedKey, '0');
        await _put(txn, _epochKey, '${state.epoch + 1}');
        await _put(txn, _instanceKey, instanceId);
        await _put(txn, _reasonKey, 'ترقية طارئة: ${reason.trim()}');
        await txn.insert('api_audit_log', {
          'at': _now().toUtc().toIso8601String(),
          'actor': 'console',
          'action': 'server.promote_after_isolation',
          'resource': instanceId,
          'outcome': 'success',
          'detail_json': jsonEncode({'reason': reason.trim()}),
        });
        return _readInTxn(txn);
      });

  /// يعلن الحاسبة احتياطية صراحة قبل استعمالها كنسخة احتياطية (بعد استعادة
  /// نسخة أخذت من الرئيسي). لا يمس الجيل ولا السياج: الأكثر تقييداً فقط.
  Future<ServerRoleState> demoteToBackup({required String reason}) =>
      UnitOfWork(db).run((txn) async {
        await _put(txn, _roleKey, 'backup');
        await _put(txn, _reasonKey, reason.trim());
        return _readInTxn(txn);
      });

  /// إلغاء تحويل لم يُستكمل: يتطلب نفس الرمز + تأكيد صريح أن الاحتياطي لم يُرقَّ.
  /// القرار قرار مالك موثّق؛ لا يتخذه السيرفر تلقائياً.
  Future<ServerRoleState> cancelHandover({
    required String token,
    required String reason,
    bool confirmedStandbyNotPromoted = false,
  }) =>
      UnitOfWork(db).run((txn) async {
        if (!confirmedStandbyNotPromoted) {
          throw const WriteFencedException(
              'أكّد صراحةً أن الاحتياطي لم يُرقَّ قبل إلغاء التحويل.');
        }
        final state = await _readInTxn(txn);
        if (!state.fenced) throw StateError('لا يوجد تحويل مُسيَّج لإلغائه');
        final secret = await _secret(txn);
        final parsed = await _verify(token, secret: secret);
        if (parsed.instanceId != instanceId || state.foreignCopy) {
          throw const InvalidHandoverToken(
              'إلغاء التحويل من الحاسبة التي أصدرت الرمز فقط.');
        }
        if (parsed.epoch != state.epoch) {
          throw const InvalidHandoverToken('الرمز لا يطابق الجيل الحالي.');
        }
        await _put(txn, _fencedKey, '0');
        await _put(txn, _reasonKey, reason.trim());
        return _readInTxn(txn);
      });

  Future<String> _sign({
    required int epoch,
    required String instanceId,
    required String secret,
  }) async {
    final payload = 'v1|$epoch|$instanceId';
    final signature = await ApiTokens.hash('$payload|$secret');
    return '$payload|$signature';
  }

  Future<({int epoch, String instanceId})> _verify(String token,
      {required String secret}) async {
    final parts = token.split('|');
    if (parts.length != 4 || parts[0] != 'v1') {
      throw const InvalidHandoverToken('صيغة الرمز غير معروفة.');
    }
    final epoch = int.tryParse(parts[1]);
    if (epoch == null || epoch < 0) {
      throw const InvalidHandoverToken('جيل الرمز غير صالح.');
    }
    final expected =
        await ApiTokens.hash('v1|$epoch|${parts[2]}|$secret');
    if (expected != parts[3]) {
      throw const InvalidHandoverToken('توقيع الرمز غير صالح.');
    }
    return (epoch: epoch, instanceId: parts[2]);
  }
}
