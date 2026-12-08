import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/server/domain/settings_policy.dart';

void main() {
  group('تصنيف حساسية مفاتيح الإعدادات', () {
    test('الأسرار المعروفة والأنماط السرّية لا تُعرض أبداً', () {
      for (final key in [
        'portalPassword',
        'ftthPassword',
        'googleRefreshToken',
        'accessToken',
        'refreshToken',
        'googleClientId',
        'anyFutureApiKey',
        'some_secret_value',
        'devicePin',
        'cardNumber',
      ]) {
        expect(SettingsPolicy.classify(key), SettingSensitivity.secret,
            reason: key);
      }
    });

    test('المفاتيح المشتقة أو المملوكة لنظام آخر داخلية', () {
      for (final key in [
        'ftthHistory',
        'ftthDebts',
        'ownerLedger',
        'signalCache',
        'whatsappQueue',
        'deletedOps',
        'auditCorrections',
      ]) {
        expect(SettingsPolicy.classify(key), SettingSensitivity.internal,
            reason: key);
      }
    });

    test('البيانات الشخصية والجهازية حساسة وتتطلب المالك', () {
      for (final key in [
        'cloudBackupGoogleEmail',
        'ftthPartnerId',
        'ftthDeviceInfo',
        'ftthDeviceKeys',
        'onuIp',
        'officeLocation',
      ]) {
        expect(SettingsPolicy.classify(key), SettingSensitivity.sensitive,
            reason: key);
      }
    });

    test('إعدادات الواجهة المعروفة قياسية', () {
      for (final key in [
        'themeMode',
        'themeName',
        'prices',
        'messageTemplates',
        'notifyOnDebt',
        'whatsappMode',
        'officeName',
      ]) {
        expect(SettingsPolicy.classify(key), SettingSensitivity.standard,
            reason: key);
      }
    });

    test('أي مفتاح غير مصنّف فشل مغلق', () {
      expect(SettingsPolicy.classify('brandNewSetting'),
          SettingSensitivity.internal);
      expect(SettingsPolicy.classify(''), SettingSensitivity.internal);
    });
  });
}
