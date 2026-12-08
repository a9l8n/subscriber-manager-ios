// مخبأ القراءة على العميل: مشفّر، لا يُقرأ إلا عند انقطاع السيرفر، ويُمسح مع
// الجلسة. سيرفر loopback وهمي وبيانات اختبار.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/crypto/key_manager.dart';
import 'package:wakeel_app/services/central/central_api_client.dart';
import 'package:wakeel_app/services/central/central_read_cache.dart';
import 'package:wakeel_app/services/central/central_repositories.dart';
import 'package:wakeel_app/services/central/central_session.dart';

void main() {
  late Directory dir;
  late HttpServer server;
  late CentralApiClient client;
  late MemoryKeyManager keys;
  late DateTime now;
  var status = 200;
  var value = 'مشترك سري 07700000001';

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('milano_cache_');
    status = 200;
    value = 'مشترك سري 07700000001';
    now = DateTime.utc(2026, 3, 1, 12);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      await request.drain<void>();
      request.response.statusCode = status;
      request.response.headers.contentType = ContentType.json;
      request.response.add(utf8.encode(jsonEncode(status == 200
          ? {
              'data': {
                'name': value,
                'token': 'tkn',
                'device': {'id': 'd'}
              }
            }
          : {
              'error': {'code': 'denied', 'message': 'x'}
            })));
      await request.response.close();
    });
    client = CentralApiClient(
        config:
            CentralApiConfig([Uri.parse('http://127.0.0.1:${server.port}')]),
        timeout: const Duration(seconds: 3));
    keys = MemoryKeyManager();
  });

  tearDown(() async {
    await server.close(force: true);
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  CentralReadCache cache({KeyManager? manager, int maxEntries = 300}) =>
      CentralReadCache(
          directory: dir,
          keys: manager ?? keys,
          maxEntries: maxEntries,
          now: () => now);

  List<File> files() => dir.listSync().whereType<File>().toList();

  const path = '/api/v1/subscribers';

  test('عند الانقطاع يعيد آخر قراءة موسومة بأنها من المخبأ', () async {
    final live = await cache().get(client, path);
    expect(live.fromCache, isFalse);
    await server.close(force: true);
    now = now.add(const Duration(hours: 2));
    final stale = await cache().get(client, path);
    expect(stale.fromCache, isTrue);
    expect(stale.data['name'], value);
    expect(stale.fetchedAt, DateTime.utc(2026, 3, 1, 12));
  });

  test('لا نص مقروء على القرص', () async {
    await cache().get(client, path);
    final bytes = await files().single.readAsBytes();
    final text = latin1.decode(bytes);
    expect(text, isNot(contains('07700000001')));
    expect(text, isNot(contains('name')));
  });

  test('ما دام السيرفر يرد فرده هو المرجع', () async {
    await cache().get(client, path);
    value = 'جديد';
    final next = await cache().get(client, path);
    expect(next.fromCache, isFalse);
    expect(next.data['name'], 'جديد');
    status = 500;
    await expectLater(
        cache().get(client, path), throwsA(isA<CentralApiException>()));
  });

  test('401 و403 تمسح المخبأ', () async {
    for (final code in [401, 403]) {
      status = 200;
      await cache().get(client, path);
      expect(files(), hasLength(1));
      status = code;
      await expectLater(
          cache().get(client, path), throwsA(isA<CentralApiException>()));
      expect(files(), isEmpty);
    }
  });

  test('طلب مختلف لا يأخذ مخبأ غيره', () async {
    await cache().get(client, path, query: {'q': 'a'});
    await server.close(force: true);
    await expectLater(cache().get(client, path, query: {'q': 'b'}),
        throwsA(isA<CentralApiUnreachable>()));
    final same = await cache().get(client, path, query: {'q': 'a'});
    expect(same.fromCache, isTrue);
  });

  test('الملف المعبوث به أو المنقول أو بمفتاح آخر يُحذف ولا يُعرض', () async {
    await cache().get(client, path, query: {'q': 'a'});
    final first = files().single;
    await cache().get(client, path, query: {'q': 'b'});
    final second = files().firstWhere((f) => f.path != first.path);
    await first.writeAsBytes(await second.readAsBytes());
    await server.close(force: true);
    await expectLater(cache().get(client, path, query: {'q': 'a'}),
        throwsA(isA<CentralApiUnreachable>()));
    expect(await first.exists(), isFalse);
    await expectLater(
        cache(manager: MemoryKeyManager()).get(client, path, query: {'q': 'b'}),
        throwsA(isA<CentralApiUnreachable>()));
    expect(files(), isEmpty);
  });

  test('ما تجاوز العمر لا يُعرض', () async {
    await cache().get(client, path);
    await server.close(force: true);
    now = now.add(const Duration(days: 8));
    await expectLater(
        cache().get(client, path), throwsA(isA<CentralApiUnreachable>()));
    expect(files(), isEmpty);
  });

  test('الجلسات والنسخ لا تُخبأ، والحد الأقصى محترم', () async {
    await cache().get(client, '/api/v1/auth/session');
    await cache().get(client, '/api/v1/backups');
    expect(dir.listSync(), isEmpty);
    final small = cache(maxEntries: 2);
    for (final q in ['1', '2', '3', '4']) {
      await small.get(client, path, query: {'q': q});
    }
    expect(files(), hasLength(2));
  });

  test('الدخول والخروج يمسحان المخبأ', () async {
    final value = cache();
    final repos = CentralRepositories(
        client: client, store: MemorySessionStore(), cache: value);
    await value.get(client, path);
    await repos.session.pair(code: 'c', deviceName: 'd');
    expect(files(), isEmpty);
    await value.get(client, path);
    await repos.session.logout();
    expect(files(), isEmpty);
  });
}
