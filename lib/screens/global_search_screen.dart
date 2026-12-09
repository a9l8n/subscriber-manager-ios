import '../services/messaging/milano_catalog.dart';
import '../core/i18n.dart';
import 'external_activations_screen.dart';
import 'finance_audit_screen.dart';
import 'ops_log_screen.dart';
import 'prices_screen.dart';
import 'subscribers_screen.dart';
import 'debt_control_screen.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../services/smart/arabic_text.dart';
import 'financial_center_screen.dart';
import 'insights_screens.dart';
import 'link_panel_screen.dart';
import 'milano/whatsapp_center_screen.dart';
import 'month_archive_screen.dart';
import 'notification_center_screen.dart';
import 'owner_ledger_screen.dart';
import 'settings_screen.dart';
import 'shell.dart';
import 'speed_test_screen.dart';
import 'tickets_screen.dart';
import '../models/subscriber.dart';
import '../services/app_state.dart';
import 'subscriber_detail_screen.dart';
import '../core/semantic_colors.dart';

// Search only public labels and aliases, never stored setting values.
const _settingsSections = [
  ('إعدادات الاشتراك', 'الإعدادات', 'نظام 30 يوم ثابت نظام الشهر مدة'),
  ('إعدادات العرض', 'الإعدادات / المظهر', 'ثيم لون الوضع الداكن رقم على أيقونة التطبيق إظهار الدين في البطاقات التاريخ والوقت شارة تذكير الدين راجع الشركة عن كل مشترك مفعّل'),
  ('تخصيص الشريط السفلي', 'الإعدادات / المظهر', 'تنقل ترتيب تبويبات المالية الشبكة'),
  ('الأسعار', 'الإعدادات / الاشتراك', 'السعر الافتراضي لكل الباقات تكلفة'),
  ('بيانات المكتب (تدخل الرسائل تلقائياً)', 'مركز الواتساب / الإعدادات', 'اسم رقم وقت فتح إغلاق المكتب الموقع العنوان الخريطة'),
  ('إرسال إشعارات واتساب تلقائياً', 'مركز الواتساب / الإعدادات', 'الإرسال اليدوي من الموبايل طريقة إرسال رسائل العمليات عند إضافة دين عند تسديد الدين تجديد تمديد إخفاء الوقت الساعات اعتماد القوالب الرسمية استعادة القوالب السابقة'),
  ('إعدادات النانو', 'الإعدادات / الشبكة', 'Nano باور إظهار معلومات الإشارة المتوفرة ربط أجهزة'),
  ('التنبيهات', 'الإعدادات / إشعارات الجهاز', 'تذكير قرب انتهاء الاشتراك تنبيه عطل الفات عدد المنقطعين تذكير الديون المسجلة'),
  ('إقفال الحساب والأرشيف', 'الإعدادات / المالية', 'إقفال الحساب نهاية الدورة أرشيف الشهور'),
  ('الأمان', 'الإعدادات / النظام', 'قفل التطبيق ببصمة الوجه اطلب البصمة بعد غياب Face ID'),
  ('النسخ والاستعادة', 'الإعدادات / الأمان والنسخ', 'نسخة احتياطية باك اب رفع نسخة حفظ استعادة نسخ سابقة Google Drive iCloud ويندوز'),
  ('معلومات التطبيق', 'الإعدادات / النظام', 'إصدار تطوير تخزين'),
];

/// بحث شامل: المشتركون (الاسم، اليوزر، الهاتف، الباقة، الجهاز، IP …) والحركات المالية.
class GlobalSearchScreen extends StatefulWidget {
  const GlobalSearchScreen({super.key, this.settingsTools = const []});

  final List<SettingsTool> settingsTools;
  @override
  State<GlobalSearchScreen> createState() => _GlobalSearchScreenState();
}

class _GlobalSearchScreenState extends State<GlobalSearchScreen> {
  final _c = TextEditingController();

