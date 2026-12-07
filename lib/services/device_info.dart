/// بيانات الجهاز الفنية للمشترك (FAT / FDT / الشركة المصنعة / السيريال) من استجابة `/device`.
///
/// مبدأ التحقق: لا بحث عشوائي بكلمات جزئية ولا اختلاط حقول.
/// - تُقبل أسماء حقول محددة فقط (مطابقة تامة بعد التطبيع)، وفي المستوى الأعلى أو داخل حاويات الجهاز
///   المعروفة (device / ont / onu) فقط، فلا تُؤخذ قيمة من بيانات مشترك أو كيان آخر.
/// - القيمة قبل القبول تُفحَص بالنوع والمعنى (السيريال حروف/أرقام 6–32 وليس MAC ولا IP؛
///   الشركة نص وليس رقماً/MAC؛ FAT/FDT نص قصير).
/// - المرفوض يبقى فارغاً («—») ولا يُخترع؛ ويمكن دمجه مع آخر قيمة محفوظة صحيحة.
class DeviceInfo {
  final String fat, fdt, vendor, serial;
  const DeviceInfo({this.fat = '', this.fdt = '', this.vendor = '', this.serial = ''});

  static const empty = DeviceInfo();

  bool get isEmpty => fat.isEmpty && fdt.isEmpty && vendor.isEmpty && serial.isEmpty;

  static const _containers = {'device', 'ont', 'onu'};

  static const _fatKeys = ['fat', 'fatname'];
  static const _fdtKeys = ['fdt', 'fdtname'];
  static const _vendorKeys = ['ontvendor', 'vendor', 'manufacturer', 'ontmanufacturer'];
  static const _serialKeys = ['ontserial', 'serial', 'serialnumber', 'ontserialnumber'];

  static String _norm(String k) => k.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

  /// قيمة نصية من نص أو خريطة {displayValue/name/value}. القوائم والخرائط المعقدة مرفوضة.
  static String _text(Object? v) {
    if (v is Map) {
      for (final k in const ['displayValue', 'display_value', 'name', 'value']) {
        final x = v[k];
        if (x is String || x is num) return _text(x);
      }
      return '';
    }
    if (v is String || v is num) {
      final t = '$v'.trim();
      return (t.isEmpty || t == 'null' || t == '-' || t == '—') ? '' : t;
    }
    return '';
  }

  static final _mac = RegExp(r'^([0-9a-f]{2}[:\-.]){5}[0-9a-f]{2}$', caseSensitive: false);
  static final _ip = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$');

  static bool _validSerial(String t) =>
      RegExp(r'^[A-Za-z0-9]{6,32}$').hasMatch(t) && !_mac.hasMatch(t) && !_ip.hasMatch(t);
  static bool _validVendor(String t) =>
      t.length >= 2 && t.length <= 40 && !RegExp(r'^[\d\s.:\-]+$').hasMatch(t) && !_mac.hasMatch(t);
  static bool _validPoint(String t) => t.length <= 40 && !_mac.hasMatch(t);

  static String _pick(Map m, List<String> keys, bool Function(String) valid) {
    for (final scope in <Map>[
      m,
      for (final e in m.entries)
        if (e.value is Map && _containers.contains(_norm('${e.key}')))
          e.value as Map,
    ]) {
      for (final want in keys) {
        for (final e in scope.entries) {
          if (_norm('${e.key}') != want) continue;
          final t = _text(e.value);
          if (t.isNotEmpty && valid(t)) return t;
        }
      }
    }
    return '';
  }

  factory DeviceInfo.fromJson(Map? m) {
    if (m == null) return empty;
    return DeviceInfo(
      fat: _pick(m, _fatKeys, _validPoint),
      fdt: _pick(m, _fdtKeys, _validPoint),
      vendor: _pick(m, _vendorKeys, _validVendor),
      serial: _pick(m, _serialKeys, _validSerial),
    );
  }

  /// القيمة الجديدة غير الفارغة تغلب؛ وإلا تبقى المحفوظة (فشل جلب لا يمسح ما عُرف).
  DeviceInfo mergedOver(DeviceInfo older) => DeviceInfo(
        fat: fat.isNotEmpty ? fat : older.fat,
        fdt: fdt.isNotEmpty ? fdt : older.fdt,
        vendor: vendor.isNotEmpty ? vendor : older.vendor,
        serial: serial.isNotEmpty ? serial : older.serial,
      );

  Map<String, String> toJson() => {
        if (fat.isNotEmpty) 'fat': fat,
        if (fdt.isNotEmpty) 'fdt': fdt,
        if (vendor.isNotEmpty) 'vendor': vendor,
        if (serial.isNotEmpty) 'serial': serial,
      };

  static DeviceInfo fromStored(Object? v) => v is Map
      ? DeviceInfo(
          fat: '${v['fat'] ?? ''}',
          fdt: '${v['fdt'] ?? ''}',
          vendor: '${v['vendor'] ?? ''}',
          serial: '${v['serial'] ?? ''}')
      : empty;
}
