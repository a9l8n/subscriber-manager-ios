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

  test('أسماء بديلة وحقول متداخلة', () {
    final d = DeviceInfo.fromJson({
      'ont': {
        'manufacturer': {'name': 'ZTE'},
        'serialNumber': 'ZTEG1234',
      },
      'network': {'FDT': 'D7', 'fatName': 'F2'},
    });
    expect([d.fat, d.fdt, d.vendor, d.serial], ['F2', 'D7', 'ZTE', 'ZTEG1234']);
  });

  test('لا اختلاط بين الحقول: MAC ليس سيريال والقيم الفارغة تبقى فارغة', () {
    final d = DeviceInfo.fromJson({
      'macAddress': 'AA:BB:CC:DD:EE:FF',
      'ontSerial': null,
      'fat': '-',
      'ontVendor': '',
    });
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
