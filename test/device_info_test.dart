import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/device_info.dart';

void main() {
  test('المفاتيح المعتادة وخرائط displayValue', () {
    final d = DeviceInfo.fromJson({
      'fat': {'id': '9', 'displayValue': 'FAT3'},
      'fdt': {'displayValue': 'FDT-12'},
      'ontVendor': 'Huawei',
      'ontSerial': '48575443ABCD',
    });
    expect([d.fat, d.fdt, d.vendor, d.serial],
        ['FAT3', 'FDT-12', 'Huawei', '48575443ABCD']);
  });

  test('حاويات الجهاز المعروفة مقبولة، وغيرها (بيانات كيان آخر) مرفوضة', () {
    final d = DeviceInfo.fromJson({
      'ont': {
        'manufacturer': {'name': 'ZTE'},
        'serialNumber': 'ZTEG1234',
      },
      'customer': {'fat': 'NOT-MINE', 'serial': 'CUSTOMER99'},
      'network': {'FDT': 'D7'},
    });
    expect([d.fat, d.fdt, d.vendor, d.serial], ['', '', 'ZTE', 'ZTEG1234']);
  });

  test('تحقق النوع والمعنى: MAC/IP ليس سيريال، ورقم ليس شركة', () {
    final d = DeviceInfo.fromJson({
      'ontSerial': 'AA:BB:CC:DD:EE:FF',
      'serial': '10.0.0.5',
      'ontVendor': '12345',
      'vendor': 'Huawei',
    });
    expect(d.serial, '');
    expect(d.vendor, 'Huawei');
  });

  test('لا بحث بكلمات جزئية: fatal/serialize لا تُعتبر FAT/SERIAL', () {
    final d = DeviceInfo.fromJson({'fatalError': 'x', 'serializeMode': 'y'});
    expect(d.isEmpty, isTrue);
  });

  test('الدمج: الجديد الفارغ لا يمسح المحفوظ', () {
    const old = DeviceInfo(fat: 'FAT1', serial: 'S1', vendor: 'V');
    final merged = const DeviceInfo(fdt: 'D1', serial: 'S2').mergedOver(old);
    expect([merged.fat, merged.fdt, merged.vendor, merged.serial],
        ['FAT1', 'D1', 'V', 'S2']);
  });

  test('التخزين والاسترجاع', () {
    const d = DeviceInfo(fat: 'F', fdt: 'D', vendor: 'V', serial: 'S');
    final back = DeviceInfo.fromStored(d.toJson());
    expect(back.toJson(), d.toJson());
    expect(DeviceInfo.fromStored(null).isEmpty, isTrue);
  });
}
