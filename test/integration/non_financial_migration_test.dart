// M11-R: ترحيل كاش FAT/FDT وكاش الإشارة الضوئية إلى الجداول العلائقية.
@Tags(['integration'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/import/non_financial_cache_importer.dart';

import '../support/relational_env.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late RelationalEnv env;
  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
  });
  tearDown(() => env.tearDown());

  const importer = NonFinancialCacheImporter();

  test('FAT/FDT: ترحيل، حماية الأحدث، وتكرار بلا تضاعف', () async {
    final settings = {
      'ftthFatCache': {'S1': 'FAT-1', 'S2': 'FAT-2', 'S3': ''},
      'ftthZoneCache': {'S1': 'Z1', 'S2': 'Z2'},
    };
    final stats = await importer.importNetworkCaches(env.db, settings);
    expect(stats.fats, 2);
    expect(stats.assignments, 2);
    final rows = await env.db.query('subscriber_network',
        orderBy: 'subscriber_id ASC');
    expect(rows.map((r) => r['fat_id']), ['FAT-1', 'FAT-2']);
    expect((await env.db.query('network_fats')), hasLength(2));

    await env.db.insert('subscriber_network', {
      'subscriber_id': 'S4',
      'fat_id': 'OLD',
      'revision': 2,
      'updated_at': 'x',
    });
    final protected = await importer.importNetworkCaches(
        env.db, {'ftthFatCache': {'S4': 'NEW'}});
    expect(protected.skipped, 1);
    expect(
        (await env.db.query('subscriber_network',
                where: 'subscriber_id = ?', whereArgs: ['S4']))
            .single['fat_id'],
        'OLD');

    await importer.importNetworkCaches(env.db, settings);
    expect(await env.db.query('subscriber_network'), hasLength(3));
  });

  test('signalCache: ترحيل، تمييز -40 كمشبوهة، تكرار idempotent، وتعايش البصمات', () async {
    final historyA = DateTime.utc(2026, 1, 1, 9).millisecondsSinceEpoch;
    final historyB = DateTime.utc(2026, 1, 1, 10).millisecondsSinceEpoch;
    final cache = {
      'user1': {
        'rx': -20.0,
        'st': 'Up',
        'at': '2026-01-01T10:00:00.000Z',
        'sid': 'S1',
        'dk': 's:SN1',
        'h': [
          [-21.0, historyA],
          [-22.0, historyB],
        ],
      },
      'user2': {
        'rx': -40.0,
        'st': 'Down',
        'at': '2026-01-01T11:00:00.000Z',
        'sid': 'S2',
        'dk': 's:SN2',
      },
      '__archive': {
        'user1': [
          {
            'dk': 's:OLD',
            'e': '2025-12-01T00:00:00.000Z',
            'h': [
              [-25.0, 1764556800000]
            ],
          }
        ]
      },
    };

    final stats =
        await importer.importSignalCache(env.db, cache, fingerprint: 'fp1');
    expect(stats.readings, 3);
    expect(stats.latest, 1);
    expect(stats.archived, 1);
    final latest = (await env.db.query('ont_latest')).single;
    expect(latest['subscriber_id'], 'S1');
    expect(latest['rx_power'], -22.0);

    final invalid = await env.db.query('ont_readings',
        where: 'username = ?', whereArgs: ['user2']);
    // -40 تُحفظ خاماً كقيمة مشبوهة، لا تُصفَّر ولا تُعدّ قياساً.
    expect(invalid.single['rx_power'], -40.0);
    expect(invalid.single['valid'], 0);
    expect(invalid.single['invalid_reason'], 'suspect_sentinel');
    expect(await env.db.query('ont_latest'), hasLength(1));

    final again =
        await importer.importSignalCache(env.db, cache, fingerprint: 'fp1');
    expect(again.alreadyImported, isTrue);
    expect(await env.db.query('ont_readings'), hasLength(3));

    await expectLater(
      importer.importSignalCache(env.db, cache, fingerprint: 'fp2'),
      throwsA(isA<SignalImportConflict>()),
    );
  });
}
