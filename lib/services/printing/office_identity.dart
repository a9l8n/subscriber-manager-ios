import 'dart:convert';
import 'dart:typed_data';

/// هوية المكتب الموحّدة لكل الوصولات: مصدرها إعدادات "معلومات المكتب" القديمة
/// نفسها (officeName/officePhone/officeAddress/officeOpen/officeClose) — بلا إعدادات مكررة.
/// الحقول المضافة فقط: الواتساب، الأيام والعطل، الشعار، عبارة الأسفل، وخيارات الإظهار.
class OfficeIdentity {
  const OfficeIdentity({
    this.name = '',
    this.address = '',
    this.phone = '',
    this.whatsapp = '',
    this.open = '',
    this.close = '',
    this.days = '',
    this.holidays = '',
    this.footer = '',
    this.logo,
    this.showLogo = true,
    this.showAddress = true,
    this.showPhone = true,
    this.showWhatsapp = true,
    this.showHours = true,
    this.showDays = true,
    this.showSerials = false,
  });

  final String name, address, phone, whatsapp, open, close, days, holidays, footer;
  final Uint8List? logo;
  final bool showLogo, showAddress, showPhone, showWhatsapp, showHours, showDays;

  /// كشف السيريالات وMAC في الوصل (اختياري، مُطفأ افتراضياً).
  final bool showSerials;

  static String _s(Object? v) => '${v ?? ''}'.trim();

  factory OfficeIdentity.fromSettings(Map<String, dynamic> settings) {
    Map<String, dynamic> opts = const {};
    final raw = settings['receiptOptions'];
    if (raw is Map) opts = Map<String, dynamic>.from(raw);
    if (raw is String && raw.isNotEmpty) {
      try {
        final d = jsonDecode(raw);
        if (d is Map) opts = Map<String, dynamic>.from(d);
      } catch (_) {}
    }
    bool flag(String k, bool def) => opts[k] is bool ? opts[k] as bool : def;
    Uint8List? logo;
    final l = _s(settings['officeLogo']);
    if (l.isNotEmpty) {
      try {
        logo = base64Decode(l);
      } catch (_) {}
    }
    return OfficeIdentity(
      name: _s(settings['officeName']),
      address: _s(settings['officeAddress']),
      phone: _s(settings['officePhone']),
      whatsapp: _s(settings['officeWhatsapp']),
      open: _s(settings['officeOpen']),
      close: _s(settings['officeClose']),
      days: _s(settings['officeDays']),
      holidays: _s(settings['officeHolidays']),
      footer: _s(settings['receiptFooter']),
      logo: logo,
      showLogo: flag('logo', true),
      showAddress: flag('address', true),
      showPhone: flag('phone', true),
      showWhatsapp: flag('whatsapp', true),
      showHours: flag('hours', true),
      showDays: flag('days', true),
      showSerials: flag('serials', false),
    );
  }

  /// خيارات الإظهار كما تُحفظ في `receiptOptions`.
  Map<String, bool> get options => {
        'logo': showLogo,
        'address': showAddress,
        'phone': showPhone,
        'whatsapp': showWhatsapp,
        'hours': showHours,
        'days': showDays,
        'serials': showSerials,
      };
}
