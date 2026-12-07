// M7: هوية ONT، صلاحية القراءة الضوئية، منع القراءة الأقدم، تبديل الجهاز،
// وعلاقة المشترك بـFAT/FDT بقفل إصدار.
@Tags(['integration'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/core/optical_signal.dart';
import 'package:wakeel_app/data/network/network_repository.dart';
import 'package:wakeel_app/data/ont/ont_service.dart';
import 'package:wakeel_app/data/write/write_errors.dart';

import '../support/relational_env.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late RelationalEnv env;
  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
  });
  tearDown(() => env.tearDown());

  test('تصنيف القراءة: -40 ليست قياساً صالحاً', () {
    expect(OntService.validityOf(null), OntReadingValidity.invalid);
    expect(OntService.validityOf(double.nan), OntReadingValidity.invalid);
    expect(OntService.validityOf(0), OntReadingValidity.invalid);
    // الدليل المحلي: legacy `SignalCache.validRx` يقبل -40 رقماً، و
    // `OpticalSignal.classify` يعدّها سيئة. لا دليل على أنها sentinel قطع،
    // لذلك «مشبوهة» لا صالحة ولا غير صالحة.
    expect(OntService.validityOf(-40), OntReadingValidity.suspect);
    expect(OntService.validityOf(-41), OntReadingValidity.suspect);
    expect(OntService.validityOf(-35), OntReadingValidity.weak);
    expect(OntService.validityOf(-25), OntReadingValidity.weak);
    expect(OntService.validityOf(-20), OntReadingValidity.valid);
    expect(OntService.validityOf(-5), OntReadingValidity.valid);
    // لا يُستنتج أن -40 إشارة ضعيفة حقيقية.
    expect(OpticalSignal.classify(-40), OpticalLevel.bad);
  });

  test('قراءة صالحة تُحفظ كأحدث', () async {
    final service = OntService(db: env.db);
    final outcome = await service.recordReading(
      subscriberId: 'sub-1',
      username: 'u1',
      deviceKey: 's:SN1',
      status: 'Up',
      rxPower: -20,
      readAt: DateTime.utc(2026, 1, 1, 10),
      source: 'detail',
    );
    expect(outcome.validity, OntReadingValidity.valid);
    expect(outcome.storedAsLatest, isTrue);
    final latest = await service.latestFor('sub-1');
    expect(latest?.rxPower, -20);
    expect(await service.history('sub-1'), hasLength(1));
  });

  test('القراءة غير الصالحة لا تستبدل آخر قراءة صالحة', () async {
    final service = OntService(db: env.db);
    await service.recordReading(
        subscriberId: 'sub-1', username: 'u1', deviceKey: 's:SN1',
        status: 'Up', rxPower: -20, readAt: DateTime.utc(2026, 1, 1, 10),
        source: 'detail');
    final bad = await service.recordReading(
        subscriberId: 'sub-1', username: 'u1', deviceKey: 's:SN1',
        status: 'Down', rxPower: 0, readAt: DateTime.utc(2026, 1, 1, 11),
        source: 'sync');
    expect(bad.validity, OntReadingValidity.invalid);
    expect(bad.storedAsLatest, isFalse);
    final latest = await service.latestFor('sub-1');
    expect(latest?.rxPower, -20);
    final history = await service.history('sub-1');
    expect(history, hasLength(2));
    final invalid = history.firstWhere((r) => r.readAt.contains('11:'));
    expect(invalid.rxPower, isNull);
    expect(invalid.values['invalid_reason'], 'invalid_optical_value');
  });

  test('‎-40 مشبوهة: تُحفظ خاماً، لا تستبدل الأحدث، ولا تنبّه', () async {
    final service = OntService(db: env.db);
    await service.recordReading(
        subscriberId: 'sub-1', username: 'u1', deviceKey: 's:SN1',
        status: 'Up', rxPower: -20, readAt: DateTime.utc(2026, 1, 1, 10),
        source: 'detail');
    final suspect = await service.recordReading(
        subscriberId: 'sub-1', username: 'u1', deviceKey: 's:SN1',
        status: 'Down', rxPower: -40, readAt: DateTime.utc(2026, 1, 1, 11),
        source: 'sync');
    expect(suspect.validity, OntReadingValidity.suspect);
    expect(suspect.storedAsLatest, isFalse);
    expect(OntService.drivesWeakAlert(suspect.validity), isFalse,
        reason: '‎-40 لا تولّد تنبيه إشارة ضعيفة بلا دليل');
    expect((await service.latestFor('sub-1'))?.rxPower, -20);
    final raw = (await service.history('sub-1'))
        .firstWhere((r) => r.readAt.contains('11:'));
    expect(raw.rxPower, -40, reason: 'لم تُحفظ القيمة الخام');
    expect(raw.values['valid'], 0);
    expect(raw.values['invalid_reason'], 'suspect_sentinel');
  });

  test('القراءة الأقدم لا تستبدل الأحدث', () async {
    final service = OntService(db: env.db);
    await service.recordReading(
        subscriberId: 'sub-1', username: 'u1', deviceKey: 's:SN1',
        status: 'Up', rxPower: -20, readAt: DateTime.utc(2026, 1, 1, 12),
        source: 'detail');
    final stale = await service.recordReading(
        subscriberId: 'sub-1', username: 'u1', deviceKey: 's:SN1',
        status: 'Up', rxPower: -25, readAt: DateTime.utc(2026, 1, 1, 11),
        source: 'sync');
    expect(stale.stale, isTrue);
    expect(stale.storedAsLatest, isFalse);
    expect((await service.latestFor('sub-1'))?.rxPower, -20);
  });

  test('تبديل الجهاز يؤرشف تاريخ الجهاز القديم', () async {
    final service = OntService(db: env.db);
    await service.recordReading(
        subscriberId: 'sub-1', username: 'u1', deviceKey: 's:OLD',
        status: 'Up', rxPower: -20, readAt: DateTime.utc(2026, 1, 1, 10),
        source: 'detail');
    await service.recordReading(
        subscriberId: 'sub-1', username: 'u1', deviceKey: 's:NEW',
        status: 'Up', rxPower: -19, readAt: DateTime.utc(2026, 1, 2, 10),
        source: 'detail');
    final archived = await service.archivedDevices('sub-1');
    expect(archived, hasLength(1));
    expect(archived.single.deviceKey, 's:OLD');
    expect((await service.latestFor('sub-1'))?.deviceKey, 's:NEW');
  });

  test('FAT/FDT: تعيين وقفل إصدار ومنع اللقطة القديمة', () async {
    final repo = NetworkRepository();
    await repo.putFat(env.db, fatId: 'FAT-1', zone: 'Z1', label: 'فات 1');
    final rev = await repo.assign(env.db, 'sub-1',
        fatId: 'FAT-1', fdtId: 'FDT-1', zone: 'Z1');
    expect(rev, 1);
    expect((await repo.of(env.db, 'sub-1'))?['fat_id'], 'FAT-1');

    await expectLater(
      repo.assign(env.db, 'sub-1', fatId: 'FAT-2', expectedRevision: 0),
      throwsA(isA<StaleWriteException>()),
    );
    await repo.assign(env.db, 'sub-1', fatId: 'FAT-2', expectedRevision: 1);
    expect((await repo.of(env.db, 'sub-1'))?['fat_id'], 'FAT-2');
    expect(await repo.subscribersOfFat(env.db, 'FAT-2'), hasLength(1));
  });
}
