import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/server/role_control.dart';
import 'package:wakeel_app/server/server_cli.dart';

import '../support/relational_env.dart';

void main() {
  test('ملف طلب الإيقاف يكمل إشارة الإيقاف', () async {
    final dir = await Directory.systemTemp.createTemp('milano-stop');
    final file = File('${dir.path}/stop');
    var stopped = false;
    final waiting = waitForStopFile(file.path,
            poll: const Duration(milliseconds: 10))
        .then((_) => stopped = true);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(stopped, false);
    await file.writeAsString('stop');
    await waiting.timeout(const Duration(seconds: 5));
    await dir.delete(recursive: true);
  });

  test('الترقية الطارئة تتطلب التأكيد والسبب', () {
    ServerCliCommand parse(List<String> args) =>
        parseServerCli(args, defaultDatabasePath: 'x.db', environment: {});
    expect(() => parse(['--promote-after-isolation']),
        throwsA(isA<ServerCliUsageException>()));
    expect(() => parse(['--promote-after-isolation', '--reason', 'عطل']),
        throwsA(isA<ServerCliUsageException>()));
    expect(() => parse(['--confirm-primary-isolated']),
        throwsA(isA<ServerCliUsageException>()));
    final ok = parse([
      '--promote-after-isolation',
      '--confirm-primary-isolated',
      '--reason',
      'عطل',
    ]) as ServerCliRun;
    expect(ok.config.promoteAfterIsolation, true);
  });

  group('ترقية الاحتياطي بعد العزل', () {
    late RelationalEnv env;
    setUp(() async {
      env = RelationalEnv();
      await env.setUp();
    });
    tearDown(() => env.tearDown());

    test('الاحتياطي لا يكتب إلا بإقرار صريح، والترقية مسجلة', () async {
      final role = ServerRoleController(db: env.db, instanceId: 'standby');
      await role.read();
      await role.demoteToBackup(reason: 'احتياطي');
      await expectLater(
          role.promoteAfterIsolation(
              reason: 'عطل', primaryIsolationConfirmed: false),
          throwsA(isA<WriteFencedException>()));
      expect((await role.read()).writable, false);

      final state = await role.promoteAfterIsolation(
          reason: 'عطل الرئيسي', primaryIsolationConfirmed: true);
      expect(state.writable, true);
      expect(state.epoch, 1);
      final audit = await env.db.query('api_audit_log',
          where: "action = 'server.promote_after_isolation'");
      expect(audit, hasLength(1));
    });

    test('رئيسي سيّج نفسه لا يتجاوز سياجه بهذا الطريق', () async {
      final role = ServerRoleController(db: env.db, instanceId: 'primary-pc');
      await role.read();
      await role.fenceForHandover(reason: 'تحويل');
      await expectLater(
          role.promoteAfterIsolation(
              reason: 'عطل', primaryIsolationConfirmed: true),
          throwsA(isA<WriteFencedException>()));
    });
  });
}