  void _onState() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    AppState.i.addListener(_onState);
  }

  @override
  void dispose() {
    AppState.i.removeListener(_onState);
    _debounce?.cancel();
    _c.dispose();
    super.dispose();
  }

  Timer? _debounce;
  String _query = '';
  final _index = Expando<({String text, String normalized})>();

  List<String> get _recent {
    final raw = AppState.i.settings['smartSearchRoutes'];
    return raw is List ? raw.whereType<String>().toList() : [];
  }

  Future<void> _saveHistory(List<String> routes) async {
    try {
      await AppState.i.setSetting('smartSearchRoutes', routes);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(Tr.t('تعذّر حفظ سجل البحث المحلي'))),
        );
      }
    }
  }

  void _openDestination(String title, WidgetBuilder builder) {
    final recent =
        [title, ..._recent.where((item) => item != title)].take(8).toList();
    unawaited(_saveHistory(recent));
    Navigator.of(context).push(MaterialPageRoute<void>(builder: builder));
  }

  static String _norm(String s) => ArabicText.normalize(s);

  List<({String title, String path, String keywords, WidgetBuilder open})>
      _destinations() => [
            (
              title: Tr.t('دفتر المالك والصندوق'),
              path: 'المالية',
              keywords: 'فلوس حساب نقد رصيد مطابقة',
              open: (_) => const OwnerLedgerScreen()
            ),
            (
              title: Tr.t('إدارة المديونين'),
              path: 'المالية / الخدمة',
              keywords: 'دين قطع النت استئناف استثناء',
              open: (_) => const DebtControlScreen()
            ),
            (
              title: Tr.t('تسجيل تسديد'),
              path: 'المالية / الإجراءات',
              keywords: 'واصل قبض دين',
              open: (_) => const DebtorsScreen(mode: DebtorsMode.payment)
            ),
            (
              title: Tr.t('مركز العمليات المالية'),
              path: 'المالية',
              keywords: 'فلوس دين تدقيق',
              open: (_) => const FinancialCenterScreen()
            ),
            (
              title: Tr.t('الأرباح والراجع'),
              path: 'المالية',
              keywords: 'فلوس راجع',
              open: (_) => const ProfitStatsScreen()
            ),
            (
              title: Tr.t('المصروفات'),
              path: 'المالية',
              keywords: 'فلوس ايجار رواتب',
              open: (_) => const ExpenseLedgerScreen()
            ),
            (
              title: Tr.t('أرشيف الشهور'),
              path: 'المالية / السجلات',
              keywords: 'قديم دين اغلاق',
              open: (_) => const MonthArchiveScreen()
            ),
            for (final (title, tab, terms) in [
              ('طابور الواتساب', CenterTab.queue, 'رسائل تذكير مجدولة'),
              ('سجل الرسائل', CenterTab.log, 'مرسلة واتساب'),
              ('قواعد الإرسال', CenterTab.rules, 'تذكير واتساب'),
              ('قوالب الواتساب', CenterTab.templates, Tr.p('نص قوالب رسائل {0}', [MilanoCatalog.kinds.map((kind) => kind.label).join(' ')])),
              ('ربط MILANO Connect', CenterTab.servers, 'سيرفر خادم gateway اساسي احتياطي اتصال Tailscale LAN'),
              ('حالة الواتساب', CenterTab.status, 'ايقاف طارئ وضع مراجعة تجربة مزامنة فحص القواعد'),
              ('المكتب وقنوات الدفع', CenterTab.office, 'رقم مكتب ماستر زين كاش طرق دفع'),
            ])
              (
                title: title,
                path: 'مركز الواتساب',
                keywords: terms,
                open: (_) => WhatsAppCenterScreen(initialTab: tab)
              ),
            (
              title: Tr.t('إعدادات الرسائل والتنبيهات'),
              path: 'مركز الواتساب / الإعدادات',
              keywords: 'ارسال يدوي موبايل واتساب',
              open: (_) => Scaffold(
                  appBar:
                      AppBar(title: Text(Tr.t('إعدادات الرسائل والتنبيهات'))),
                  body:
                      SettingsScreen(messagingOnly: true, onLocalLogout: () {}))
            ),
            (
              title: Tr.t('ربط حساب المشروع الوطني'),
              path: 'الإعدادات',
              keywords: 'بوابة ftth',
              open: (_) => const LinkPanelScreen()
            ),
            (
              title: Tr.t('فحص السرعة'),
              path: 'الشبكة',
              keywords: 'نت تحميل رفع',
              open: (_) => const SpeedTestScreen()
            ),
            (
              title: Tr.t('الفاتات FAT'),
              path: 'الشبكة',
              keywords: 'باور اشارة ضوئية',
              open: (_) => const FatMapScreen()
            ),
            (
              title: Tr.t('الصيانة'),
              path: 'الإجراءات',
              keywords: 'تذاكر عطل مشكلة',
              open: (_) => const TicketsScreen()
            ),
            (
              title: Tr.t('الإشعارات'),
              path: 'السجلات',
              keywords: 'تنبيهات',
              open: (_) => const NotificationCenterScreen()
            ),
            (
              title: Tr.t('الاشتراكات المنتهية'),
              path: 'المشتركون',
              keywords: 'مخلصين تجديد انتهى',
              open: (_) => const SubscribersScreen(initialFilter: 'expired')
            ),
            for (final (section, path, terms) in _settingsSections)
              (
                title: section == 'إعدادات العرض' ? 'المظهر' : section,
                path: path,
                keywords: terms,
                open: (_) => Scaffold(
                    appBar: AppBar(title: Text(section == 'إعدادات العرض' ? 'المظهر' : 'الإعدادات')),
                    body: SettingsScreen(
                        initialSection: section, onLocalLogout: () {}))
              ),
            for (final (title, path, terms, page) in <(String, String, String, WidgetBuilder)>[
              ('الملاحظات', 'الإجراءات', 'ملاحظة كتابة', (_) => const NotesScreen()),
              ('التقارير', 'السجلات', 'إحصائيات أعداد الاشتراكات', (_) => const ReportScreen()),
              ('تدقيق المالية', 'المالية', 'تصحيحات محاسبة رصيد', (_) => const FinanceAuditScreen()),
              ('سجل العمليات المحلية', 'السجلات', 'عمليات قبض تفعيل تمديد', (_) => const OperationsLogScreen()),
              ('سجل عمليات البوابة', 'السجلات', 'المشروع الوطني عمليات', (_) => const OpsLogScreen()),
              ('التفعيلات الخارجية', 'المالية / السجلات', 'تفعيل خارجي انتظار مراجعة', (_) => const ExternalActivationsScreen()),
              ('تعديل الأسعار', 'الإعدادات / الأسعار', 'أسعار الباقات تكلفة تعديل سعر', (_) => const PricesScreen()),
              ('التذكيرات الذكية', 'المشتركون', 'تذكير قرب انتهاء مديون مؤهل', (_) => const ReminderSectionsScreen()),
              ('المجموعات المحفوظة', 'المشتركون / الفلاتر المتقدمة', 'مجموعة فلتر ترتيب', (_) => const SubscribersScreen(openAdvancedFilters: true)),
            ])
              (title: title, path: path, keywords: terms, open: page),
            for (final tool in widget.settingsTools)
              (
                title: tool.title,
                path: 'الإعدادات / أدوات ومعلومات',
                keywords: tool.title.contains('إكسل') ? 'excel ملف جدول' : '',
                open: (_) => Scaffold(
                  appBar: AppBar(title: Text(Tr.t('أدوات ومعلومات'))),
                  body: SettingsScreen(initialTool: tool.title,
                    tools: widget.settingsTools, onLocalLogout: () {}),
                ),
              ),
            (
              title: Tr.t('الإعدادات'),
              path: 'النظام',
              keywords: 'مظهر ثيم لون نسخة نسخ استعادة',
              open: (_) => Scaffold(
                  appBar: AppBar(title: Text(Tr.t('الإعدادات'))),
                  body: SettingsScreen(tools: widget.settingsTools, onLocalLogout: () {}))
            ),
          ];

  Subscriber _toSub(Map<String, dynamic> row, AppState st) {
    final self = row['self'];
    final id = self is Map ? '${self['id'] ?? ''}' : '';
    final item = Subscriber.fromPortal(
      row,
      suspended: st.subscriptionSuspended(id),
      debt: st.debtFor(id, username: '${row['username'] ?? ''}'),
    );
    final bundle = row['bundle'];
    final plan = bundle is Map
        ? '${bundle['displayValue'] ?? bundle['name'] ?? ''}'.trim()
        : '${bundle ?? ''}'.trim();
    final saved = st.settings['prices'];
    if (saved is Map && saved[plan] != null) {
      item.price = double.tryParse('${saved[plan]}') ?? item.price;
    }
    return item;
  }

  @override
  Widget build(BuildContext context) {
    final st = AppState.i;
    final q = _query;
    final words = q.split(' ');
    final history = _recent;
    final routes = _destinations();
    final recentRoutes = [
      for (final title in history)
        for (final route in routes)
          if (route.title == title) route
    ];
    final destinations = q.isEmpty
        ? <({String title, String path, String keywords, WidgetBuilder open})>[]
        : routes
            .where((item) => words.every(
                _norm('${item.title} ${item.path} ${item.keywords}').contains))
            .toList();
    final subs = <Subscriber>[];
    final txs = <Map<String, dynamic>>[];
    if (q.isNotEmpty) {
      for (final row in st.subs) {
        final self = row['self'];
        final id = self is Map ? '${self['id'] ?? ''}' : '${row['id'] ?? ''}';
        final customer = row['customer'];
        final name = customer is Map ? customer['displayValue'] : row['name'];
        final info = st.deviceInfoFor(id);
        final text =
            '$id $name ${row['username'] ?? ''} ${row['localPhone'] ?? ''} '
            '${customer is Map ? customer['phoneNumber'] ?? customer['phone'] ?? '' : ''} '
            '${row['ipAddress'] ?? row['ip'] ?? ''} ${row['macAddress'] ?? row['mac'] ?? ''} ${st.fatLabel(id)} ${info.fdt}';
        final entry = _index[row];
        final hay = entry?.text == text ? entry!.normalized : _norm(text);
        _index[row] = (text: text, normalized: hay);
        if (words.every(hay.contains)) subs.add(_toSub(row, st));
        if (subs.length >= 200) break;
      }
      for (final t in st.transactions.reversed) {
        final hay = _norm(
            '${t['customerName'] ?? ''} ${t['description'] ?? ''} '
            '${t['username'] ?? ''} ${t['amount'] ?? ''} ${t['category'] ?? ''} '
            '${t['receivedFrom'] ?? ''}');
        if (words.every(hay.contains)) txs.add(t);
        if (txs.length >= 30) break;
      }
    }
    final cs = Theme.of(context).colorScheme;
    final money = NumberFormat('#,##0', 'en');
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: TextField(
          controller: _c,
          autofocus: true,
          onChanged: (v) {
            _debounce?.cancel();
            _debounce = Timer(const Duration(milliseconds: 150), () {
              if (mounted) setState(() => _query = _norm(v));
            });
          },
          decoration: InputDecoration(
            hintText: Tr.t('ابحث عن أي شي بالتطبيق…'),
            border: InputBorder.none,
            suffixIcon: _c.text.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => setState(_c.clear)),
          ),
        ),
      ),
      bottomNavigationBar: st.fatLoading
          ? Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                  Tr.p('دا يحمّل بيانات الـ FAT: {0}/{1}', [st.fatDone, st.fatTotal]),
                  textAlign: TextAlign.center),
            )
          : null,
      body: q.isEmpty
          ? recentRoutes.isEmpty
              ? Center(child: Text(Tr.t('اكتب أي كلمة للبحث بكل التطبيق')))
              : ListView(children: [
                  ListTile(
                      title: Text(Tr.t('الوجهات الأخيرة')),
                      trailing: TextButton(
                          onPressed: () => _saveHistory([]),
                          child: Text(Tr.t('مسح')))),
                  for (final item in recentRoutes)
                    ListTile(
                        title: Text(item.title),
                        subtitle: Text(item.path),
                        onTap: () => _openDestination(item.title, item.open)),
                ])
          : subs.isEmpty && txs.isEmpty && destinations.isEmpty
              ? Center(child: Text(Tr.t('ما لقيت نتيجة')))
              : ListView(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 30),
                  children: [
                    for (final item in destinations)
                      ListTile(
                          title: Text(item.title),
                          subtitle: Text(item.path),
                          trailing: const Icon(Icons.chevron_left),
                          onTap: () => _openDestination(item.title, item.open)),
                    if (subs.isNotEmpty) ...[
                      Text(Tr.p('المشتركون ({0})', [subs.length]),
                          style: const TextStyle(
                              fontWeight: FontWeight.w800, fontSize: 15)),
                      const SizedBox(height: 6),
                      for (final s in subs)
                        Card(
                          child: ListTile(
                            title: Text(s.name,
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text(
                                '${s.username}${s.phone.isEmpty ? '' : ' · ${s.phone}'}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                            trailing: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text(Tr.p('{0} يوم', [s.daysLeft]),
                                    style: TextStyle(
                                        fontWeight: FontWeight.w800,
                                        color: s.status == SubStatus.expired
                                            ? SemanticColors.of(context).bad
                                            : cs.primary)),
                                if (s.debt > 0)
                                  Text(Tr.p('دين {0}', [money.format(s.debt)]),
                                      style: TextStyle(
                                          fontSize: 12,
                                          color:
                                              SemanticColors.of(context).bad)),
                              ],
                            ),
                            onTap: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                  builder: (_) =>
                                      SubscriberDetailScreen(sub: s)),
                            ),
                          ),
                        ),
                    ],
                    if (txs.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Text(Tr.p('الحركات ({0})', [txs.length]),
                          style: const TextStyle(
                              fontWeight: FontWeight.w800, fontSize: 15)),
                      const SizedBox(height: 6),
                      for (final t in txs)
                        Card(
                          child: ListTile(
                            title: Text(
                                '${t['customerName'] ?? t['category'] ?? t['description'] ?? '—'}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                            subtitle: Text(
                                '${t['date'] ?? ''} · ${t['description'] ?? t['type'] ?? ''}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                            trailing: Text(
                                money.format(
                                    double.tryParse('${t['amount']}') ?? 0),
                                style: const TextStyle(
                                    fontWeight: FontWeight.w800)),
                          ),
                        ),
                    ],
                  ],
                ),
    );
  }
}
