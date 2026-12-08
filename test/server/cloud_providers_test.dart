// مرسل FCM ورافع Drive مقابل خوادم وهمية داخل الذاكرة: لا شبكة ولا اعتماد حقيقي.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wakeel_app/server/drive_backup_provider.dart';
import 'package:wakeel_app/server/push/fcm_sender.dart';
import 'package:wakeel_app/server/push/push_service.dart';

void main() {
  group('FCM', () {
    const message = PushMessage(
        token: 'device-token',
        category: PushCategory.financialAlert,
        ref: 'op-1');

    FcmSender sender(Future<http.Response> Function(http.Request) handler) =>
        FcmSender(
            projectId: 'test-project',
            authorize: () async => MockClient(handler));

    String error(String code) => jsonEncode({
          'error': {
            'details': [
              {'errorCode': code}
            ]
          }
        });

    test('طلب v1 بعنوان الفئة ومعرّف داخلي فقط', () async {
      late http.Request seen;
      final result = await sender((request) async {
        seen = request;
        return http.Response('{}', 200);
      }).send(message);
      expect(result, PushResult.sent);
      expect(seen.url.toString(),
          'https://fcm.googleapis.com/v1/projects/test-project/messages:send');
      final body = jsonDecode(utf8.decode(seen.bodyBytes))['message'] as Map;
      expect(body.keys.toSet(), {'token', 'notification', 'data'});
      expect(body['notification'], {'title': message.category.title});
      expect(body['data'], {
        'category': 'financial_alert',
        'route': 'finance/operations',
        'ref': 'op-1',
      });
    });

    test('الرمز الميت فقط يُحذف؛ أخطاء الإعداد والشبكة تعاد', () async {
      Future<PushResult> status(int code, [String body = '{}']) =>
          sender((_) async => http.Response(body, code)).send(message);
      expect(await status(404, error('UNREGISTERED')), PushResult.invalidToken);
      expect(await status(403, error('SENDER_ID_MISMATCH')),
          PushResult.invalidToken);
      expect(await status(400, error('INVALID_ARGUMENT')), PushResult.retry);
      expect(await status(404), PushResult.retry);
      expect(await status(401), PushResult.retry);
      expect(await status(503, 'not json'), PushResult.retry);
      expect(await sender((_) async => throw Exception('offline')).send(message),
          PushResult.retry);
    });

    test('فشل التفويض لا يرمي ويعاد لاحقاً', () async {
      var attempts = 0;
      final value = FcmSender(
          projectId: 'p',
          authorize: () async {
            if (attempts++ == 0) throw StateError('no auth');
            return MockClient((_) async => http.Response('{}', 200));
          });
      expect(await value.send(message), PushResult.retry);
      expect(await value.send(message), PushResult.sent);
    });

    test('ملف اعتماد غير صالح يُرفض، وبلا متغير لا مرسل', () async {
      expect(() => FcmSender.fromServiceAccountJson('{"type":"x"}'),
          throwsFormatException);
      expect(await FcmSender.fromEnvironment(const {}), isNull);
    });
  });

  group('Drive', () {
    late Map<String, String> files;
    late List<String> log;
    var tokenStatus = 200;

    http.Client drive() => MockClient((request) async {
          final path = request.url.path;
          log.add('${request.method} ${request.url.host}$path');
          if (request.url.host == 'oauth2.googleapis.com') {
            return http.Response(
                jsonEncode({'access_token': 'access', 'expires_in': 3600}),
                tokenStatus);
          }
          expect(request.headers['Authorization'], 'Bearer access');
          http.Response ok(Object body) => http.Response.bytes(
              utf8.encode(body is String ? body : jsonEncode(body)), 200);
          if (path == '/upload/drive/v3/files') {
            final parts = utf8.decode(request.bodyBytes).split('\r\n');
            final meta = jsonDecode(parts[3]) as Map;
            final content = parts[7];
            files['${meta['name']}'] = content;
            return ok({
              'id': 'id-${meta['name']}',
              'size': '${utf8.encode(content).length}'
            });
          }
          if (path == '/drive/v3/files') {
            final q = request.url.queryParameters['q'] ?? '';
            if (q.contains('vnd.google-apps.folder')) {
              return ok({
                'files': [
                  {'id': 'folder'}
                ]
              });
            }
            return ok({
              'files': [
                for (final name in files.keys)
                  if (q.contains("'$name'")) {'id': 'id-$name'}
              ]
            });
          }
          return ok(files[path.split('/').last.substring(3)]!);
        });

    DriveBackupProvider provider() => DriveBackupProvider.fromJson(
        '{"client_id":"c","client_secret":"s","refresh_token":"r"}',
        client: drive());

    setUp(() {
      files = {};
      log = [];
      tokenStatus = 200;
    });

    test('يرفع مرة واحدة ولا يستبدل، ويقرأ ما رفعه', () async {
      final value = provider();
      const id = 'bk-1-abcdefabcdef';
      expect(await value.download(id), isNull);
      final ref = await value.upload(
          backupId: id, content: '{"cipher":"سر"}', sha256: 'x');
      expect(ref, 'id-milano-server-$id.json');
      expect(await value.download(ref), '{"cipher":"سر"}');
      expect(await value.download(id), '{"cipher":"سر"}');
      expect(await value.upload(backupId: id, content: 'other', sha256: 'y'),
          ref);
      expect(files.values.single, '{"cipher":"سر"}');
      expect(log.where((l) => l.contains('/upload/')), hasLength(1));
      expect(log.where((l) => l.contains('oauth2')), hasLength(1));
      expect(log.any((l) => l.startsWith('DELETE') || l.startsWith('PATCH')),
          isFalse);
    });

    test('تفويض مرفوض يرمي بلا أي طلب إلى Drive', () async {
      tokenStatus = 400;
      await expectLater(provider().download('bk-1'), throwsStateError);
      expect(log, hasLength(1));
    });

    test('ملف اعتماد ناقص يُرفض، وبلا متغير لا رفع', () async {
      expect(() => DriveBackupProvider.fromJson('{"client_id":"c"}'),
          throwsFormatException);
      expect(await DriveBackupProvider.fromEnvironment(const {}), isNull);
    });
  });
}
