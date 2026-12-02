/// بيانات الجهاز الفنية للمشترك (FAT / FDT / الشركة المصنعة / السيريال) من استجابة `/device`.
///
/// أسماء الحقول بالاستجابة قد تختلف (ontSerial / serialNumber …) أو تأتي كخريطة
/// {id, displayValue}؛ لذلك يُطابَق الاسم بعد التطبيع وبحث متداخل محدود، بدل مفتاح ثابت واحد.
/// القيمة المفقودة تبقى فارغة (لا تُخترع) ويمكن دمجها مع آخر قيمة محفوظة.
class DeviceInfo {
  final String fat, fdt, vendor, serial;
  const DeviceInfo({this.fat = '', this.fdt = '', this.vendor = '', this.serial = ''});

  static const empty = DeviceInfo();

  bool get isEmpty => fat.isEmpty && fdt.isEmpty && vendor.isEmpty && serial.isEmpty;

  static String _norm(String k) => k.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

  static String _text(Object? v, [int depth = 0]) {
    if (v == null || depth > 3) return '';
    if (v is Map) {
      for (final k in const ['displayValue', 'display_value', 'name', 'value', 'id']) {
        final t = _text(v[k], depth + 1);
        if (t.isNotEmpty) return t;
      }
      return '';
    }
    if (v is List) {
      return v.map((e) => _text(e, depth + 1)).where((e) => e.isNotEmpty).join('، ');
    }
    final t = '$v'.trim();
    return (t.isEmpty || t == 'null' || t == '-' || t == '—') ? '' : t;
  }

  /// يبحث بأسماء مفضّلة أولاً (مطابقة تامة بعد التطبيع) ثم بأي مفتاح يحوي [contains].
  static String _find(Object? m, List<String> exact, List<String> contains,
      {List<String> exclude = const [], int depth = 0}) {
    if (m is! Map || depth > 3) return '';
    final entries = [for (final e in m.entries) (_norm('${e.key}'), e.value)];
    for (final x in exact) {
      for (final e in entries) {
        if (e.$1 == x) {
          final t = _text(e.$2);
          if (t.isNotEmpty) return t;
        }
      }
    }
    for (final e in entries) {
      if (exclude.any(e.$1.contains)) continue;
      if (contains.any(e.$1.contains)) {
        final t = _text(e.$2);
        if (t.isNotEmpty) return t;
      }
    }
    for (final e in m.values) {
      if (e is Map) {
        final t = _find(e, exact, contains, exclude: exclude, depth: depth + 1);
        if (t.isNotEmpty) return t;
      }
    }
    return '';
  }

  factory DeviceInfo.fromJson(Map? m) {
    if (m == null) return empty;
    return DeviceInfo(
      fat: _find(m, const ['fat', 'fatname', 'fatbox'], const ['fat'],
          exclude: const ['fatal', 'default', 'fattr']),
      fdt: _find(m, const ['fdt', 'fdtname'], const ['fdt']),
      vendor: _find(
          m,
          const ['ontvendor', 'vendor', 'manufacturer', 'ontmanufacturer', 'vendorname', 'brand'],
          const ['vendor', 'manufactur']),
      serial: _find(
          m,
          const ['ontserial', 'serial', 'serialnumber', 'ontserialnumber', 'ontsn', 'sn'],
          const ['serial']),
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
