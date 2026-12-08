// M11-R: ترحيل milano_connect.json إلى جداول wa_*.
@Tags(['integration'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/db/unit_of_work.dart';
import 'package:wakeel_app/data/import/milano_json_importer.dart';
import 'package:wakeel_app/data/whatsapp/whatsapp_service.dart';

import '../support/relational_env.dart';

const String _secret = 'SYNTHETIC-MSG-SECRET';

Map<String, dynamic> _legacyJson() => {
      'servers': [
        {
          'id': 'main',
          'name': 'رئيسي',
          'url': 'http://10.0.0.5:8787',
          'role': 'primary',
        }
      ],
      'rules': {
        'debtReminder': {'enabled': true, 'channel': 'wa'}
      },
      'activeTemplate': {'debtReminder': 'v2'},
      'variants': {
        'debtReminder': [
          {'id': 'v1', 'name': 'أ', 'text': 'عليك {amount}'},
          {'id': 'v2', 'name': 'ب', 'text': 'مطلوب {amount}'},
        ]
      },
      'consents': {
        'S1': {'status': 'optedIn', 'at': '2026-01-01', 'source': 'user'},
        'S2': 'optedOut',
        // صيغة التطبيق القديم: حالة وأنواع.
        'S4': {'status': 'granted', 'types': ['renewal']},
        'S5': {'status': 'denied'},
      },
      'consentHistory': {
        'S1': [
          {'status': 'unknown', 'at': '2025-12-01'},
          {'status': 'optedIn', 'at': '2026-01-01'},
        ]
      },
      'stopped': ['S3'],
      'handled': {'ev-1': '2026-01-01'},
      'comm': {
        'S1': [
          {'eventType': 'debtReminder', 'status': 'sent', 'at': '2026-01-02'}
        ]
      },
      'outbox': [
        {
          'id': 'op-1',
          'kind': 'enqueue',
          'message': {'apiToken': _secret, 'body': 'x'},
        }
      ],
      'revisions': {
        'S1': {'rev': 3, 'fp': 'abc', 'at': 't', 'exp': 'e', 'debt': 1000}
      },
      'opReview': [
        {'id': 'r1', 'status': 'open'}
      ],
      'quietEnabled': true,
      'quietStart': 1320,
      'quietEnd': 540,
      'sendMode': 'auto',
      'emergencyStop': true,
      'emergencyAt': '2026-01-01',
      'reminderWatch': {'ev-1': 'S1'},
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late RelationalEnv env;
  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
  });
  tearDown(() => env.tearDown());

  Future<void> import(String fingerprint) =>
      UnitOfWork(env.db).run((txn) => const MilanoJsonImporter()
          .import(txn.raw, _legacyJson(), fingerprint: fingerprint));

  test('ترحيل كامل إلى جداول wa_* مع استبعاد الأسرار', () async {
    await import('fp-1');

    expect(await env.db.query('wa_servers'), hasLength(1));
    expect(await env.db.query('wa_rules'), hasLength(1));
    expect(await env.db.query('wa_active_templates'), hasLength(1));
    expect(await env.db.query('wa_templates'), hasLength(2));
    final consents = {
      for (final row in await env.db.query('wa_consents'))
        row['subscriber_id']: row
    };
    expect(consents, hasLength(4));
    expect(consents['S4']!['status'], 'optedIn');
    expect(consents['S4']!['types_json'], '["renewal"]');
    expect(consents['S5']!['status'], 'optedOut');
    expect(await env.db.query('wa_consent_history'), hasLength(2));
    expect(await env.db.query('wa_stopped'), hasLength(1));
    expect(await env.db.query('wa_handled_events'), hasLength(1));
    expect(await env.db.query('wa_comm_log'), hasLength(1));
    expect(await env.db.query('wa_revisions'), hasLength(1));
    expect(await env.db.query('wa_op_review'), hasLength(1));
    final outbox = (await env.db.query('wa_outbox')).single;
    expect('${outbox['op_id']}', 'op-1');
    expect('${outbox['payload_json']}', isNot(contains(_secret)));

    final service = WhatsappService(db: env.db);
    final stop = await service.stateValue(WhatsappService.emergencyStopKey);
    expect(stop is Map && stop['active'], isTrue);
    final quiet = await service.quietHours();
    expect(quiet.start, 1320);
    expect(quiet.end, 540);
  });

  test('نفس البصمة idempotent، والمختلفة تُرفض', () async {
    await import('fp-1');
    final before = await env.db.query('wa_consent_history');
    await import('fp-1');
    expect(await env.db.query('wa_consent_history'), hasLength(before.length));

    await expectLater(import('fp-2'), throwsA(isA<MilanoImportConflict>()));
    expect(await env.db.query('wa_consent_history'), hasLength(before.length));
  });
}
