import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wakeel_app/services/cloud_backup_envelope.dart';
import 'package:wakeel_app/services/drive_backup_store.dart';

const _version = '4.2.11+515';
final _now = DateTime.utc(2026, 12, 5, 7);
final _data = jsonEncode({
  'version': 1,
  'customers': [
    {'name': 'تجريبي'}
  ],
  'transactions': [
    {'amount': 1250}
  ],
  'settings': {
    'portal_password': 'synthetic-password',
    'nested': {
      'refreshToken': 'synthetic-token',
      'payMastercardNumber': 'synthetic-card',
      'ownerLedger': [
        {'amount': 35000}
      ],
    },
  },
});

void main() {
  test(
      'encrypted JSON restores on another client and never exports credentials',
      () async {
    final envelope = await CloudBackupEnvelope.seal(
        _data, 'synthetic long phrase',
        version: _version, now: _now);
    expect(envelope, isNot(contains('35000')));
    expect(envelope, isNot(contains('تجريبي')));
    expect(envelope, contains(_version));
    final plain =
        await CloudBackupEnvelope.open(envelope, 'synthetic long phrase');
    expect(plain, contains('35000'));
    expect(plain, contains('تجريبي'));
    expect(plain, isNot(contains('synthetic-password')));
    expect(plain, isNot(contains('synthetic-token')));
    expect(plain, isNot(contains('synthetic-card')));
    await expectLater(CloudBackupEnvelope.open(envelope, 'wrong test phrase'),
        throwsFormatException);
    final modified = (jsonDecode(envelope) as Map)..['version'] = 'changed';
    await expectLater(
        CloudBackupEnvelope.open(jsonEncode(modified), 'synthetic long phrase'),
        throwsFormatException);
    expect(await CloudBackupEnvelope.open(_data, null), plain);
  });

  test(
      'Drive creates a visible versioned folder and verifies readback without overwrites',
      () async {
    const envelope = '{"encrypted":"test-envelope"}';
    final requests = <String>[];
    var readback = envelope;
    final client = MockClient((request) async {
      expect(request.headers['authorization'], 'Bearer fake-test-token');
      requests.add('${request.method} ${request.url.path}');
      switch ((request.method, request.url.path)) {
        case ('GET', '/drive/v3/files'):
          expect(request.url.queryParameters['spaces'], 'drive');
          expect(request.url.queryParameters['q'],
              contains(DriveBackupStore.folderName));
          return http.Response('{"files":[]}', 200);
        case ('POST', '/drive/v3/files'):
          expect(jsonDecode(request.body)['name'], DriveBackupStore.folderName);
          return http.Response('{"id":"folder-1"}', 200);
        case ('POST', '/upload/drive/v3/files'):
          expect(request.body, contains('"parents":["folder-1"]'));
          expect(request.body,
              contains('2026-12-05T07-00-00.000Z-v$_version.json'));
          return http.Response(
              jsonEncode({'id': 'file-1', 'size': envelope.length.toString()}),
              200);
        case ('GET', '/drive/v3/files/file-1'):
          expect(request.url.queryParameters['alt'], 'media');
          return http.Response(readback, 200);
        default:
          fail('unexpected request');
      }
    });
    final drive = DriveBackupStore(client, 'fake-test-token');
    await drive.upload(envelope, version: _version, now: _now);
    expect(requests, [
      'GET /drive/v3/files',
      'POST /drive/v3/files',
      'POST /upload/drive/v3/files',
      'GET /drive/v3/files/file-1',
    ]);
    readback = 'tampered';
    await expectLater(drive.upload(envelope, version: _version, now: _now),
        throwsFormatException);
  });

  test('Drive restores both visible and hidden legacy copies and follows pages',
      () async {
    final spaces = <String>[];
    final client = MockClient((request) async {
      final space = request.url.queryParameters['spaces']!;
      final token = request.url.queryParameters['pageToken'];
      spaces.add('$space:$token');
      String older(String id) => jsonEncode({
            'files': [
              {
                'id': id,
                'name': 'wakeel-app-backup.json',
                'createdTime': '2021-01-01T00:00:00Z'
              },
            ]
          });
      if (space == 'appDataFolder') return http.Response(older('hidden'), 200);
      if (token != null) return http.Response(older('root-old'), 200);
      return http.Response(
          jsonEncode({
            'files': [
              {
                'id': 'visible',
                'name': 'milano-backup-example.json',
                'createdTime': '2026-12-05T00:00:00Z'
              },
            ],
            'nextPageToken': 'next',
          }),
          200);
    });
    final items = await DriveBackupStore(client, 'fake-test-token').snapshots();
    expect(items.map((e) => e.id), ['visible', 'root-old', 'hidden']);
    expect(spaces, ['drive:null', 'drive:next', 'appDataFolder:null']);
  });
}
