import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wakeel_app/services/messaging/gateway_client.dart';

class _Creds implements GatewayCredentials {
  final List<Uri> list;
  Uri? good;
  _Creds(this.list);
  @override
  Future<Uri?> baseUrl() async => list.first;
  @override
  Future<String?> token() async => 'k';
  @override
  Future<List<Uri>> candidates() async => list;
  @override
  void markGood(Uri b) => good = b;
}

void main() {
  final lan = Uri.parse('http://192.168.1.10:8443');
  final ts = Uri.parse('https://pc.ts.net');

  test('LAN غير متاح → ينتقل لـ Tailscale لنفس السيرفر ويحفظ المسار الناجح', () async {
    final hits = <String>[];
    final mock = MockClient((r) async {
      hits.add(r.url.host);
      if (r.url.host == '192.168.1.10') throw const SocketException('no route');
      return http.Response('{"ok":true}', 200);
    });
    final creds = _Creds([lan, ts]);
    final c = GatewayClient(creds, client: mock);
    await c.status();
    expect(hits, ['192.168.1.10', 'pc.ts.net']);
    expect(creds.good, ts);
  });

  test('مهلة على طلب كتابة لا تُعاد على مسار ثانٍ (منع الازدواجية)', () async {
    final hits = <String>[];
    final mock = MockClient((r) async {
      hits.add(r.url.host);
      throw http.ClientException('reset');
    });
    final c = GatewayClient(_Creds([lan, ts]), client: mock);
    try { await c.cancel('m1'); } catch (_) {}
    expect(hits.length, 1);
  });

  test('رابط الربط: صالح، منتهي، وعنوان http عام مرفوض', () {
    final now = DateTime.utc(2026, 12, 6);
    final exp = now.millisecondsSinceEpoch ~/ 1000 + 300;
    final ok = PairingLink.parse(
        'milano://pair?u=https%3A%2F%2Fpc.ts.net&a=http%3A%2F%2F192.168.1.10%3A8443&k=abc&exp=$exp',
        now: now);
    expect(ok?.url, 'https://pc.ts.net');
    expect(ok?.altUrl, 'http://192.168.1.10:8443');
    expect(ok?.key, 'abc');
    expect(PairingLink.parse('milano://pair?u=https%3A%2F%2Fpc.ts.net&k=abc&exp=${exp - 900}', now: now), isNull);
    expect(PairingLink.parse('milano://pair?u=http%3A%2F%2Fexample.com&k=abc&exp=$exp', now: now), isNull);
  });
}
