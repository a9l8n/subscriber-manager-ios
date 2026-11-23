import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui show TextDirection;

import 'package:cryptography/cryptography.dart';
import 'package:excel/excel.dart' as xl;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:material_ui/material_ui.dart';

import 'data/local_store.dart';
import 'data/message_templates.dart';
import 'services/local_notifications.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  Intl.defaultLocale = 'ar_IQ';
  final controller = AppController();
  await controller.initialize();
  runApp(AgentPortalApp(controller: controller));
}

class AppController extends ChangeNotifier {
  static const _secureStorage = FlutterSecureStorage();
  static const _accountPhoneKey = 'localAccount.phone';
  static const _accountSaltKey = 'localAccount.salt';
  static const _accountHashKey = 'localAccount.passwordHash';
  static const _rememberKey = 'localAccount.remember';

  Map<String, dynamic> data = LocalStore.emptyState();
  bool ready = false;
  bool hasLocalAccount = false;
  bool authenticated = false;
  bool remembered = false;
  String accountPhone = '';
  String? lastError;
  Timer? _icloudSaveTimer;

  List<Map<String, dynamic>> get customers => _list(data['customers']);
  List<Map<String, dynamic>> get transactions => _list(data['transactions']);
  Map<String, dynamic> get settings =>
      Map<String, dynamic>.from(data['settings'] as Map);
  bool get dark => settings['themeMode'] == 'dark';

  Future<void> initialize() async {
    await LocalNotifications.instance.initialize();
    data = await LocalStore.instance.read();
    accountPhone = await _secureStorage.read(key: _accountPhoneKey) ?? '';
    hasLocalAccount = (await _secureStorage.read(key: _accountHashKey)) != null;
    remembered = await _secureStorage.read(key: _rememberKey) == 'true';
    authenticated = hasLocalAccount && remembered;
    ready = true;
    await _syncNotifications();
    notifyListeners();
  }

  Future<void> createLocalAccount(String phone, String password) async {
    final normalizedPhone = phone.replaceAll(RegExp(r'[^0-9+]'), '');
    if (!RegExp(r'^\+?\d{7,15}$').hasMatch(normalizedPhone)) {
      throw Exception('أدخل رقم هاتف صحيحًا');
    }
    if (password.length < 6 || password.length > 32) {
      throw Exception('كلمة المرور لازم تكون من 6 إلى 32 حرفًا أو رقمًا');
    }
    if (hasLocalAccount) throw Exception('يوجد حساب محلي على هذا الجهاز');
    final salt = List<int>.generate(
      16,
      (_) => SecureRandom.system.nextInt(256),
    );
    final hash = await _derivePasswordHash(password, salt);
    await _secureStorage.write(key: _accountPhoneKey, value: normalizedPhone);
    await _secureStorage.write(key: _accountSaltKey, value: base64Encode(salt));
    await _secureStorage.write(key: _accountHashKey, value: hash);
    accountPhone = normalizedPhone;
    hasLocalAccount = true;
    authenticated = true;
    remembered = false;
    data['settings'] = {...settings, 'agentPhone': normalizedPhone};
    await LocalStore.instance.write(data);
    notifyListeners();
  }

  Future<void> signIn(
    String phone,
    String password, {
    required bool rememberMe,
  }) async {
    final savedPhone = await _secureStorage.read(key: _accountPhoneKey) ?? '';
    final savedSalt = await _secureStorage.read(key: _accountSaltKey);
    final savedHash = await _secureStorage.read(key: _accountHashKey);
    if (savedSalt == null || savedHash == null || phone.trim() != savedPhone) {
      throw Exception('رقم الهاتف أو كلمة المرور غير صحيحة');
    }
    final candidate = await _derivePasswordHash(
      password,
      base64Decode(savedSalt),
    );
    if (candidate != savedHash) {
      throw Exception('رقم الهاتف أو كلمة المرور غير صحيحة');
    }
    accountPhone = savedPhone;
    authenticated = true;
    remembered = rememberMe;
    await _secureStorage.write(
      key: _rememberKey,
      value: rememberMe ? 'true' : 'false',
    );
    notifyListeners();
  }

  Future<void> signOut() async {
    authenticated = false;
    remembered = false;
    await _secureStorage.write(key: _rememberKey, value: 'false');
    notifyListeners();
  }

  Future<String> _derivePasswordHash(String password, List<int> salt) async {
    final kdf = Pbkdf2.hmacSha256(iterations: 120000, bits: 256);
    final key = await kdf.deriveKey(
      secretKey: SecretKey(utf8.encode(password)),
      nonce: salt,
    );
    return base64Encode(await key.extractBytes());
  }

  static List<Map<String, dynamic>> _list(Object? value) => value is List
      ? value.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
      : <Map<String, dynamic>>[];

  Future<void> _persist() async {
    lastError = null;
    try {
      await LocalStore.instance.write(data);
    } catch (e) {
      lastError = e.toString();
    }
    await _syncNotifications();
    if (!kIsWeb && Platform.isIOS && settings['icloudAutoBackup'] == true) {
      _icloudSaveTimer?.cancel();
      _icloudSaveTimer = Timer(const Duration(milliseconds: 900), () async {
        try {
          await ICloudDriveBackup.save(backup);
        } catch (e) {
          lastError = 'حُفظت البيانات محليًا، وتعذر تحديث نسخة iCloud: $e';
          notifyListeners();
        }
      });
    }
    notifyListeners();
  }

  Future<void> _syncNotifications() async {
    try {
      final debtors = customers
          .where((customer) => debtFor(customer) > 0)
          .length;
      await LocalNotifications.instance.sync(
        settings: settings,
        customers: customers,
        totalDebt: totalDebt,
        debtorsCount: debtors,
        totalDebtLabel: _money(totalDebt),
      );
    } catch (_) {
      // A reminder scheduling failure must never interrupt saving customer data.
    }
  }

  Future<bool> enableLocalNotifications() async {
    final granted = await LocalNotifications.instance.requestPermission();
    if (!granted) return false;
    await setSetting('notificationsEnabled', true);
    return true;
  }

  Future<void> setSetting(String key, Object? value) async {
    settings[key] = value;
    data['settings'] = settings;
    await _persist();
  }

  Future<void> upsertCustomer(Map<String, dynamic> customer) async {
    final list = customers;
    final i = list.indexWhere((c) => c['id'] == customer['id']);
    final previousRenewal = i < 0 ? null : '${list[i]['renewalDate'] ?? ''}';
    if (i < 0) {
      list.add(customer);
    } else {
      list[i] = customer;
    }
    data['customers'] = list;
    await _persist();
    if (previousRenewal != null &&
        previousRenewal != '${customer['renewalDate'] ?? ''}' &&
        settings['notificationsEnabled'] == true &&
        settings['notifyRenewal'] == true) {
      try {
        await LocalNotifications.instance.showActivity(
          'تم تجديد الاشتراك',
          'تم تحديث موعد اشتراك ${customer['name'] ?? 'المشترك'}',
        );
      } catch (_) {}
    }
  }

  Future<void> deleteCustomer(String id) async {
    data['customers'] = customers
        .where((customer) => '${customer['id']}' != id)
        .toList();
    data['transactions'] = transactions
        .where((transaction) => '${transaction['customerId']}' != id)
        .toList();
    await _persist();
  }

  Future<void> addTransaction({
    required String customerId,
    required String type,
    required double amount,
    String description = '',
  }) async {
    final list = transactions;
    list.add({
      'id': DateTime.now().microsecondsSinceEpoch.toString(),
      'customerId': customerId,
      'type': type,
      'amount': amount,
      'date': DateFormat('yyyy-MM-dd').format(DateTime.now()),
      'createdAt': DateTime.now().toUtc().toIso8601String(),
      'description': description,
    });
    data['transactions'] = list;
    await _persist();
    final notifyKey = type == 'income' ? 'notifyPayment' : 'notifyDebtAdded';
    if (settings['notificationsEnabled'] == true &&
        settings[notifyKey] == true) {
      final customer = customers
          .where((c) => c['id'] == customerId)
          .firstOrNull;
      final name = '${customer?['name'] ?? 'المشترك'}';
      try {
        await LocalNotifications.instance.showActivity(
          type == 'income' ? 'تم تسجيل قبض' : 'تم تسجيل دين',
          '$name · ${_money(amount)}',
        );
      } catch (_) {}
    }
  }

  double debtFor(Map<String, dynamic> customer) {
    final id = customer['id'];
    final related = transactions.where((t) => t['customerId'] == id);
    final charge =
        _num(customer['openingDebt']) +
        related
            .where((t) => t['type'] == 'charge')
            .fold<double>(0, (s, t) => s + _num(t['amount']));
    final paid = related
        .where((t) => t['type'] == 'income')
        .fold<double>(0, (s, t) => s + _num(t['amount']));
    final waived = related
        .where((t) => t['type'] == 'waiver')
        .fold<double>(0, (s, t) => s + _num(t['amount']));
    return math.max(0, charge - paid - waived);
  }

  static double _num(Object? v) =>
      v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

  int get activeCount => customers.where((c) => _status(c) == 'active').length;
  int get endedCount => customers.where((c) => _status(c) == 'expired').length;
  int get offlineCount => customers.where((c) {
    final raw =
        '${c['connectionStatus'] ?? c['networkStatus'] ?? c['status'] ?? ''}'
            .trim()
            .toLowerCase();
    return c['isOnline'] == false ||
        c['online'] == false ||
        const {'offline', 'inactive', 'غير متصل', 'اوفلاين'}.contains(raw);
  }).length;
  int get nearCount => customers
      .where((c) => _days(c) >= 0 && _days(c) <= 3 && _status(c) == 'active')
      .length;
  int get inactiveCount => customers.length - activeCount;
  double get totalDebt => customers.fold<double>(0, (s, c) => s + debtFor(c));

  static int _days(Map<String, dynamic> c) {
    final value = DateTime.tryParse('${c['renewalDate'] ?? ''}');
    if (value == null) return -9999;
    final now = DateTime.now();
    return DateTime(
      value.year,
      value.month,
      value.day,
    ).difference(DateTime(now.year, now.month, now.day)).inDays;
  }

  static String _status(Map<String, dynamic> c) {
    if (c['status'] != null && c['status'] != 'active') return '${c['status']}';
    return _days(c) < 0 ? 'expired' : 'active';
  }

  Map<String, dynamic> get backup => {
    'version': 1,
    'customers': customers,
    'transactions': transactions,
    'closedPeriods': _list(data['closedPeriods']),
    'settings': Map<String, dynamic>.from(settings)
      ..remove('googleRefreshToken')
      ..remove('portalPassword')
      ..remove('themeMode')
      ..remove('icloudAutoBackup')
      ..remove('driveAutoBackup')
      ..remove('googleClientId'),
  };

  Future<String> importBackup(
    Map<String, dynamic> backup, {
    required bool merge,
  }) async {
    if (backup['version'] != 1 ||
        backup['customers'] is! List ||
        backup['transactions'] is! List) {
      throw const FormatException(
        'ملف النسخة غير مدعوم أو لا يحتوي بيانات المشتركين والحركات',
      );
    }
    final incoming = LocalStore.normalizeState(backup);
    final currentCustomers = customers;
    final currentTransactions = transactions;
    if (merge) {
      final byKey = <String, Map<String, dynamic>>{};
      for (final c in [...currentCustomers, ..._list(incoming['customers'])]) {
        final key =
            '${c['portalSubscriptionId'] ?? ''}|${c['phone'] ?? c['line'] ?? ''}|${c['name'] ?? ''}'
                .toLowerCase();
        byKey[key] = c;
      }
      final mapped = byKey.values.toList();
      final ids = <String, String>{};
      for (final c in mapped) {
        final oldId = '${c['id'] ?? ''}';
        if (oldId.isEmpty) {
          c['id'] = DateTime.now().microsecondsSinceEpoch.toString();
        }
        ids[oldId] = '${c['id']}';
      }
      final seenTx = currentTransactions.map((t) => '${t['id']}').toSet();
      final mergedTx = [...currentTransactions];
      for (final tx in _list(incoming['transactions'])) {
        if (!seenTx.contains('${tx['id']}')) {
          final txCustomer = '${tx['customerId'] ?? ''}';
          if (ids.containsKey(txCustomer)) tx['customerId'] = ids[txCustomer];
          mergedTx.add(tx);
          seenTx.add('${tx['id']}');
        }
      }
      data['customers'] = mapped;
      data['transactions'] = mergedTx;
    } else {
      data['customers'] = _list(incoming['customers']);
      data['transactions'] = _list(incoming['transactions']);
      data['closedPeriods'] = _list(incoming['closedPeriods']);
      final importedSettings = Map<String, dynamic>.from(incoming['settings']);
      // Theme and cloud tokens belong to the device, never to a backup.
      importedSettings['themeMode'] = settings['themeMode'] ?? 'light';
      data['settings'] = {...settings, ...importedSettings};
    }
    await _persist();
    return 'تمت الاستعادة. بيانات الدخول والربط السحابي تبقى خاصة بهذا الجهاز.';
  }
}

class ICloudDriveBackup {
  static const _channel = MethodChannel('agent.portal/icloud_backup');

  static Future<Map<String, dynamic>> status() async =>
      Map<String, dynamic>.from(
        await _channel.invokeMapMethod<String, dynamic>('status') ?? const {},
      );

  static Future<Map<String, dynamic>> chooseFolder() async =>
      Map<String, dynamic>.from(
        await _channel.invokeMapMethod<String, dynamic>('chooseFolder') ??
            const {},
      );

  static Future<void> save(Map<String, dynamic> backup) async {
    await _channel.invokeMethod<void>('save', {
      'json': const JsonEncoder.withIndent('  ').convert(backup),
    });
  }

  static Future<Map<String, dynamic>> restore() async {
    final response = await _channel.invokeMapMethod<String, dynamic>('restore');
    final json = response?['json'];
    if (json is! String || json.isEmpty) {
      throw const FormatException('ملف نسخة iCloud فارغ');
    }
    final decoded = jsonDecode(json);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('ملف نسخة iCloud غير صالح');
    }
    return decoded;
  }

  static Future<void> disconnect() => _channel.invokeMethod<void>('disconnect');
}

class AgentPortalApp extends StatelessWidget {
  const AgentPortalApp({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) {
      final isDark = controller.dark;
      const blue = Color(0xFF2587F2);
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'إدارة المشتركين',
        themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
        theme: _theme(false, blue),
        darkTheme: _theme(true, blue),
        builder: (context, child) => Directionality(
          textDirection: ui.TextDirection.rtl,
          child: child ?? const SizedBox(),
        ),
        home: !controller.ready
            ? const _LoadingScreen()
            : controller.authenticated
            ? MainShell(controller: controller)
            : LoginPage(controller: controller),
      );
    },
  );

  ThemeData _theme(bool dark, Color blue) {
    final scheme = ColorScheme.fromSeed(
      seedColor: blue,
      brightness: dark ? Brightness.dark : Brightness.light,
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme.copyWith(
        primary: blue,
        surface: dark ? const Color(0xFF1D1C23) : Colors.white,
      ),
      scaffoldBackgroundColor: dark
          ? const Color(0xFF151319)
          : const Color(0xFFFCF8FD),
      appBarTheme: AppBarTheme(
        backgroundColor: dark
            ? const Color(0xFF26232D)
            : const Color(0xFFFCF8FD),
        foregroundColor: dark ? Colors.white : const Color(0xFF24232B),
        centerTitle: true,
      ),
      cardTheme: CardThemeData(
        color: dark ? const Color(0xFF211F26) : Colors.white,
        elevation: dark ? 0 : 1,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
            color: dark ? const Color(0xFF35313C) : const Color(0xFFE9E5ED),
          ),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: dark ? const Color(0xFF1B1A20) : Colors.white,
        indicatorColor: blue.withValues(alpha: .15),
        labelTextStyle: WidgetStateProperty.all(
          const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: dark ? const Color(0xFF201E25) : Colors.white,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(
            color: dark ? const Color(0xFF393540) : const Color(0xFFE2DFE8),
          ),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(
            color: dark ? const Color(0xFF393540) : const Color(0xFFE2DFE8),
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: blue, width: 1.7),
        ),
      ),
      dividerColor: dark ? const Color(0xFF35313C) : const Color(0xFFEAE6ED),
    );
  }
}

class _LoadingScreen extends StatelessWidget {
  const _LoadingScreen();
  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Center(child: CircularProgressIndicator()));
}

const _blue = Color(0xFF2787F4);
const _green = Color(0xFF2FCB90);
const _red = Color(0xFFE95866);
const _orange = Color(0xFFF3A532);
const _purple = Color(0xFF6651C8);

class LoginPage extends StatefulWidget {
  const LoginPage({super.key, required this.controller});
  final AppController controller;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _phone = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _remember = false;
  bool _busy = false;
  bool _showPassword = false;
  String _error = '';

  @override
  void dispose() {
    _phone.dispose();
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      if (!widget.controller.hasLocalAccount) {
        if (_password.text != _confirm.text) {
          throw Exception('كلمتا المرور غير متطابقتين');
        }
        await widget.controller.createLocalAccount(_phone.text, _password.text);
      } else {
        await widget.controller.signIn(
          _phone.text,
          _password.text,
          rememberMe: _remember,
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final setup = !widget.controller.hasLocalAccount;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(22),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 86,
                    height: 86,
                    decoration: BoxDecoration(
                      color: _blue.withValues(alpha: .12),
                      borderRadius: BorderRadius.circular(26),
                    ),
                    child: const Icon(
                      Icons.router_rounded,
                      color: _blue,
                      size: 48,
                    ),
                  ),
                  const SizedBox(height: 17),
                  const Text(
                    'إدارة المشتركين',
                    style: TextStyle(fontSize: 26, fontWeight: FontWeight.w900),
                  ),
                  const SizedBox(height: 7),
                  Text(
                    setup
                        ? 'أنشئ حساب الدخول المحلي لهذا الجهاز'
                        : 'سجّل الدخول إلى بيانات هذا الجهاز',
                    style: TextStyle(color: Theme.of(context).hintColor),
                  ),
                  const SizedBox(height: 23),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        children: [
                          TextField(
                            controller: _phone,
                            keyboardType: TextInputType.phone,
                            textAlign: TextAlign.right,
                            decoration: const InputDecoration(
                              labelText: 'رقم الهاتف',
                              prefixIcon: Icon(Icons.phone_android_rounded),
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _password,
                            obscureText: !_showPassword,
                            textAlign: TextAlign.right,
                            decoration: InputDecoration(
                              labelText: 'كلمة المرور',
                              prefixIcon: const Icon(
                                Icons.lock_outline_rounded,
                              ),
                              suffixIcon: IconButton(
                                onPressed: () => setState(
                                  () => _showPassword = !_showPassword,
                                ),
                                icon: Icon(
                                  _showPassword
                                      ? Icons.visibility_off
                                      : Icons.visibility,
                                ),
                              ),
                            ),
                          ),
                          if (setup) ...[
                            const SizedBox(height: 12),
                            TextField(
                              controller: _confirm,
                              obscureText: !_showPassword,
                              textAlign: TextAlign.right,
                              decoration: const InputDecoration(
                                labelText: 'تأكيد كلمة المرور',
                                prefixIcon: Icon(Icons.lock_reset_rounded),
                              ),
                            ),
                          ] else ...[
                            CheckboxListTile(
                              contentPadding: EdgeInsets.zero,
                              value: _remember,
                              onChanged: (v) =>
                                  setState(() => _remember = v ?? false),
                              title: const Text('تذكر الدخول على هذا الجهاز'),
                              controlAffinity: ListTileControlAffinity.leading,
                            ),
                          ],
                          if (_error.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 7),
                              child: Text(
                                _error,
                                style: const TextStyle(
                                  color: _red,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          const SizedBox(height: 13),
                          SizedBox(
                            width: double.infinity,
                            height: 52,
                            child: FilledButton.icon(
                              onPressed: _busy ? null : _submit,
                              icon: _busy
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : Icon(
                                      setup
                                          ? Icons.person_add_alt_1
                                          : Icons.login_rounded,
                                    ),
                              label: Text(
                                setup ? 'إنشاء الحساب والدخول' : 'تسجيل الدخول',
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          OutlinedButton.icon(
                            onPressed: _busy
                                ? null
                                : () => _importJson(context, widget.controller),
                            icon: const Icon(Icons.restore_rounded),
                            label: const Text('استعادة نسخة البرنامج السابق'),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 13),
                  Text(
                    'بياناتك محفوظة محليًا. بيانات الدخول لا تنتقل ضمن النسخة الاحتياطية.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).hintColor,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class MainShell extends StatefulWidget {
  const MainShell({super.key, required this.controller});
  final AppController controller;
  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int index = 0;
  late final pages = <Widget>[
    DashboardPage(
      controller: widget.controller,
      onNavigate: (i) => setState(() => index = i),
    ),
    SubscribersPage(
      controller: widget.controller,
      onNavigate: (i) => setState(() => index = i),
    ),
    const _FeaturePage(
      title: 'اختبار سرعة الإنترنت',
      icon: Icons.speed_rounded,
      color: _blue,
    ),
    const _FeaturePage(
      title: 'فحص البنك (PING)',
      icon: Icons.network_ping_rounded,
      color: Color(0xFF20A9A1),
    ),
    SettingsPage(controller: widget.controller),
  ];

  void _handleDrawerSelection(int selected) {
    Navigator.pop(context);
    if (selected == 5) {
      Future<void>.microtask(() {
        if (!mounted) return;
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => DeviceLinksPage(controller: widget.controller),
          ),
        );
      });
      return;
    }
    setState(() => index = selected);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return Scaffold(
      drawer: _AppDrawer(controller: c, onSelect: _handleDrawerSelection),
      appBar: index == 1
          ? null
          : AppBar(
              title: Text(
                [
                  'الرئيسية',
                  'المشتركون',
                  'سرعة الإنترنت',
                  'فحص البنك',
                  'الإعدادات',
                ][index],
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
              leading: Builder(
                builder: (ctx) => IconButton(
                  onPressed: () => Scaffold.of(ctx).openDrawer(),
                  icon: const Icon(Icons.menu_rounded),
                ),
              ),
              actions: [
                IconButton(
                  tooltip: 'بحث المشتركين',
                  onPressed: () => setState(() => index = 1),
                  icon: const Icon(Icons.search_rounded),
                ),
              ],
            ),
      body: IndexedStack(index: index, children: pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: index,
        onDestinationSelected: (value) => setState(() => index = value),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home_rounded),
            label: 'الرئيسية',
          ),
          NavigationDestination(
            icon: Icon(Icons.people_outline),
            selectedIcon: Icon(Icons.people_alt_rounded),
            label: 'المشتركون',
          ),
          NavigationDestination(
            icon: Icon(Icons.speed_outlined),
            selectedIcon: Icon(Icons.speed_rounded),
            label: 'سرعة النت',
          ),
          NavigationDestination(
            icon: Icon(Icons.network_ping_outlined),
            selectedIcon: Icon(Icons.network_ping_rounded),
            label: 'فحص البنك',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings_rounded),
            label: 'الإعدادات',
          ),
        ],
      ),
    );
  }
}

class DashboardPage extends StatelessWidget {
  const DashboardPage({
    super.key,
    required this.controller,
    required this.onNavigate,
  });
  final AppController controller;
  final ValueChanged<int> onNavigate;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final settings = controller.settings;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
      children: [
        Row(
          children: [
            Expanded(
              child: _StatCard(
                title: 'المشتركون الكلي',
                value: '${controller.customers.length}',
                color: _blue,
                icon: Icons.groups_rounded,
                wide: true,
                onTap: () => onNavigate(1),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          textDirection: ui.TextDirection.ltr,
          children: [
            Expanded(
              child: _StatCard(
                title: 'غير المتصلين',
                value: '${controller.offlineCount}',
                color: const Color(0xFF909AAD),
                icon: Icons.wifi_off_rounded,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _StatCard(
                title: 'المتصلين',
                value: '${controller.activeCount}',
                color: _green,
                icon: Icons.wifi_rounded,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          textDirection: ui.TextDirection.ltr,
          children: [
            Expanded(
              child: _StatCard(
                title: 'منتهي الاشتراك',
                value: '${controller.endedCount}',
                color: _red,
                icon: Icons.event_busy_rounded,
                onTap: () => onNavigate(1),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _StatCard(
                title: 'قرب الانتهاء',
                value: '${controller.nearCount}',
                color: _orange,
                icon: Icons.schedule_rounded,
                onTap: () => onNavigate(1),
              ),
            ),
          ],
        ),
        const SizedBox(height: 22),
        Row(
          children: [
            Text(
              'لوحاتي',
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: 19,
                color: cs.onSurface,
              ),
            ),
            const Spacer(),
            _TinyAction(
              icon: Icons.refresh_rounded,
              label: 'مزامنة',
              onTap: () =>
                  _snack(context, 'البيانات محفوظة محليًا على هذا الجهاز'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _PortalCard(
          title: 'المشتركون المديونون',
          subtitle: 'مضافون داخل التطبيق بلا لوحة',
          value:
              '${controller.customers.where((c) => controller.debtFor(c) > 0).length}',
          color: _purple,
          icon: Icons.receipt_long_rounded,
          action: 'عرض التفاصيل',
          onTap: () => onNavigate(1),
        ),
        const SizedBox(height: 14),
        _PortalCard(
          title: 'المشروع الوطني',
          subtitle: 'رصيد الوكيل',
          value: settings['portalWalletBalance'] == null
              ? '—'
              : _money(settings['portalWalletBalance']),
          color: _blue,
          icon: Icons.public_rounded,
          action: 'ربط لوحة جديدة',
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => const _FeaturePage(
                title: 'ربط لوحة التحكم',
                icon: Icons.public,
                color: _blue,
              ),
            ),
          ),
        ),
        const SizedBox(height: 18),
        _SectionCard(
          title: 'إجراءات سريعة',
          subtitle: 'اختار شتريد تسوي',
          child: Row(
            children: [
              Expanded(
                child: _QuickAction(
                  icon: Icons.message_outlined,
                  label: 'تذكير واتساب',
                  color: const Color(0xFF1E9C68),
                  onTap: () => onNavigate(1),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _QuickAction(
                  icon: Icons.payments_outlined,
                  label: 'تسجيل واصل',
                  color: _blue,
                  onTap: () => _selectCustomerForTransaction(
                    context,
                    controller,
                    'income',
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _QuickAction(
                  icon: Icons.person_add_alt_1,
                  label: 'إضافة مشترك',
                  color: _green,
                  onTap: () => _showCustomerForm(context, controller),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _RecentCard(controller: controller),
        const SizedBox(height: 16),
        _RecentDebtCard(controller: controller, onNavigate: onNavigate),
      ],
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.title,
    required this.value,
    required this.color,
    required this.icon,
    this.wide = false,
    this.onTap,
  });
  final String title, value;
  final Color color;
  final IconData icon;
  final bool wide;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(18),
    child: Container(
      height: wide ? 118 : 105,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [color, Color.lerp(color, Colors.black, .1)!],
        ),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: Colors.white.withValues(alpha: .3),
          width: 1.15,
        ),
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: .34),
            blurRadius: 17,
            offset: const Offset(0, 7),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(21),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Center(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Text(
                      value,
                      maxLines: 1,
                      overflow: TextOverflow.fade,
                      softWrap: false,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: wide ? 39 : 34,
                        height: 1,
                        fontWeight: FontWeight.w900,
                        shadows: const [
                          Shadow(color: Color(0x33000000), blurRadius: 5),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      textDirection: ui.TextDirection.rtl,
                      children: [
                        Icon(
                          icon,
                          color: Colors.white.withValues(alpha: .96),
                          size: wide ? 17 : 15,
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _PortalCard extends StatelessWidget {
  const _PortalCard({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.color,
    required this.icon,
    required this.action,
    required this.onTap,
  });
  final String title, subtitle, value, action;
  final Color color;
  final IconData icon;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(23),
    child: Container(
      height: 174,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            color.withValues(alpha: .94),
            Color.lerp(color, const Color(0xFF1C1D44), .3)!,
          ],
        ),
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: .21),
            blurRadius: 16,
            offset: const Offset(0, 7),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Row(
            textDirection: ui.TextDirection.ltr,
            children: [
              Icon(Icons.chevron_left, color: Colors.white70),
              const Spacer(),
              Icon(icon, color: Colors.white),
              const SizedBox(width: 8),
              Directionality(
                textDirection: ui.TextDirection.rtl,
                child: Text(
                  title,
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w900,
                    fontSize: 18,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
          const Spacer(),
          Text(
            value,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w900,
              fontSize: 28,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            action,
            style: const TextStyle(
              color: Colors.white70,
              fontWeight: FontWeight.w700,
              fontSize: 12,
            ),
          ),
        ],
      ),
    ),
  );
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.title,
    required this.subtitle,
    required this.child,
  });
  final String title, subtitle;
  final Widget child;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            subtitle,
            style: TextStyle(color: Theme.of(context).hintColor, fontSize: 12),
          ),
          const SizedBox(height: 4),
          Text(
            title,
            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 13),
          child,
        ],
      ),
    ),
  );
}

class _QuickAction extends StatelessWidget {
  const _QuickAction({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(16),
    child: Container(
      height: 84,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: color.withValues(
          alpha: Theme.of(context).brightness == Brightness.dark ? .16 : .09,
        ),
        border: Border.all(color: color.withValues(alpha: .28)),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: color, size: 24),
          const SizedBox(height: 7),
          Text(
            label,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
          ),
        ],
      ),
    ),
  );
}

class _TinyAction extends StatelessWidget {
  const _TinyAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => TextButton.icon(
    onPressed: onTap,
    icon: Icon(icon, size: 18),
    label: Text(label),
  );
}

class SubscribersPage extends StatefulWidget {
  const SubscribersPage({
    super.key,
    required this.controller,
    required this.onNavigate,
  });
  final AppController controller;
  final ValueChanged<int> onNavigate;
  @override
  State<SubscribersPage> createState() => _SubscribersPageState();
}

class _SubscribersPageState extends State<SubscribersPage> {
  final search = TextEditingController();
  String filter = 'الكل';
  String sort = 'الاسم';
  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    var list = c.customers.where((m) {
      final query = search.text.trim().toLowerCase();
      final text =
          '${m['name'] ?? ''} ${m['phone'] ?? m['line'] ?? ''} ${m['subscriptionName'] ?? ''} ${m['package'] ?? ''}'
              .toLowerCase();
      if (query.isNotEmpty && !text.contains(query)) return false;
      if (filter == 'الفعالة') return AppController._status(m) == 'active';
      if (filter == 'المنتهية' || sort == 'المنتهية صلاحيتهم') {
        return AppController._status(m) == 'expired';
      }
      if (filter == 'قرب الانتهاء' || sort == 'على وشك الانتهاء') {
        return AppController._days(m) >= 0 && AppController._days(m) <= 3;
      }
      return true;
    }).toList();
    if (sort == 'المبلغ المستحق' || sort == 'الدين') {
      list.sort((a, b) => c.debtFor(b).compareTo(c.debtFor(a)));
    } else if (sort == 'الأيام المتبقية') {
      list.sort(
        (a, b) => AppController._days(a).compareTo(AppController._days(b)),
      );
    } else if (sort == 'تاريخ البدء') {
      list.sort(
        (a, b) => '${a['activationDate'] ?? ''}'.compareTo(
          '${b['activationDate'] ?? ''}',
        ),
      );
    } else if (sort == 'سعر الاشتراك') {
      list.sort(
        (a, b) => _asDouble(b['price']).compareTo(_asDouble(a['price'])),
      );
    } else if (sort == 'رقم الهاتف') {
      list.sort(
        (a, b) => '${a['phone'] ?? a['line'] ?? ''}'.compareTo(
          '${b['phone'] ?? b['line'] ?? ''}',
        ),
      );
    } else {
      list.sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
          child: Column(
            children: [
              Row(
                children: [
                  _SubscriberScopeChip(
                    label: 'الكل',
                    count: c.customers.length,
                    selected: true,
                    icon: Icons.groups_rounded,
                    onTap: () => setState(() => filter = 'الكل'),
                  ),
                  const SizedBox(width: 8),
                  _SubscriberScopeChip(
                    label: 'المشروع الوطني',
                    count: c.customers.length,
                    selected: false,
                    icon: Icons.public_rounded,
                    onTap: () => setState(() => filter = 'الكل'),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: 'القائمة',
                    onPressed: () => Scaffold.of(context).openDrawer(),
                    icon: const Icon(Icons.menu_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 7),
              SizedBox(
                height: 72,
                child: ListView(
                  reverse: true,
                  scrollDirection: Axis.horizontal,
                  children: [
                    _SubscriberMetric(
                      label: 'الكل',
                      count: c.customers.length,
                      color: _blue,
                      icon: Icons.groups_rounded,
                      selected: filter == 'الكل',
                      onTap: () => setState(() => filter = 'الكل'),
                    ),
                    _SubscriberMetric(
                      label: 'أونلاين',
                      count: c.activeCount,
                      color: _green,
                      icon: Icons.wifi_rounded,
                      selected: filter == 'الفعالة',
                      onTap: () => setState(() => filter = 'الفعالة'),
                    ),
                    _SubscriberMetric(
                      label: 'غير متصل',
                      count: c.offlineCount,
                      color: _red,
                      icon: Icons.wifi_off_rounded,
                      selected: false,
                      onTap: () => setState(() => filter = 'المنتهية'),
                    ),
                    _SubscriberMetric(
                      label: 'قرب الانتهاء',
                      count: c.nearCount,
                      color: _orange,
                      icon: Icons.schedule_rounded,
                      selected: filter == 'قرب الانتهاء',
                      onTap: () => setState(() => filter = 'قرب الانتهاء'),
                    ),
                    _SubscriberMetric(
                      label: 'منتهية',
                      count: c.endedCount,
                      color: _red,
                      icon: Icons.event_busy_rounded,
                      selected: filter == 'المنتهية',
                      onTap: () => setState(() => filter = 'المنتهية'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  OutlinedButton.icon(
                    onPressed: () async {
                      final value = await showModalBottomSheet<String>(
                        context: context,
                        builder: (ctx) => _SortSheet(selected: sort),
                      );
                      if (value != null) {
                        setState(() {
                          if (value == 'المنتهية صلاحيتهم') {
                            filter = 'المنتهية';
                            sort = 'الاسم';
                          } else if (value == 'على وشك الانتهاء') {
                            filter = 'قرب الانتهاء';
                            sort = 'الاسم';
                          } else {
                            filter = 'الكل';
                            sort = value;
                          }
                        });
                      }
                    },
                    icon: const Icon(Icons.sort_rounded),
                    label: const Text('ترتيب'),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: search,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        hintText: 'ابحث بالاسم أو الهاتف أو اليوزر',
                        suffixIcon: Icon(Icons.search_rounded),
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 7),
              Row(
                children: [
                  if (filter != 'الكل')
                    InputChip(
                      label: Text(filter),
                      avatar: const Icon(Icons.close, size: 15),
                      onDeleted: () => setState(() => filter = 'الكل'),
                      visualDensity: VisualDensity.compact,
                    ),
                  const Spacer(),
                  Text.rich(
                    TextSpan(
                      children: [
                        const TextSpan(text: 'عدد المشتركين: '),
                        TextSpan(
                          text: '${list.length}',
                          style: const TextStyle(fontWeight: FontWeight.w900),
                        ),
                      ],
                    ),
                    style: TextStyle(color: Theme.of(context).hintColor),
                  ),
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: list.isEmpty
              ? _EmptyState(
                  icon: Icons.people_outline,
                  title: search.text.isEmpty
                      ? 'ماكو مشتركين بعد'
                      : 'ماكو نتائج للبحث',
                  subtitle: 'اضغط + لإضافة مشترك',
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                  itemCount: list.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 9),
                  itemBuilder: (ctx, i) => _SubscriberCard(
                    customer: list[i],
                    controller: c,
                    onNavigate: widget.onNavigate,
                  ),
                ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              onPressed: () => _showCustomerForm(context, c),
              icon: const Icon(Icons.add),
              label: const Text('إضافة مشترك'),
            ),
          ),
        ),
      ],
    );
  }
}

class _SubscriberScopeChip extends StatelessWidget {
  const _SubscriberScopeChip({
    required this.label,
    required this.count,
    required this.icon,
    required this.selected,
    required this.onTap,
  });
  final String label;
  final int count;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected ? _blue : Theme.of(context).colorScheme.primary;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? color : Theme.of(context).cardColor,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withValues(alpha: .28)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: selected ? Colors.white : color),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: selected ? Colors.white : null,
                fontWeight: FontWeight.w800,
                fontSize: 12,
              ),
            ),
            const SizedBox(width: 7),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: selected
                    ? Colors.white.withValues(alpha: .2)
                    : color.withValues(alpha: .1),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                '$count',
                style: TextStyle(
                  color: selected ? Colors.white : color,
                  fontWeight: FontWeight.w900,
                  fontSize: 11,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SubscriberMetric extends StatelessWidget {
  const _SubscriberMetric({
    required this.label,
    required this.count,
    required this.color,
    required this.icon,
    required this.selected,
    required this.onTap,
  });
  final String label;
  final int count;
  final Color color;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.only(end: 7),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        width: 82,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
        decoration: BoxDecoration(
          color: selected
              ? color.withValues(alpha: .14)
              : Theme.of(context).cardColor,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected
                ? color
                : Theme.of(context).dividerColor.withValues(alpha: .7),
            width: selected ? 1.7 : 1,
          ),
          boxShadow: selected
              ? [
                  BoxShadow(
                    color: color.withValues(alpha: .13),
                    blurRadius: 10,
                    offset: const Offset(0, 3),
                  ),
                ]
              : null,
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 12, color: color),
                const SizedBox(width: 4),
                Text(
                  '$count',
                  style: TextStyle(
                    color: color,
                    fontSize: 17,
                    height: 1,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 5),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Theme.of(context).hintColor,
                fontSize: 10,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _SubscriberCard extends StatelessWidget {
  const _SubscriberCard({
    required this.customer,
    required this.controller,
    required this.onNavigate,
  });
  final Map<String, dynamic> customer;
  final AppController controller;
  final ValueChanged<int> onNavigate;
  @override
  Widget build(BuildContext context) {
    final days = AppController._days(customer);
    final status = AppController._status(customer);
    final expired = status == 'expired' || days < 0;
    final near = !expired && days <= 3;
    final expiryDay = DateTime.tryParse('${customer['renewalDate'] ?? ''}')
        ?.day;
    final tint = expired
        ? _red
        : near
        ? _orange
        : _green;
    final surface = Theme.of(context).brightness == Brightness.dark
        ? const Color(0xFF242127)
        : (expired
              ? const Color(0xFFFFE1E4)
              : near
              ? const Color(0xFFFFEDCC)
              : const Color(0xFFE0F5E4));
    return InkWell(
      onTap: () => _showCustomerDetails(
        context,
        controller,
        customer,
        onNavigate: onNavigate,
      ),
      borderRadius: BorderRadius.circular(19),
      child: Container(
        padding: const EdgeInsets.fromLTRB(13, 12, 14, 12),
        decoration: BoxDecoration(
          color: surface,
          borderRadius: BorderRadius.circular(19),
          border: Border.all(color: tint.withValues(alpha: .18)),
          boxShadow: [
            BoxShadow(
              color: tint.withValues(alpha: .08),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          textDirection: ui.TextDirection.rtl,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 9,
                        height: 9,
                        decoration: BoxDecoration(
                          color: expired ? _red : _green,
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: (expired ? _red : _green).withValues(
                                alpha: .5,
                              ),
                              blurRadius: 5,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          '${customer['name'] ?? 'مشترك'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.right,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _money(controller.debtFor(customer)),
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      color: controller.debtFor(customer) > 0
                          ? _red
                          : Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                  Text(
                    '${customer['package'] ?? 'بدون باقة'}  ·  ${customer['phone'] ?? customer['line'] ?? ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: Theme.of(context).hintColor,
                    ),
                  ),
                ],
              ),
            ),
            if (expired) ...[
              const SizedBox(width: 10),
              const _WavingBell(),
            ] else if (near) ...[
              const SizedBox(width: 10),
              const _SubscriberStatusMark(
                icon: Icons.check_circle_rounded,
                color: _green,
              ),
            ],
            const SizedBox(width: 10),
            Container(
              width: 48,
              height: 52,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: tint.withValues(alpha: .78),
                borderRadius: BorderRadius.circular(11),
                boxShadow: [
                  BoxShadow(color: tint.withValues(alpha: .25), blurRadius: 8),
                ],
              ),
              child: Stack(
                children: [
                  Positioned(
                    top: 4,
                    left: 5,
                    child: Text(
                      expired ? '0' : '${expiryDay ?? ''}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 9,
                        height: 1,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Center(
                    child: Semantics(
                      label: expired ? 'انتهت الصلاحية' : 'باقي $days يوم',
                      child: Text(
                        expired ? '0' : '$days',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 20,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SubscriberStatusMark extends StatelessWidget {
  const _SubscriberStatusMark({required this.icon, required this.color});
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: 38,
    height: 38,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: color.withValues(alpha: .12),
      shape: BoxShape.circle,
      boxShadow: [
        BoxShadow(color: color.withValues(alpha: .12), blurRadius: 8),
      ],
    ),
    child: Icon(icon, color: color, size: 24),
  );
}

class _WavingBell extends StatefulWidget {
  const _WavingBell();

  @override
  State<_WavingBell> createState() => _WavingBellState();
}

class _WavingBellState extends State<_WavingBell>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 460),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Container(
    width: 38,
    height: 38,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: _red.withValues(alpha: .12),
      shape: BoxShape.circle,
      boxShadow: [BoxShadow(color: _red.withValues(alpha: .12), blurRadius: 8)],
    ),
    child: RotationTransition(
      turns: Tween<double>(
        begin: -.025,
        end: .025,
      ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeInOut)),
      child: const Icon(
        Icons.notifications_active_rounded,
        color: _red,
        size: 24,
      ),
    ),
  );
}

class _SortSheet extends StatelessWidget {
  const _SortSheet({required this.selected});
  final String selected;
  @override
  Widget build(BuildContext context) => SafeArea(
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .72,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            const SizedBox(height: 5),
            const Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: EdgeInsets.fromLTRB(8, 4, 8, 12),
                child: Text(
                  'ترتيب المشتركين',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                ),
              ),
            ),
            Expanded(
              child: ListView(
                children: [
                  _sortOption(
                    context,
                    'الاسم',
                    'الاسم (أ-ي)',
                    Icons.sort_by_alpha,
                  ),
                  _sortOption(
                    context,
                    'الأيام المتبقية',
                    'الأيام المتبقية',
                    Icons.timer_outlined,
                  ),
                  _sortOption(
                    context,
                    'تاريخ البدء',
                    'تاريخ البدء',
                    Icons.calendar_month_outlined,
                  ),
                  _sortOption(
                    context,
                    'المبلغ المستحق',
                    'المبلغ المستحق',
                    Icons.payments_outlined,
                  ),
                  _sortOption(
                    context,
                    'سعر الاشتراك',
                    'سعر الاشتراك',
                    Icons.price_change_outlined,
                  ),
                  _sortOption(
                    context,
                    'رقم الهاتف',
                    'رقم الهاتف',
                    Icons.phone_outlined,
                  ),
                  _sortOption(
                    context,
                    'المنتهية صلاحيتهم',
                    'المنتهية صلاحيتهم',
                    Icons.warning_amber_rounded,
                  ),
                  _sortOption(
                    context,
                    'على وشك الانتهاء',
                    'على وشك الانتهاء',
                    Icons.schedule_rounded,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _sortOption(
    BuildContext context,
    String value,
    String label,
    IconData icon,
  ) {
    final isSelected = value == selected;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Material(
        color: isSelected ? _purple.withValues(alpha: .10) : Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: ListTile(
          dense: true,
          minVerticalPadding: 8,
          leading: Icon(icon, color: isSelected ? _purple : null),
          title: Text(
            label,
            textAlign: TextAlign.right,
            style: TextStyle(
              fontWeight: isSelected ? FontWeight.w900 : FontWeight.w700,
              color: isSelected ? _purple : null,
            ),
          ),
          trailing: Icon(
            isSelected ? Icons.check_circle : Icons.radio_button_unchecked,
            color: isSelected ? _purple : Theme.of(context).hintColor,
          ),
          onTap: () => Navigator.pop(context, value),
        ),
      ),
    );
  }
}

class _RecentCard extends StatelessWidget {
  const _RecentCard({required this.controller});
  final AppController controller;
  @override
  Widget build(BuildContext context) {
    final items = controller.transactions.toList()
      ..sort(
        (a, b) => '${b['createdAt'] ?? b['date']}'.compareTo(
          '${a['createdAt'] ?? a['date']}',
        ),
      );
    final recent = items.where((t) => t['type'] == 'income').take(5).toList();
    return _SectionCard(
      title: 'آخر الواصل',
      subtitle: 'أحدث الدفعات المسجلة',
      child: recent.isEmpty
          ? const _MiniEmpty(text: 'لا توجد دفعات مسجلة بعد')
          : Column(
              children: recent.map((t) {
                final c = controller.customers
                    .where((c) => c['id'] == t['customerId'])
                    .firstOrNull;
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    '${c?['name'] ?? 'مشترك'}',
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                  subtitle: Text('${t['date'] ?? ''}'),
                  leading: Text(
                    _money(t['amount']),
                    style: const TextStyle(
                      color: _green,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                );
              }).toList(),
            ),
    );
  }
}

class _RecentDebtCard extends StatelessWidget {
  const _RecentDebtCard({required this.controller, required this.onNavigate});
  final AppController controller;
  final ValueChanged<int> onNavigate;
  @override
  Widget build(BuildContext context) {
    final debts =
        controller.customers.where((c) => controller.debtFor(c) > 0).toList()
          ..sort(
            (a, b) => controller.debtFor(b).compareTo(controller.debtFor(a)),
          );
    final recent = debts.take(5).toList();
    return _SectionCard(
      title: 'آخر الديون',
      subtitle: 'المبالغ غير المسددة',
      child: recent.isEmpty
          ? const _MiniEmpty(text: 'لا توجد ديون حاليًا')
          : Column(
              children: recent
                  .map(
                    (c) => ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        '${c['name'] ?? 'مشترك'}',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                      leading: Text(
                        _money(controller.debtFor(c)),
                        style: const TextStyle(
                          color: _red,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      onTap: () => _showCustomerDetails(
                        context,
                        controller,
                        c,
                        onNavigate: onNavigate,
                      ),
                    ),
                  )
                  .toList(),
            ),
    );
  }
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.controller});
  final AppController controller;
  @override
  Widget build(BuildContext context) {
    final dark = controller.dark;
    final notificationsEnabled =
        controller.settings['notificationsEnabled'] == true;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _SettingsGroup(
          title: 'المظهر',
          children: [
            SwitchListTile(
              value: dark,
              onChanged: (v) =>
                  controller.setSetting('themeMode', v ? 'dark' : 'light'),
              title: const Text('الوضع الداكن'),
              subtitle: const Text('يحفظ الاختيار على هذا الجهاز'),
              secondary: Icon(
                dark ? Icons.dark_mode : Icons.light_mode,
                color: _blue,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _SettingsGroup(
          title: 'الإشعارات والتنبيهات',
          children: [
            SwitchListTile(
              value: notificationsEnabled,
              onChanged: (enabled) async {
                if (!enabled) {
                  await controller.setSetting('notificationsEnabled', false);
                  return;
                }
                final granted = await controller.enableLocalNotifications();
                if (!granted && context.mounted) {
                  _snack(context, 'اسمح للتطبيق بالإشعارات من إعدادات الجهاز');
                }
              },
              secondary: const Icon(Icons.notifications_active, color: _blue),
              title: const Text('تفعيل إشعارات هذا الجهاز'),
              subtitle: Text(
                notificationsEnabled
                    ? 'الإشعارات مفعّلة، وتبقى على هذا الجهاز فقط'
                    : 'اضغط للتفعيل ثم وافق على إذن الإشعارات',
              ),
            ),
            ListTile(
              leading: const Icon(Icons.notifications_outlined, color: _blue),
              title: const Text('إرسال إشعار تجريبي'),
              subtitle: const Text('للتأكد من ظهور الإشعار على الهاتف'),
              enabled: notificationsEnabled,
              onTap: notificationsEnabled
                  ? () async {
                      try {
                        await LocalNotifications.instance
                            .showTestNotification();
                        if (context.mounted) {
                          _snack(context, 'تم إرسال الإشعار التجريبي');
                        }
                      } catch (_) {
                        if (context.mounted) {
                          _snack(
                            context,
                            'تعذر إرسال الإشعار؛ تحقق من إذن الجهاز',
                          );
                        }
                      }
                    }
                  : null,
            ),
            _notificationSwitch(
              controller,
              keyName: 'notifyExpiringSoon',
              title: 'الاشتراكات القريبة من الانتهاء',
              subtitle: 'تنبيه صباح اليوم السابق للانتهاء، حتى 14 يومًا',
              icon: Icons.event_available_rounded,
              enabled: notificationsEnabled,
            ),
            _notificationSwitch(
              controller,
              keyName: 'notifyDailyDebt',
              title: 'متابعة الديون اليومية',
              subtitle: 'ملخص عدد المشتركين ومجموع الديون كل صباح',
              icon: Icons.account_balance_wallet_outlined,
              enabled: notificationsEnabled,
            ),
            _notificationSwitch(
              controller,
              keyName: 'notifyLowAgentBalance',
              title: 'انخفاض رصيد الوكيل',
              subtitle: 'تنبيه صباحي عندما يصل الرصيد إلى الحد المحدد',
              icon: Icons.account_balance_outlined,
              enabled: notificationsEnabled,
            ),
            ListTile(
              leading: const Icon(Icons.tune_rounded, color: _orange),
              title: const Text('حد تنبيه الرصيد المنخفض'),
              subtitle: Text(
                _money(
                  controller.settings['notificationLowBalanceThreshold'] ??
                      250000,
                ),
              ),
              enabled: notificationsEnabled,
              trailing: const Icon(Icons.chevron_left),
              onTap: notificationsEnabled
                  ? () => _editNotificationThreshold(context, controller)
                  : null,
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Text(
                'تنبيهات عند تسجيل حركة',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.primary,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            _notificationSwitch(
              controller,
              keyName: 'notifyDebtAdded',
              title: 'إضافة دين جديد',
              icon: Icons.add_card_rounded,
              enabled: notificationsEnabled,
            ),
            _notificationSwitch(
              controller,
              keyName: 'notifyPayment',
              title: 'تسجيل قبض أو تسديد',
              icon: Icons.check_circle_outline_rounded,
              enabled: notificationsEnabled,
            ),
            _notificationSwitch(
              controller,
              keyName: 'notifyRenewal',
              title: 'تجديد موعد الاشتراك',
              icon: Icons.autorenew_rounded,
              enabled: notificationsEnabled,
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 4, 16, 14),
              child: Text(
                'هذه تنبيهات محلية للوكيل. لا ترسل رسائل للمشتركين ولا تحتاج إنترنت.',
                textAlign: TextAlign.right,
                style: TextStyle(fontSize: 12, color: Color(0xFF777681)),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _SettingsGroup(
          title: 'الاشتراكات',
          children: [
            ListTile(
              leading: const Icon(Icons.calendar_month, color: _purple),
              title: const Text('طريقة احتساب مدة الاشتراك'),
              subtitle: Text(
                controller.settings['subscriptionPeriod'] == 'fixed30'
                    ? '30 يوم ثابت'
                    : 'حسب أيام الشهر',
              ),
              trailing: const Icon(Icons.chevron_left),
              onTap: () async {
                final v = await showModalBottomSheet<String>(
                  context: context,
                  builder: (ctx) => SafeArea(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final item in [
                          ('calendarMonth', 'حسب أيام الشهر'),
                          ('fixed30', '30 يوم ثابت'),
                        ])
                          ListTile(
                            title: Text(item.$2),
                            trailing: Icon(
                              controller.settings['subscriptionPeriod'] ==
                                      item.$1
                                  ? Icons.radio_button_checked
                                  : Icons.radio_button_unchecked,
                              color:
                                  controller.settings['subscriptionPeriod'] ==
                                      item.$1
                                  ? _blue
                                  : null,
                            ),
                            onTap: () => Navigator.pop(ctx, item.$1),
                          ),
                      ],
                    ),
                  ),
                );
                if (v != null) controller.setSetting('subscriptionPeriod', v);
              },
            ),
          ],
        ),
        const SizedBox(height: 12),
        _SettingsGroup(
          title: 'التنبيهات',
          children: messageTemplates
              .map(
                (template) => ListTile(
                  leading: Icon(template.icon, color: _purple),
                  title: Text(template.title),
                  subtitle: Text(template.subtitle),
                  trailing: const Icon(Icons.chevron_left),
                  onTap: () =>
                      _editMessageTemplate(context, controller, template),
                ),
              )
              .toList(),
        ),
        const SizedBox(height: 12),
        _SettingsGroup(
          title: 'البيانات والنسخ الاحتياطي',
          children: [
            const ListTile(
              leading: Icon(Icons.phone_iphone, color: _green),
              title: Text('التخزين المحلي'),
              subtitle: Text(
                'قاعدة البيانات محفوظة داخل التطبيق وتعمل دون إنترنت',
              ),
            ),
            ListTile(
              leading: const Icon(Icons.cloud_sync, color: _blue),
              title: const Text('نسخ iCloud Drive / Google Drive'),
              subtitle: const Text(
                'استيراد أو تصدير نسخة JSON متوافقة مع النسخة القديمة',
              ),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => BackupPage(controller: controller),
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.upload_file, color: _green),
              title: const Text('استيراد نسخة JSON'),
              subtitle: const Text(
                'استعادة نسخة قديمة أو دمجها مع البيانات الحالية',
              ),
              onTap: () => _importJson(context, controller),
            ),
            ListTile(
              leading: const Icon(Icons.ios_share, color: _blue),
              title: const Text('تصدير نسخة الآن'),
              subtitle: const Text(
                'شارك ملف النسخة واحفظه في iCloud Drive أو Google Drive',
              ),
              onTap: () => _exportBackup(context, controller),
            ),
            ListTile(
              leading: const Icon(Icons.table_view, color: _green),
              title: const Text('تصدير Excel للمشتركين'),
              onTap: () => _exportExcel(context, controller),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _SettingsGroup(
          title: 'الحساب والبوابة',
          children: [
            ListTile(
              leading: const Icon(
                Icons.account_circle_outlined,
                color: _purple,
              ),
              title: const Text('معلومات المكتب'),
              subtitle: Text(
                '${controller.settings['officeName'] ?? ''}  ${controller.settings['officePhone'] ?? ''}',
              ),
              trailing: const Icon(Icons.chevron_left),
              onTap: () => _editOffice(context, controller),
            ),
            ListTile(
              leading: const Icon(Icons.public, color: _blue),
              title: const Text('بوابة المشروع الوطني'),
              subtitle: const Text(
                'أدخل بيانات الوكيل داخل التطبيق لربط اللوحة',
              ),
              trailing: const Icon(Icons.chevron_left),
              onTap: () => _snack(context, 'شاشة ربط البوابة قيد الإضافة'),
            ),
          ],
        ),
        const SizedBox(height: 20),
        Center(
          child: Text(
            'إدارة المشتركين · Flutter',
            style: TextStyle(color: Theme.of(context).hintColor),
          ),
        ),
      ],
    );
  }
}

Widget _notificationSwitch(
  AppController controller, {
  required String keyName,
  required String title,
  String? subtitle,
  required IconData icon,
  required bool enabled,
}) => SwitchListTile(
  value: controller.settings[keyName] != false,
  onChanged: enabled ? (value) => controller.setSetting(keyName, value) : null,
  secondary: Icon(icon, color: _purple),
  title: Text(title),
  subtitle: subtitle == null ? null : Text(subtitle),
);

Future<void> _editNotificationThreshold(
  BuildContext context,
  AppController controller,
) async {
  final input = TextEditingController(
    text: '${controller.settings['notificationLowBalanceThreshold'] ?? 250000}',
  );
  final value = await showDialog<int>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('حد الرصيد المنخفض'),
      content: TextField(
        controller: input,
        autofocus: true,
        keyboardType: TextInputType.number,
        decoration: const InputDecoration(suffixText: 'د.ع'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          onPressed: () {
            var raw = input.text;
            const arabicDigits = '٠١٢٣٤٥٦٧٨٩';
            for (var i = 0; i < arabicDigits.length; i++) {
              raw = raw.replaceAll(arabicDigits[i], '$i');
            }
            final amount = int.tryParse(raw.replaceAll(RegExp(r'[^0-9]'), ''));
            if (amount != null && amount >= 0) {
              Navigator.pop(context, amount);
            }
          },
          child: const Text('حفظ'),
        ),
      ],
    ),
  );
  input.dispose();
  if (value != null) {
    await controller.setSetting('notificationLowBalanceThreshold', value);
  }
}

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({required this.title, required this.children});
  final String title;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(10, 12, 10, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Text(
              title,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900),
            ),
          ),
          ...children,
        ],
      ),
    ),
  );
}

class BackupPage extends StatelessWidget {
  const BackupPage({super.key, required this.controller});
  final AppController controller;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('النسخ والاستعادة')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                const Text(
                  'نسخة محلية وسحابية',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
                ),
                const SizedBox(height: 8),
                const Text(
                  'تبقى قاعدة البيانات محلية على الهاتف. ملف النسخة متوافق مع برنامجكم الحالي، وتقدر تحفظه في iCloud Drive أو Google Drive من نافذة المشاركة. الربط التلقائي السحابي يتطلب إعداد حساب الخدمة للتطبيق الجديد.',
                ),
                const SizedBox(height: 12),
                Text(
                  'المشتركون: ${controller.customers.length}   ·   الحركات: ${controller.transactions.length}',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        _BackupTile(
          icon: Icons.phone_iphone,
          color: _green,
          title: 'قاعدة بيانات الجهاز',
          subtitle: 'حفظ تلقائي محلي مع كل تعديل',
          status: 'يعمل دون إنترنت',
        ),
        const SizedBox(height: 9),
        const SizedBox(height: 9),
        _ICloudPanel(controller: controller),
        const SizedBox(height: 9),
        _BackupTile(
          icon: Icons.add_to_drive_outlined,
          color: _orange,
          title: 'Google Drive',
          subtitle: 'احفظ النسخة فيه من نافذة المشاركة',
          status: 'الربط التلقائي يحتاج OAuth للتطبيق الجديد',
        ),
        const SizedBox(height: 18),
        FilledButton.icon(
          onPressed: () => _exportBackup(context, controller),
          icon: const Icon(Icons.cloud_upload_outlined),
          label: const Text('حفظ / مشاركة نسخة الآن'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () => _importJson(context, controller),
          icon: const Icon(Icons.restore),
          label: const Text('استعادة نسخة JSON'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () => _importJson(context, controller, merge: true),
          icon: const Icon(Icons.merge_type),
          label: const Text('دمج نسخة مع البيانات الحالية'),
        ),
      ],
    ),
  );
}

class _BackupTile extends StatelessWidget {
  const _BackupTile({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.status,
  });
  final IconData icon;
  final Color color;
  final String title, subtitle, status;
  @override
  Widget build(BuildContext context) => Card(
    child: ListTile(
      leading: CircleAvatar(
        backgroundColor: color.withValues(alpha: .14),
        child: Icon(icon, color: color),
      ),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w900)),
      subtitle: Text(subtitle),
      trailing: Text(
        status,
        style: TextStyle(color: Theme.of(context).hintColor, fontSize: 11),
      ),
    ),
  );
}

class _ICloudPanel extends StatefulWidget {
  const _ICloudPanel({required this.controller});
  final AppController controller;

  @override
  State<_ICloudPanel> createState() => _ICloudPanelState();
}

class _ICloudPanelState extends State<_ICloudPanel> {
  bool _available = false;
  bool _connected = false;
  bool _busy = false;
  String _folder = '';
  String _message = 'افتح iCloud Drive واختر مجلد النسخ';

  @override
  void initState() {
    super.initState();
    _available = !kIsWeb && Platform.isIOS;
    if (_available) _refresh();
  }

  Future<void> _refresh() async {
    try {
      final status = await ICloudDriveBackup.status();
      if (!mounted) return;
      setState(() {
        _connected = status['connected'] == true;
        _folder = '${status['folderName'] ?? ''}';
        _message = _connected
            ? 'مجلد iCloud Drive: $_folder'
            : 'اختَر مجلدًا في iCloud Drive لتفعيل النسخ التلقائي';
      });
    } catch (e) {
      if (mounted) setState(() => _message = 'تعذر فحص iCloud Drive: $e');
    }
  }

  Future<void> _chooseFolder() async {
    setState(() => _busy = true);
    try {
      final result = await ICloudDriveBackup.chooseFolder();
      if (result['cancelled'] != true) {
        await _refresh();
        if (mounted) {
          _snack(
            context,
            'تم ربط مجلد iCloud. استعد النسخة الموجودة أو احفظ نسخة هذا الجهاز.',
          );
        }
      }
    } catch (e) {
      if (mounted) _snack(context, 'تعذر اختيار مجلد iCloud: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveNow() async {
    if (!_connected) {
      _snack(context, 'اختَر مجلد iCloud أولًا');
      return;
    }
    setState(() => _busy = true);
    try {
      await ICloudDriveBackup.save(widget.controller.backup);
      await widget.controller.setSetting('icloudAutoBackup', true);
      if (mounted) {
        setState(
          () => _message = 'حُفظت النسخة، والنسخ التلقائي يعمل بعد كل تعديل',
        );
        _snack(context, 'تم حفظ النسخة في iCloud Drive وتفعيل النسخ التلقائي');
      }
    } catch (e) {
      if (mounted) _snack(context, 'تعذر حفظ نسخة iCloud: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restore() async {
    if (!_connected) {
      _snack(context, 'اختَر مجلد iCloud Drive الذي يحتوي على النسخة أولًا');
      return;
    }
    try {
      final backup = await ICloudDriveBackup.restore();
      final count = (backup['customers'] as List?)?.length ?? 0;
      if (!mounted) return;
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('استعادة نسخة iCloud'),
          content: Text(
            'تحتوي النسخة على $count مشترك. ستُستبدل بيانات هذا الجهاز بعد حفظها محليًا. بيانات الدخول تبقى على الجهاز. متابعة؟',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('استعادة'),
            ),
          ],
        ),
      );
      if (confirm == true && mounted) {
        final message = await widget.controller.importBackup(
          backup,
          merge: false,
        );
        if (mounted) _snack(context, message);
      }
    } catch (e) {
      if (mounted) _snack(context, 'تعذر استعادة نسخة iCloud: $e');
    }
  }

  Future<void> _disconnect() async {
    try {
      await ICloudDriveBackup.disconnect();
      await widget.controller.setSetting('icloudAutoBackup', false);
      await _refresh();
      if (mounted) {
        _snack(
          context,
          'توقف النسخ التلقائي؛ النسخة الموجودة في iCloud تبقى محفوظة',
        );
      }
    } catch (e) {
      if (mounted) _snack(context, 'تعذر فصل مجلد iCloud: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final auto = widget.controller.settings['icloudAutoBackup'] == true;
    if (!_available) {
      return _BackupTile(
        icon: Icons.cloud_outlined,
        color: _blue,
        title: 'iCloud Drive',
        subtitle: 'احفظ النسخة من نافذة المشاركة على الآيفون',
        status: 'يحتاج جهاز iPhone',
      );
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const CircleAvatar(
                backgroundColor: Color(0x142787F4),
                child: Icon(Icons.cloud_outlined, color: _blue),
              ),
              title: const Text(
                'iCloud Drive',
                style: TextStyle(fontWeight: FontWeight.w900),
              ),
              subtitle: Text(_message),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: auto && _connected,
              onChanged: _connected && !_busy
                  ? (value) async {
                      if (value) {
                        final confirm = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('تفعيل النسخ التلقائي'),
                            content: const Text(
                              'سيُحدّث التطبيق ملف النسخة في iCloud بعد كل تغيير، وسيستبدل أي نسخة سابقة في المجلد نفسه.',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(ctx, false),
                                child: const Text('إلغاء'),
                              ),
                              FilledButton(
                                onPressed: () => Navigator.pop(ctx, true),
                                child: const Text('تفعيل'),
                              ),
                            ],
                          ),
                        );
                        if (confirm == true) {
                          await widget.controller.setSetting(
                            'icloudAutoBackup',
                            true,
                          );
                        }
                      } else {
                        await widget.controller.setSetting(
                          'icloudAutoBackup',
                          false,
                        );
                      }
                    }
                  : null,
              title: const Text('نسخ تلقائي بعد كل تعديل'),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.end,
              children: [
                OutlinedButton.icon(
                  onPressed: _busy ? null : _chooseFolder,
                  icon: const Icon(Icons.folder_open_outlined),
                  label: Text(_connected ? 'تغيير المجلد' : 'اختيار مجلد'),
                ),
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : _restore,
                  icon: const Icon(Icons.restore_rounded),
                  label: const Text('استعادة آخر نسخة'),
                ),
                FilledButton.icon(
                  onPressed: _busy ? null : _saveNow,
                  icon: const Icon(Icons.cloud_upload_outlined),
                  label: const Text('حفظ نسخة الآن'),
                ),
                if (_connected)
                  TextButton.icon(
                    onPressed: _busy ? null : _disconnect,
                    icon: const Icon(Icons.link_off),
                    label: const Text('فصل iCloud'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _FeaturePage extends StatelessWidget {
  const _FeaturePage({
    required this.title,
    required this.icon,
    required this.color,
  });
  final String title;
  final IconData icon;
  final Color color;
  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircleAvatar(
            radius: 42,
            backgroundColor: color.withValues(alpha: .12),
            child: Icon(icon, color: color, size: 42),
          ),
          const SizedBox(height: 16),
          Text(
            title,
            style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 22),
          ),
          const SizedBox(height: 8),
          Text(
            'هذه الشاشة ضمن مخطط التطبيق الجديد، وسيتم ربطها بالخدمة بعد تجهيز الإعدادات.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Theme.of(context).hintColor),
          ),
        ],
      ),
    ),
  );
}

class DeviceLinksPage extends StatefulWidget {
  const DeviceLinksPage({super.key, required this.controller});
  final AppController controller;

  @override
  State<DeviceLinksPage> createState() => _DeviceLinksPageState();
}

class _DeviceLinksPageState extends State<DeviceLinksPage> {
  static const _tabs = <(String, String, IconData)>[
    ('link', 'لينك', Icons.link_rounded),
    ('sector', 'سكتور', Icons.settings_input_antenna_rounded),
    ('switch', 'سويج', Icons.dns_rounded),
  ];
  String _category = 'link';

  static List<Map<String, dynamic>> _readDevices(AppController controller) {
    final value = controller.settings['networkDevices'];
    if (value is! List) return <Map<String, dynamic>>[];
    return value
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
  }

  List<Map<String, dynamic>> get _devices => _readDevices(widget.controller);

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.controller,
    builder: (context, _) {
      final devices = _devices
          .where((device) => device['category'] == _category)
          .toList();
      final current = _tabs.firstWhere((tab) => tab.$1 == _category);
      return Scaffold(
        appBar: AppBar(
          title: const Text(
            'ربط الأجهزة',
            style: TextStyle(fontWeight: FontWeight.w900),
          ),
          centerTitle: true,
        ),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
              child: Container(
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  color: _purple.withValues(alpha: .08),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Row(
                  children: [
                    for (final tab in _tabs)
                      Expanded(
                        child: _DeviceCategoryTab(
                          title: tab.$2,
                          icon: tab.$3,
                          selected: tab.$1 == _category,
                          onTap: () => setState(() => _category = tab.$1),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: devices.isEmpty
                  ? _DeviceEmptyState(
                      title: 'لا توجد أجهزة مربوطة',
                      description:
                          'أضف ${current.$2} واختر اللوحة ونوع الجهاز، ثم احفظ بيانات الاتصال محليًا.',
                      icon: current.$3,
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                      itemCount: devices.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 10),
                      itemBuilder: (context, index) => _DeviceCard(
                        device: devices[index],
                        onDelete: () => _removeDevice(devices[index]),
                      ),
                    ),
            ),
          ],
        ),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: () => _showAddDevice(context, _category),
          backgroundColor: _purple,
          foregroundColor: Colors.white,
          icon: const Icon(Icons.add_rounded),
          label: Text('إضافة ${current.$2}'),
        ),
      );
    },
  );

  Future<void> _showAddDevice(
    BuildContext context,
    String initialCategory,
  ) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (_) => _AddNetworkDeviceSheet(
        controller: widget.controller,
        initialCategory: initialCategory,
      ),
    );
  }

  Future<void> _removeDevice(Map<String, dynamic> device) async {
    final id = '${device['id']}';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('حذف الجهاز؟'),
        content: Text(
          'سيتم حذف ${device['name'] ?? 'الجهاز'} وبيانات دخوله من هذا الجهاز.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('إلغاء'),
          ),
          FilledButton.tonal(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final next = _devices.where((item) => '${item['id']}' != id).toList();
    await const FlutterSecureStorage().delete(
      key: 'networkDevice.$id.username',
    );
    await const FlutterSecureStorage().delete(
      key: 'networkDevice.$id.password',
    );
    await widget.controller.setSetting('networkDevices', next);
  }
}

class _DeviceCategoryTab extends StatelessWidget {
  const _DeviceCategoryTab({
    required this.title,
    required this.icon,
    required this.selected,
    required this.onTap,
  });
  final String title;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(2),
    child: Material(
      color: selected ? _purple : Colors.transparent,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 7),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 18, color: selected ? Colors.white : null),
              const SizedBox(width: 6),
              Text(
                title,
                style: TextStyle(
                  color: selected ? Colors.white : null,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _DeviceEmptyState extends StatelessWidget {
  const _DeviceEmptyState({
    required this.title,
    required this.description,
    required this.icon,
  });
  final String title;
  final String description;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: _purple.withValues(alpha: .65), size: 56),
          const SizedBox(height: 14),
          Text(
            title,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 8),
          Text(
            description,
            textAlign: TextAlign.center,
            style: TextStyle(color: Theme.of(context).hintColor),
          ),
        ],
      ),
    ),
  );
}

class _DeviceCard extends StatelessWidget {
  const _DeviceCard({required this.device, required this.onDelete});
  final Map<String, dynamic> device;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final category = switch ('${device['category']}') {
      'switch' => 'سويج',
      'sector' => 'سكتور',
      _ => 'لينك',
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
        child: Row(
          children: [
            IconButton(
              tooltip: 'حذف الجهاز',
              onPressed: onDelete,
              icon: const Icon(Icons.delete_outline_rounded, color: _red),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    '${device['name'] ?? 'جهاز'}',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${device['board'] ?? 'المشروع الوطني'} · $category · ${device['type'] ?? ''}',
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      color: Theme.of(context).hintColor,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '${device['ip'] ?? ''}',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: _purple.withValues(alpha: .1),
                borderRadius: BorderRadius.circular(13),
              ),
              child: const Icon(Icons.router_rounded, color: _purple),
            ),
          ],
        ),
      ),
    );
  }
}

class _AddNetworkDeviceSheet extends StatefulWidget {
  const _AddNetworkDeviceSheet({
    required this.controller,
    required this.initialCategory,
  });
  final AppController controller;
  final String initialCategory;

  @override
  State<_AddNetworkDeviceSheet> createState() => _AddNetworkDeviceSheetState();
}

class _AddNetworkDeviceSheetState extends State<_AddNetworkDeviceSheet> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _ip = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  String _category = 'link';
  String _type = '';
  String _board = 'المشروع الوطني';
  bool _hidePassword = true;
  bool _saving = false;

  List<String> get _types => switch (_category) {
    'switch' => const ['Cisco', 'MikroTik'],
    'sector' => const ['Ubnt', 'MikroTik', 'Mimosa'],
    _ => const ['Ubiquiti', 'MikroTik', 'Mimosa'],
  };

  List<String> get _boards {
    final configured = widget.controller.settings['portalBoards'];
    if (configured is List && configured.whereType<String>().isNotEmpty) {
      return configured.whereType<String>().toList();
    }
    return const ['المشروع الوطني'];
  }

  @override
  void initState() {
    super.initState();
    _category = widget.initialCategory;
    _type = _types.first;
    if (!_boards.contains(_board)) _board = _boards.first;
  }

  @override
  void dispose() {
    _name.dispose();
    _ip.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final categoryLabel = _category == 'switch'
        ? 'سويج'
        : _category == 'sector'
        ? 'سكتور'
        : 'لينك';
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * .92,
        child: Column(
          children: [
            const SizedBox(height: 10),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey.shade400,
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
              child: Text(
                'إضافة $categoryLabel',
                style: const TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
            Expanded(
              child: Form(
                key: _formKey,
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  children: [
                    const Text(
                      'اللوحة',
                      style: TextStyle(
                        color: _purple,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 6),
                    DropdownButtonFormField<String>(
                      initialValue: _board,
                      decoration: const InputDecoration(
                        prefixIcon: Icon(Icons.dns_outlined),
                      ),
                      items: _boards
                          .map(
                            (board) => DropdownMenuItem(
                              value: board,
                              child: Text(board),
                            ),
                          )
                          .toList(),
                      onChanged: (value) =>
                          setState(() => _board = value ?? _board),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'القسم',
                      style: TextStyle(
                        color: _purple,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 7),
                    Row(
                      children: [
                        for (final tab in _DeviceLinksPageState._tabs)
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsetsDirectional.only(end: 6),
                              child: _DeviceChoiceCard(
                                title: tab.$2,
                                icon: tab.$3,
                                selected: tab.$1 == _category,
                                onTap: () => setState(() {
                                  _category = tab.$1;
                                  if (!_types.contains(_type)) {
                                    _type = _types.first;
                                  }
                                }),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'النوع',
                      style: TextStyle(
                        color: _purple,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 7),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _types
                          .map(
                            (type) => SizedBox(
                              width:
                                  (MediaQuery.sizeOf(context).width - 48) / 2,
                              child: _DeviceChoiceCard(
                                title: type,
                                icon: type.toLowerCase().contains('mikro')
                                    ? Icons.router_rounded
                                    : Icons.settings_input_antenna_rounded,
                                selected: type == _type,
                                onTap: () => setState(() => _type = type),
                              ),
                            ),
                          )
                          .toList(),
                    ),
                    const SizedBox(height: 14),
                    _deviceField(
                      _name,
                      'اسم الجهاز',
                      Icons.badge_outlined,
                      validator: (v) => v == null || v.trim().isEmpty
                          ? 'اكتب اسم الجهاز'
                          : null,
                    ),
                    const SizedBox(height: 9),
                    _deviceField(
                      _ip,
                      'IP',
                      Icons.account_tree_outlined,
                      keyboardType: TextInputType.url,
                      validator: (v) => v == null || v.trim().isEmpty
                          ? 'اكتب عنوان الجهاز'
                          : null,
                    ),
                    const SizedBox(height: 9),
                    _deviceField(_username, 'User', Icons.person_outline),
                    const SizedBox(height: 9),
                    TextFormField(
                      controller: _password,
                      obscureText: _hidePassword,
                      decoration: InputDecoration(
                        hintText: 'Password',
                        prefixIcon: IconButton(
                          tooltip: _hidePassword
                              ? 'إظهار كلمة المرور'
                              : 'إخفاء كلمة المرور',
                          onPressed: () =>
                              setState(() => _hidePassword = !_hidePassword),
                          icon: Icon(
                            _hidePassword
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                        ),
                        suffixIcon: const Icon(Icons.lock_outline_rounded),
                      ),
                    ),
                    const SizedBox(height: 10),
                    const Row(
                      children: [
                        Icon(Icons.info_outline, color: _purple, size: 18),
                        SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'تُحفظ بيانات الدخول مشفّرة على هذا الجهاز. اكتشاف الموديل يحتاج اتصالًا ناجحًا بالشبكة.',
                            style: TextStyle(
                              fontSize: 12,
                              color: Color(0xFF777681),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: SizedBox(
                width: double.infinity,
                height: 52,
                child: FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: _purple),
                  onPressed: _saving ? null : _save,
                  child: _saving
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text(
                          'إضافة',
                          style: TextStyle(fontWeight: FontWeight.w900),
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _deviceField(
    TextEditingController controller,
    String hint,
    IconData icon, {
    TextInputType? keyboardType,
    String? Function(String?)? validator,
  }) => TextFormField(
    controller: controller,
    keyboardType: keyboardType,
    validator: validator,
    decoration: InputDecoration(hintText: hint, suffixIcon: Icon(icon)),
  );

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);
    try {
      final id = DateTime.now().microsecondsSinceEpoch.toString();
      await const FlutterSecureStorage().write(
        key: 'networkDevice.$id.username',
        value: _username.text.trim(),
      );
      await const FlutterSecureStorage().write(
        key: 'networkDevice.$id.password',
        value: _password.text,
      );
      final devices = _DeviceLinksPageState._readDevices(widget.controller);
      devices.add({
        'id': id,
        'name': _name.text.trim(),
        'ip': _ip.text.trim(),
        'board': _board,
        'category': _category,
        'type': _type,
        'createdAt': DateTime.now().toIso8601String(),
      });
      await widget.controller.setSetting('networkDevices', devices);
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) _snack(context, 'تعذر حفظ بيانات الجهاز: $error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }
}

class _DeviceChoiceCard extends StatelessWidget {
  const _DeviceChoiceCard({
    required this.title,
    required this.icon,
    required this.selected,
    required this.onTap,
  });
  final String title;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(16),
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      constraints: const BoxConstraints(minHeight: 64),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      decoration: BoxDecoration(
        color: selected
            ? _purple.withValues(alpha: .12)
            : Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: selected ? _purple : Theme.of(context).dividerColor,
          width: selected ? 1.8 : 1,
        ),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: selected ? _purple : null, size: 20),
          const SizedBox(height: 4),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: selected ? _purple : null,
              fontWeight: FontWeight.w800,
              fontSize: 12,
            ),
          ),
        ],
      ),
    ),
  );
}

class _AppDrawer extends StatelessWidget {
  const _AppDrawer({required this.controller, required this.onSelect});
  final AppController controller;
  final ValueChanged<int> onSelect;
  @override
  Widget build(BuildContext context) => Drawer(
    width: MediaQuery.sizeOf(context).width * .86,
    child: SafeArea(
      child: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(18, 20, 18, 20),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topRight,
                end: Alignment.bottomLeft,
                colors: [
                  Color(0xFF2C91FF),
                  Color(0xFF1767C9),
                  Color(0xFF164B9B),
                ],
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Row(
                  textDirection: ui.TextDirection.ltr,
                  children: [
                    IconButton(
                      onPressed: () => controller.setSetting(
                        'themeMode',
                        controller.dark ? 'light' : 'dark',
                      ),
                      icon: Icon(
                        controller.dark ? Icons.light_mode : Icons.dark_mode,
                        color: Colors.white,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: 'تعديل اسم الوكيل',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => _editAgentName(context, controller),
                      icon: const Icon(Icons.edit_rounded, color: Colors.white),
                    ),
                    Flexible(
                      child: Directionality(
                        textDirection: ui.TextDirection.rtl,
                        child: Text(
                          '${controller.settings['agentName'] ?? ''}'
                                  .trim()
                                  .isEmpty
                              ? 'إدارة المشتركين'
                              : '${controller.settings['agentName']}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 22,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Row(
                  textDirection: ui.TextDirection.ltr,
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Directionality(
                      textDirection: ui.TextDirection.rtl,
                      child: Text(
                        _isMorning() ? 'صباح الخير' : 'مساء الخير',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _GreetingGlyph(morning: _isMorning()),
                  ],
                ),
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 11,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: .12),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: .28),
                    ),
                  ),
                  child: Column(
                    children: [
                      _DrawerSummaryRow(
                        icon: Icons.groups_rounded,
                        title: 'عدد المشتركين',
                        value: '${controller.customers.length}',
                      ),
                      Divider(
                        height: 17,
                        color: Colors.white.withValues(alpha: .22),
                      ),
                      _DrawerSummaryRow(
                        icon: Icons.account_balance_wallet_rounded,
                        title: 'إجمالي الديون',
                        value: _money(controller.totalDebt),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              children: [
                _DrawerItem(
                  icon: Icons.person_outline,
                  title: 'حسابي',
                  onTap: () => onSelect(4),
                ),
                _DrawerItem(
                  icon: Icons.devices_other,
                  title: 'ربط الأجهزة',
                  onTap: () => onSelect(5),
                ),
                _DrawerItem(
                  icon: Icons.chat_bubble_outline,
                  title: 'قسم الواتساب',
                  onTap: () => onSelect(4),
                ),
                _DrawerItem(
                  icon: Icons.receipt_long,
                  title: 'سجل العمليات',
                  onTap: () => onSelect(1),
                ),
                _DrawerItem(
                  icon: Icons.attach_money,
                  title: 'الأرباح والمصروفات',
                  onTap: () => onSelect(4),
                ),
                _DrawerItem(
                  icon: Icons.note_alt_outlined,
                  title: 'الملاحظات',
                  onTap: () => onSelect(4),
                ),
                _DrawerItem(
                  icon: Icons.file_upload_outlined,
                  title: 'استيراد من Excel',
                  onTap: () => _importExcel(context, controller),
                ),
                _DrawerItem(
                  icon: Icons.file_download_outlined,
                  title: 'تصدير إلى Excel',
                  onTap: () => _exportExcel(context, controller),
                ),
                const Divider(),
                _DrawerItem(
                  icon: Icons.speed,
                  title: 'اختبار سرعة الإنترنت',
                  onTap: () => onSelect(2),
                ),
                _DrawerItem(
                  icon: Icons.network_ping,
                  title: 'PING',
                  onTap: () => onSelect(3),
                ),
                _DrawerItem(
                  icon: Icons.settings,
                  title: 'إعدادات التطبيق',
                  onTap: () => onSelect(4),
                ),
                _DrawerItem(
                  icon: Icons.logout_rounded,
                  title: 'تسجيل الخروج',
                  onTap: () {
                    controller.signOut();
                    Navigator.of(context).pop();
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

bool _isMorning() {
  final hour = DateTime.now().hour;
  return hour >= 5 && hour < 17;
}

Future<void> _editAgentName(
  BuildContext context,
  AppController controller,
) async {
  final input = TextEditingController(
    text: '${controller.settings['agentName'] ?? ''}',
  );
  final name = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('اسم الوكيل'),
      content: TextField(
        controller: input,
        autofocus: true,
        textDirection: ui.TextDirection.rtl,
        textInputAction: TextInputAction.done,
        decoration: const InputDecoration(hintText: 'اكتب اسم الوكيل'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, input.text.trim()),
          child: const Text('حفظ'),
        ),
      ],
    ),
  );
  input.dispose();
  if (name != null && name.isNotEmpty) {
    await controller.setSetting('agentName', name);
  }
}

class _DrawerSummaryRow extends StatelessWidget {
  const _DrawerSummaryRow({
    required this.icon,
    required this.title,
    required this.value,
  });
  final IconData icon;
  final String title;
  final String value;

  @override
  Widget build(BuildContext context) => Row(
    textDirection: ui.TextDirection.rtl,
    children: [
      Icon(icon, color: Colors.white.withValues(alpha: .95), size: 20),
      const SizedBox(width: 9),
      Expanded(
        child: Text(
          title,
          style: TextStyle(
            color: Colors.white.withValues(alpha: .94),
            fontSize: 15,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      Text(
        value,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 18,
          fontWeight: FontWeight.w900,
        ),
      ),
    ],
  );
}

class _GreetingGlyph extends StatefulWidget {
  const _GreetingGlyph({required this.morning});
  final bool morning;

  @override
  State<_GreetingGlyph> createState() => _GreetingGlyphState();
}

class _GreetingGlyphState extends State<_GreetingGlyph>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1900),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _animation,
    builder: (context, child) {
      final phase = _animation.value * math.pi * 2;
      return Transform.translate(
        offset: Offset(0, math.sin(phase) * 2.2),
        child: Transform.rotate(
          angle: widget.morning ? math.sin(phase) * .08 : math.sin(phase) * .13,
          child: child,
        ),
      );
    },
    child: Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Colors.white.withValues(alpha: .15),
        boxShadow: [
          BoxShadow(
            color:
                (widget.morning
                        ? const Color(0xFFFFD45D)
                        : const Color(0xFFFFE56E))
                    .withValues(alpha: .3),
            blurRadius: 13,
            spreadRadius: 1,
          ),
        ],
      ),
      child: Icon(
        widget.morning ? Icons.wb_sunny_rounded : Icons.nightlight_round,
        color: widget.morning
            ? const Color(0xFFFFD45D)
            : const Color(0xFFFFE56E),
        size: 25,
      ),
    ),
  );
}

class _DrawerItem extends StatelessWidget {
  const _DrawerItem({
    required this.icon,
    required this.title,
    required this.onTap,
  });
  final IconData icon;
  final String title;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => ListTile(
    leading: Icon(icon, color: _blue),
    title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
    trailing: const Icon(Icons.chevron_left),
    onTap: onTap,
  );
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.icon,
    required this.title,
    required this.subtitle,
  });
  final IconData icon;
  final String title, subtitle;
  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 56, color: Theme.of(context).disabledColor),
        const SizedBox(height: 12),
        Text(
          title,
          style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 18),
        ),
        const SizedBox(height: 6),
        Text(subtitle, style: TextStyle(color: Theme.of(context).hintColor)),
      ],
    ),
  );
}

class _MiniEmpty extends StatelessWidget {
  const _MiniEmpty({required this.text});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(15),
    child: Center(
      child: Text(text, style: TextStyle(color: Theme.of(context).hintColor)),
    ),
  );
}

Future<void> _showCustomerForm(
  BuildContext context,
  AppController c, [
  Map<String, dynamic>? current,
]) async {
  final name = TextEditingController(text: '${current?['name'] ?? ''}');
  final phone = TextEditingController(
    text: '${current?['phone'] ?? current?['line'] ?? ''}',
  );
  final packageName = TextEditingController(
    text: '${current?['package'] ?? ''}',
  );
  final price = TextEditingController(text: '${current?['price'] ?? ''}');
  final renewal = TextEditingController(
    text:
        '${current?['renewalDate'] ?? DateFormat('yyyy-MM-dd').format(DateTime.now().add(const Duration(days: 30)))}',
  );
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        8,
        20,
        MediaQuery.viewInsetsOf(ctx).bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              current == null ? 'إضافة مشترك' : 'تعديل المشترك',
              style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 16),
            _FormField(label: 'اسم المشترك', controller: name),
            _FormField(
              label: 'رقم الهاتف',
              controller: phone,
              keyboardType: TextInputType.phone,
            ),
            _FormField(label: 'الباقة / اسم الاشتراك', controller: packageName),
            _FormField(
              label: 'السعر الشهري (د.ع)',
              controller: price,
              keyboardType: TextInputType.number,
            ),
            _FormField(
              label: 'تاريخ الانتهاء (YYYY-MM-DD)',
              controller: renewal,
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                icon: const Icon(Icons.save),
                label: const Text('حفظ المشترك'),
                onPressed: () async {
                  if (name.text.trim().isEmpty) {
                    _snack(ctx, 'اكتب اسم المشترك');
                    return;
                  }
                  final item = <String, dynamic>{
                    ...?current,
                    'id':
                        current?['id'] ??
                        DateTime.now().microsecondsSinceEpoch.toString(),
                    'name': name.text.trim(),
                    'phone': phone.text.trim(),
                    'package': packageName.text.trim(),
                    'price':
                        double.tryParse(price.text.replaceAll(',', '')) ?? 0,
                    'renewalDate': renewal.text.trim(),
                    'activationDate':
                        current?['activationDate'] ??
                        DateFormat('yyyy-MM-dd').format(DateTime.now()),
                    'status': 'active',
                    'createdAt':
                        current?['createdAt'] ??
                        DateTime.now().toUtc().toIso8601String(),
                  };
                  await c.upsertCustomer(item);
                  if (ctx.mounted) Navigator.pop(ctx);
                },
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _FormField extends StatelessWidget {
  const _FormField({
    required this.label,
    required this.controller,
    this.keyboardType,
  });
  final String label;
  final TextEditingController controller;
  final TextInputType? keyboardType;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 11),
    child: TextField(
      controller: controller,
      keyboardType: keyboardType,
      textAlign: TextAlign.right,
      decoration: InputDecoration(labelText: label),
    ),
  );
}

Future<void> _showCustomerDetails(
  BuildContext context,
  AppController c,
  Map<String, dynamic> customer, {
  ValueChanged<int>? onNavigate,
}) async {
  final tx =
      c.transactions.where((t) => t['customerId'] == customer['id']).toList()
        ..sort(
          (a, b) => '${b['createdAt'] ?? b['date']}'.compareTo(
            '${a['createdAt'] ?? a['date']}',
          ),
        );
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => _CustomerDetailsPage(
        controller: c,
        customer: customer,
        transactions: tx,
        onNavigate: onNavigate,
      ),
    ),
  );
}

class _CustomerDetailsPage extends StatelessWidget {
  const _CustomerDetailsPage({
    required this.controller,
    required this.customer,
    required this.transactions,
    this.onNavigate,
  });

  final AppController controller;
  final Map<String, dynamic> customer;
  final List<Map<String, dynamic>> transactions;
  final ValueChanged<int>? onNavigate;

  String _value(List<String> keys, {String fallback = '—'}) {
    for (final key in keys) {
      final value = customer[key];
      if (value != null && '$value'.trim().isNotEmpty) return '$value';
    }
    return fallback;
  }

  String _remainingText() {
    final end = DateTime.tryParse(_value(['renewalDate', 'expiryDate']));
    if (end == null) return '—';
    final deadline = DateTime(end.year, end.month, end.day, 23, 59);
    final difference = deadline.difference(DateTime.now());
    if (difference.isNegative) return 'منتهي';
    final days = difference.inDays;
    final hours = difference.inHours.remainder(24);
    final minutes = difference.inMinutes.remainder(60);
    return '$days يوم و$hours ساعة و$minutes دقيقة';
  }

  Future<void> _delete(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('حذف المشترك'),
        content: Text('تحذف ${customer['name'] ?? 'هذا المشترك'} وكل حركاته؟'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          FilledButton.tonal(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    await controller.deleteCustomer('${customer['id']}');
    if (context.mounted) Navigator.pop(context);
  }

  Future<void> _setPaused(BuildContext context) async {
    final paused = customer['isPaused'] == true;
    await controller.upsertCustomer({...customer, 'isPaused': !paused});
    if (context.mounted) {
      _snack(
        context,
        paused ? 'تم استئناف المشترك' : 'تم إيقاف المشترك مؤقتًا',
      );
    }
  }

  Future<void> _share(BuildContext context) async {
    final text = [
      'بيانات المشترك: ${customer['name'] ?? ''}',
      'الهاتف: ${_value(['phone', 'line'])}',
      'اليوزر: ${_value(['username', 'user', 'profile'])}',
      'الباقة: ${_value(['package', 'subscriptionName'])}',
      'السعر: ${_money(customer['price'])}',
      'تاريخ التفعيل: ${_displayDate(_value(['activationDate', 'startDate']))}',
      'تاريخ الانتهاء: ${_displayDate(_value(['renewalDate', 'expiryDate']))}',
      'الدين المتبقي: ${_money(controller.debtFor(customer))}',
    ].join('\n');
    await SharePlus.instance.share(ShareParams(text: text));
  }

  Future<void> _renew(BuildContext context) async {
    final days = TextEditingController(text: '30');
    final amount = TextEditingController(text: '${customer['price'] ?? ''}');
    final result = await showDialog<(int, double)?>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تجديد الاشتراك'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('تجديد ${customer['name'] ?? ''}'),
            TextField(
              controller: days,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'مدة التجديد بالأيام',
              ),
            ),
            TextField(
              controller: amount,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'مبلغ الاشتراك (د.ع)',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () {
              final d = int.tryParse(days.text.trim());
              final a = double.tryParse(amount.text.replaceAll(',', '').trim());
              if (d == null || d < 1 || d > 366 || a == null || a < 0) {
                _snack(ctx, 'تحقق من مدة التجديد والمبلغ');
                return;
              }
              Navigator.pop(ctx, (d, a));
            },
            child: const Text('تأكيد التجديد'),
          ),
        ],
      ),
    );
    days.dispose();
    amount.dispose();
    if (result == null || !context.mounted) return;
    final today = DateTime.now();
    final oldEnd = DateTime.tryParse(_value(['renewalDate', 'expiryDate']));
    final base = oldEnd != null && oldEnd.isAfter(today) ? oldEnd : today;
    final end = base.add(Duration(days: result.$1));
    final updated = {
      ...customer,
      'activationDate': DateFormat('yyyy-MM-dd').format(today),
      'renewalDate': DateFormat('yyyy-MM-dd').format(end),
      'status': 'active',
      'isPaused': false,
    };
    await controller.upsertCustomer(updated);
    if (result.$2 > 0) {
      await controller.addTransaction(
        customerId: '${customer['id']}',
        type: 'charge',
        amount: result.$2,
        description: 'تجديد الاشتراك',
      );
    }
    if (context.mounted) {
      _snack(
        context,
        'تم تجديد الاشتراك حتى ${DateFormat('yyyy-MM-dd').format(end)}',
      );
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) {
      final days = AppController._days(customer);
      final expired = AppController._status(customer) == 'expired' || days < 0;
      final near = !expired && days <= 3;
      final accent = expired
          ? _red
          : near
          ? _orange
          : _green;
      final receivedPower = _value([
        'receivedPower',
        'signalPower',
        'rxPower',
        'opticalPower',
      ]);
      final connection = _value(
        ['connectionStatus', 'networkStatus'],
        fallback: customer['isOnline'] == true
            ? 'Up · متصل'
            : customer['isOnline'] == false
            ? 'Down · غير متصل'
            : 'غير متاح',
      );
      final detailRows = <(String, String, bool)>[
        ('الاسم', _value(['name']), false),
        ('رقم الهاتف', _value(['phone', 'line']), true),
        ('اليوزر', _value(['username', 'user', 'profile']), true),
        ('اسم الجهاز', _value(['deviceName', 'device', 'routerName']), false),
        ('IP المشترك', _value(['ipAddress', 'ip', 'subscriberIp']), false),
        ('مبلغ الاشتراك', _money(customer['price']), false),
        ('نوع الاشتراك', _value(['subscriptionName', 'package']), false),
        (
          'تاريخ البداية',
          _displayDate(_value(['activationDate', 'startDate'])),
          false,
        ),
        (
          'تاريخ الانتهاء',
          _displayDate(_value(['renewalDate', 'expiryDate'])),
          false,
        ),
        ('الوقت المتبقي', _remainingText(), false),
      ];
      return Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              SizedBox(
                height: 56,
                child: Row(
                  textDirection: ui.TextDirection.rtl,
                  children: [
                    _DetailAction(
                      Icons.delete_outline_rounded,
                      _red,
                      'حذف',
                      () => _delete(context),
                    ),
                    _DetailAction(
                      Icons.wifi_off_rounded,
                      _red,
                      'تعطيل الإشارة',
                      () async {
                        await controller.upsertCustomer({
                          ...customer,
                          'isBlocked': !(customer['isBlocked'] == true),
                        });
                        if (context.mounted) {
                          _snack(
                            context,
                            customer['isBlocked'] == true
                                ? 'تم تفعيل الإشارة'
                                : 'تم تعطيل الإشارة',
                          );
                        }
                      },
                    ),
                    _DetailAction(
                      Icons.pause_circle_outline_rounded,
                      _orange,
                      customer['isPaused'] == true ? 'استئناف' : 'إيقاف مؤقت',
                      () => _setPaused(context),
                    ),
                    _DetailAction(
                      Icons.print_outlined,
                      _purple,
                      'طباعة / مشاركة',
                      () => _share(context),
                    ),
                    _DetailAction(
                      Icons.share_outlined,
                      _green,
                      'مشاركة',
                      () => _share(context),
                    ),
                    _DetailAction(
                      Icons.edit_outlined,
                      Colors.black87,
                      'تعديل',
                      () {
                        _showCustomerForm(context, controller, customer);
                      },
                    ),
                    _DetailAction(
                      Icons.chat_bubble_outline_rounded,
                      _green,
                      'رسائل واتساب',
                      () => _chooseWhatsappTemplate(
                        context,
                        controller,
                        customer,
                      ),
                    ),
                    _DetailAction(
                      Icons.history_rounded,
                      Colors.black87,
                      'سجل الحركات',
                      () {
                        Scrollable.ensureVisible(
                          context,
                          duration: const Duration(milliseconds: 350),
                        );
                      },
                    ),
                    _DetailAction(
                      Icons.arrow_forward_rounded,
                      Colors.black87,
                      'رجوع',
                      () => Navigator.pop(context),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 15,
                      ),
                      decoration: BoxDecoration(
                        color: accent,
                        borderRadius: BorderRadius.circular(16),
                        boxShadow: [
                          BoxShadow(
                            color: accent.withValues(alpha: .2),
                            blurRadius: 12,
                            offset: const Offset(0, 5),
                          ),
                        ],
                      ),
                      child: Row(
                        textDirection: ui.TextDirection.rtl,
                        children: [
                          Expanded(
                            child: Text(
                              '${customer['name'] ?? 'مشترك'}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w900,
                                fontSize: 18,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            'الدين: ${_money(controller.debtFor(customer))}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    Card(
                      color: near ? const Color(0xFFFFF4DF) : null,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(color: accent.withValues(alpha: .75)),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
                        child: Column(
                          children: detailRows
                              .map(
                                (row) => _CustomerDetailRow(
                                  label: row.$1,
                                  value: row.$2,
                                  copyable: row.$3,
                                ),
                              )
                              .toList(),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Row(
                              children: [
                                const Icon(
                                  Icons.settings_ethernet_rounded,
                                  color: _blue,
                                  size: 20,
                                ),
                                const SizedBox(width: 7),
                                const Expanded(
                                  child: Text(
                                    'المعلومات الفنية للاشتراك',
                                    textAlign: TextAlign.right,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  onPressed: () => _snack(
                                    context,
                                    'حدّث معلومات الخط من لوحة الوكيل بعد ربطها',
                                  ),
                                  icon: const Icon(
                                    Icons.refresh_rounded,
                                    color: _blue,
                                  ),
                                  tooltip: 'تحديث',
                                ),
                              ],
                            ),
                            Row(
                              children: [
                                Expanded(
                                  child: _TechnicalMetric(
                                    title: 'قدرة الإشارة المستلمة',
                                    value: receivedPower == '—'
                                        ? '—'
                                        : '$receivedPower dBm',
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: _TechnicalMetric(
                                    title: 'الحالة',
                                    value: connection,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            _DetailLine(
                              label: 'FAT',
                              value: _value(['fat', 'FAT']),
                            ),
                            _DetailLine(
                              label: 'FDT',
                              value: _value(['fdt', 'FDT']),
                            ),
                            _DetailLine(
                              label: 'الشركة المصنّعة',
                              value: _value(['manufacturer', 'vendor']),
                            ),
                            _DetailLine(
                              label: 'الرقم التسلسلي',
                              value: _value(['serialNumber', 'serial']),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: _DetailActionTile(
                            icon: Icons.add_circle_outline,
                            label: 'إضافة دين',
                            color: _orange,
                            onTap: () => _transactionDialog(
                              context,
                              controller,
                              customer,
                              'charge',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _DetailActionTile(
                            icon: Icons.refresh_rounded,
                            label: 'تجديد',
                            color: _blue,
                            onTap: () => _renew(context),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _DetailActionTile(
                            icon: Icons.payments_outlined,
                            label: 'تسديد',
                            color: _green,
                            onTap: () => _transactionDialog(
                              context,
                              controller,
                              customer,
                              'income',
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Text(
                      'سجل الحركات',
                      style: Theme.of(context).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w900),
                    ),
                    const SizedBox(height: 6),
                    if (transactions.isEmpty)
                      const _MiniEmpty(text: 'لا توجد حركات مسجلة')
                    else
                      ...transactions
                          .take(20)
                          .map(
                            (transaction) => ListTile(
                              dense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                              title: Text(
                                transaction['type'] == 'income'
                                    ? 'تسديد واصل'
                                    : transaction['type'] == 'charge'
                                    ? 'إضافة دين'
                                    : '${transaction['type']}',
                              ),
                              subtitle: Text(
                                '${transaction['date'] ?? ''} · ${transaction['description'] ?? ''}',
                              ),
                              trailing: Text(
                                _money(transaction['amount']),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                          ),
                  ],
                ),
              ),
            ],
          ),
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: 1,
          onDestinationSelected: (value) {
            Navigator.pop(context);
            onNavigate?.call(value);
          },
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.home_outlined),
              label: 'الرئيسية',
            ),
            NavigationDestination(
              icon: Icon(Icons.people_outline),
              label: 'المشتركون',
            ),
            NavigationDestination(
              icon: Icon(Icons.speed_outlined),
              label: 'سرعة النت',
            ),
            NavigationDestination(
              icon: Icon(Icons.network_ping_outlined),
              label: 'فحص البنك',
            ),
            NavigationDestination(
              icon: Icon(Icons.settings_outlined),
              label: 'الإعدادات',
            ),
          ],
        ),
      );
    },
  );
}

class _DetailAction extends StatelessWidget {
  const _DetailAction(this.icon, this.color, this.tooltip, this.onPressed);
  final IconData icon;
  final Color color;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Expanded(
    child: IconButton(
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      onPressed: onPressed,
      icon: Icon(icon, color: color, size: 24),
    ),
  );
}

class _DetailActionTile extends StatelessWidget {
  const _DetailActionTile({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(14),
    child: Container(
      height: 90,
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .13),
        border: Border.all(color: color.withValues(alpha: .28)),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: color, size: 27),
          const SizedBox(height: 6),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w900),
          ),
        ],
      ),
    ),
  );
}

class _CustomerDetailRow extends StatelessWidget {
  const _CustomerDetailRow({
    required this.label,
    required this.value,
    this.copyable = false,
  });
  final String label;
  final String value;
  final bool copyable;

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minHeight: 40),
    padding: const EdgeInsets.symmetric(vertical: 4),
    decoration: BoxDecoration(
      border: Border(
        bottom: BorderSide(
          color: Theme.of(context).dividerColor.withValues(alpha: .75),
        ),
      ),
    ),
    child: Row(
      textDirection: ui.TextDirection.ltr,
      children: [
        Expanded(
          child: Row(
            textDirection: ui.TextDirection.ltr,
            children: [
              if (copyable && value != '—')
                IconButton(
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints.tightFor(
                    width: 32,
                    height: 32,
                  ),
                  padding: EdgeInsets.zero,
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: value));
                    if (context.mounted) _snack(context, 'تم النسخ');
                  },
                  icon: const Icon(Icons.copy_rounded, size: 17),
                ),
              Expanded(
                child: Text(
                  value,
                  textAlign: TextAlign.left,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 100,
          child: Text(
            label,
            textAlign: TextAlign.right,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
      ],
    ),
  );
}

class _TechnicalMetric extends StatelessWidget {
  const _TechnicalMetric({required this.title, required this.value});
  final String title;
  final String value;

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minHeight: 62),
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
    decoration: BoxDecoration(
      color: const Color(0xFFE9F6F0),
      border: Border.all(color: _green.withValues(alpha: .4)),
      borderRadius: BorderRadius.circular(13),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 10, color: Theme.of(context).hintColor),
        ),
        const SizedBox(height: 3),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: Color(0xFF188B60),
            fontWeight: FontWeight.w900,
          ),
        ),
      ],
    ),
  );
}

class _DetailLine extends StatelessWidget {
  const _DetailLine({required this.label, required this.value});
  final String label, value;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      children: [
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.left,
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
        ),
        Text(label, style: TextStyle(color: Theme.of(context).hintColor)),
      ],
    ),
  );
}

Future<void> _transactionDialog(
  BuildContext context,
  AppController c,
  Map<String, dynamic> customer,
  String type,
) async {
  final amount = TextEditingController();
  final desc = TextEditingController();
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(type == 'income' ? 'تسجيل واصل' : 'تسجيل دين'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('${customer['name']}'),
          TextField(
            controller: amount,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'المبلغ (د.ع)'),
          ),
          TextField(
            controller: desc,
            decoration: const InputDecoration(labelText: 'الوصف (اختياري)'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('إلغاء'),
        ),
        OutlinedButton(
          onPressed: () => _saveTransactionFromDialog(
            context,
            ctx,
            c,
            customer,
            type,
            amount.text,
            desc.text,
            sendMessage: false,
          ),
          child: const Text('حفظ'),
        ),
        FilledButton.icon(
          onPressed: () => _saveTransactionFromDialog(
            context,
            ctx,
            c,
            customer,
            type,
            amount.text,
            desc.text,
            sendMessage: true,
          ),
          icon: const Icon(Icons.chat),
          label: const Text('حفظ وإرسال'),
        ),
      ],
    ),
  );
}

Future<void> _selectCustomerForTransaction(
  BuildContext context,
  AppController c,
  String type,
) async {
  final owing = type == 'income'
      ? c.customers.where((customer) => c.debtFor(customer) > 0).toList()
      : c.customers;
  final chosen = await showModalBottomSheet<Map<String, dynamic>>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(ctx).height * .8,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                type == 'income'
                    ? 'اختر مشترك عليه دين لتسجيل الواصل'
                    : 'اختر مشترك',
                style: const TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 18,
                ),
              ),
            ),
            Expanded(
              child: owing.isEmpty
                  ? const _EmptyState(
                      icon: Icons.check_circle_outline,
                      title: 'ماكو مشتركين عليهم ديون',
                      subtitle: '',
                    )
                  : ListView(
                      children: owing
                          .map(
                            (item) => ListTile(
                              title: Text('${item['name']}'),
                              subtitle: Text('${item['phone'] ?? ''}'),
                              trailing: Text(_money(c.debtFor(item))),
                              onTap: () => Navigator.pop(ctx, item),
                            ),
                          )
                          .toList(),
                    ),
            ),
          ],
        ),
      ),
    ),
  );
  if (chosen != null && context.mounted) {
    _transactionDialog(context, c, chosen, type);
  }
}

Future<void> _saveTransactionFromDialog(
  BuildContext pageContext,
  BuildContext dialogContext,
  AppController controller,
  Map<String, dynamic> customer,
  String type,
  String rawAmount,
  String description, {
  required bool sendMessage,
}) async {
  final value = double.tryParse(rawAmount.replaceAll(',', '').trim());
  if (value == null || value <= 0) {
    _snack(dialogContext, 'أدخل مبلغًا صحيحًا');
    return;
  }
  await controller.addTransaction(
    customerId: '${customer['id']}',
    type: type,
    amount: value,
    description: description.trim(),
  );
  if (!dialogContext.mounted) return;
  Navigator.pop(dialogContext);
  if (sendMessage) {
    await _sendCustomerTemplate(
      pageContext,
      controller,
      customer,
      type == 'income' ? 'debtPayment' : 'debtAdded',
      amountOverride: value,
    );
  }
}

Future<void> _chooseWhatsappTemplate(
  BuildContext context,
  AppController controller,
  Map<String, dynamic> customer,
) async {
  final selected = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(18, 4, 18, 12),
            child: Align(
              alignment: Alignment.centerRight,
              child: Text(
                'اختر نوع الرسالة',
                style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900),
              ),
            ),
          ),
          ...messageTemplates.map(
            (template) => ListTile(
              leading: Icon(template.icon, color: _green),
              title: Text(template.title),
              subtitle: Text(template.subtitle),
              trailing: const Icon(Icons.chevron_left),
              onTap: () => Navigator.pop(ctx, template.id),
            ),
          ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
  if (selected != null && context.mounted) {
    await _sendCustomerTemplate(context, controller, customer, selected);
  }
}

Future<void> _sendCustomerTemplate(
  BuildContext context,
  AppController controller,
  Map<String, dynamic> customer,
  String templateId, {
  double? amountOverride,
}) async {
  final phone = _iraqiWhatsAppNumber(
    '${customer['phone'] ?? customer['line'] ?? ''}',
  );
  if (phone.isEmpty) {
    _snack(context, 'رقم هاتف المشترك غير موجود أو غير صالح');
    return;
  }
  final template = messageTemplates.firstWhere((item) => item.id == templateId);
  final storedTemplates = controller.settings['messageTemplates'];
  final custom = storedTemplates is Map
      ? '${storedTemplates[templateId] ?? ''}'
      : '';
  final debt = controller.debtFor(customer);
  final related =
      controller.transactions
          .where((t) => t['customerId'] == customer['id'])
          .toList()
        ..sort(
          (a, b) => '${b['createdAt'] ?? b['date']}'.compareTo(
            '${a['createdAt'] ?? a['date']}',
          ),
        );
  final wantedType = templateId == 'debtPayment'
      ? 'income'
      : templateId == 'debtAdded'
      ? 'charge'
      : '';
  final relevantTransaction = wantedType.isEmpty
      ? null
      : related.where((t) => t['type'] == wantedType).firstOrNull;
  final price = _asDouble(customer['price']);
  final amount =
      amountOverride ??
      (wantedType.isEmpty ? price : _asDouble(relevantTransaction?['amount']));
  final activation = _displayDate('${customer['activationDate'] ?? ''}');
  final expiry = _displayDate('${customer['renewalDate'] ?? ''}');
  final expiryDate = DateTime.tryParse('${customer['renewalDate'] ?? ''}');
  final rawRemainingDays = expiryDate == null
      ? 0
      : DateTime(expiryDate.year, expiryDate.month, expiryDate.day)
            .difference(
              DateTime(
                DateTime.now().year,
                DateTime.now().month,
                DateTime.now().day,
              ),
            )
            .inDays;
  final remainingDays = math.max(0, rawRemainingDays);
  final unpaid = _asDouble(
    customer['unpaid'] ??
        customer['unpaidAmount'] ??
        customer['activationUnpaid'],
  );
  final values = <String, String>{
    '{name}': '${customer['name'] ?? ''}',
    '{phone}': '${customer['phone'] ?? customer['line'] ?? ''}',
    '{package}': '${customer['package'] ?? ''}',
    '{subscription}':
        '${customer['subscriptionName'] ?? customer['package'] ?? ''}',
    '{endDate}': expiry,
    '{date}': expiry,
    '{days}': '$remainingDays',
    '{debt}': _amountText(debt),
    '{amount}': _amountText(amount),
    '{paid}': _amountText(amount),
    '{subscriptionAmount}': _amountText(price),
    '{price}': _money(price),
    '{startDate}': activation,
    '{activationDate}': activation,
    '{remaining}': '$remainingDays',
    '{remainingDebt}': _amountText(debt),
    '{totalDebt}': _amountText(debt),
    '{status}': expiryDate == null || rawRemainingDays < 0 ? 'منتهي' : 'فعّال',
    '{unpaid}': _amountText(unpaid),
    '{officeName}': '${controller.settings['officeName'] ?? ''}',
    '{officePhone}': '${controller.settings['officePhone'] ?? ''}',
    '{officeHours}': '${controller.settings['officeHours'] ?? ''}',
    '{officeAddress}': '${controller.settings['officeAddress'] ?? ''}',
    '{officeOpenFrom}': '${controller.settings['officeOpenFrom'] ?? ''}',
    '{officeOpenTo}': '${controller.settings['officeOpenTo'] ?? ''}',
  };
  final message = renderMessageTemplate(
    custom.isEmpty ? template.defaultText : custom,
    values,
    debt: debt,
    unpaid: unpaid,
  );
  final editor = TextEditingController(text: message);
  final reviewedMessage = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('مراجعة الرسالة — ${template.title}'),
      content: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(ctx).height * .56,
        ),
        child: TextField(
          controller: editor,
          minLines: 8,
          maxLines: null,
          keyboardType: TextInputType.multiline,
          textAlign: TextAlign.right,
          decoration: const InputDecoration(
            labelText: 'نص الرسالة',
            alignLabelWithHint: true,
            border: OutlineInputBorder(),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('إلغاء'),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.pop(ctx, editor.text.trim()),
          icon: const Icon(Icons.open_in_new),
          label: const Text('فتح واتساب'),
        ),
      ],
    ),
  );
  editor.dispose();
  if (reviewedMessage == null || !context.mounted) return;
  final uri = Uri.https('wa.me', '/$phone', {'text': reviewedMessage});
  if (!await launchUrl(uri, mode: LaunchMode.externalApplication) &&
      context.mounted) {
    _snack(context, 'تعذر فتح واتساب');
  }
}

String _iraqiWhatsAppNumber(String input) {
  var digits = input.replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.startsWith('00')) digits = digits.substring(2);
  if (digits.startsWith('964')) return digits;
  if (digits.startsWith('0')) return '964${digits.substring(1)}';
  if (digits.length == 10 && digits.startsWith('7')) return '964$digits';
  return digits.length >= 8 ? digits : '';
}

double _asDouble(Object? value) =>
    value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

String _amountText(Object? value) =>
    NumberFormat('#,##0', 'en_US').format(_asDouble(value));

String _displayDate(String input) {
  final date = DateTime.tryParse(input);
  return date == null ? input : DateFormat('yyyy-MM-dd').format(date);
}

Future<void> _importJson(
  BuildContext context,
  AppController c, {
  bool merge = false,
}) async {
  try {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (picked.isEmpty) return;
    final file = picked.first;
    final bytes = await file.xFile.readAsBytes();
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('محتوى ملف JSON غير صالح');
    }
    final count = (decoded['customers'] as List?)?.length ?? 0;
    if (!context.mounted) return;
    final accept = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(merge ? 'دمج النسخة الاحتياطية' : 'استعادة النسخة'),
        content: Text(
          'الملف يحتوي على $count مشترك. ${merge ? 'ستُضاف البيانات غير الموجودة إلى البيانات الحالية.' : 'ستُستبدل بيانات المشتركين والحركات الحالية بعد حفظها محليًا.'} بيانات الدخول السحابية لا تنتقل.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(merge ? 'دمج' : 'استعادة'),
          ),
        ],
      ),
    );
    if (accept == true) {
      final result = await c.importBackup(
        Map<String, dynamic>.from(decoded),
        merge: merge,
      );
      if (context.mounted) _snack(context, result);
    }
  } catch (e) {
    if (context.mounted) _snack(context, 'تعذر استيراد النسخة: $e');
  }
}

Future<void> _exportBackup(BuildContext context, AppController c) async {
  try {
    final directory = await getTemporaryDirectory();
    final date = DateFormat('yyyy-MM-dd_HH-mm').format(DateTime.now());
    final file = File('${directory.path}/إدارة-المشتركين-$date.json');
    await file.writeAsString(
      const JsonEncoder.withIndent('  ').convert(c.backup),
      flush: true,
    );
    await SharePlus.instance.share(
      ShareParams(
        title: 'نسخة إدارة المشتركين',
        text: 'نسخة احتياطية محلية متوافقة مع البرنامج السابق',
        files: [XFile(file.path, mimeType: 'application/json')],
        fileNameOverrides: ['إدارة-المشتركين-$date.json'],
      ),
    );
  } catch (e) {
    if (context.mounted) _snack(context, 'تعذر مشاركة النسخة: $e');
  }
}

Future<void> _exportExcel(BuildContext context, AppController c) async {
  try {
    final book = xl.Excel.createExcel();
    final sheet = book['المشتركون'];
    sheet.appendRow(
      [
        'الاسم الثلاثي',
        'رقم الهاتف',
        'اسم الاشتراك',
        'الباقة',
        'السعر الشهري',
        'الدين المتبقي',
        'تاريخ التفعيل',
        'تاريخ الانتهاء',
      ].map((value) => xl.TextCellValue(value)).toList(),
    );
    for (final customer in c.customers) {
      sheet.appendRow(
        [
          customer['name'],
          customer['phone'] ?? customer['line'],
          customer['subscriptionName'],
          customer['package'],
          customer['price'],
          c.debtFor(customer),
          customer['activationDate'],
          customer['renewalDate'],
        ].map((e) => e == null ? null : xl.TextCellValue('$e')).toList(),
      );
    }
    final bytes = book.encode();
    if (bytes == null) throw Exception('تعذر تجهيز ملف Excel');
    final dir = await getTemporaryDirectory();
    final file = File(
      '${dir.path}/المشتركون-${DateFormat('yyyy-MM-dd').format(DateTime.now())}.xlsx',
    );
    await file.writeAsBytes(bytes, flush: true);
    await SharePlus.instance.share(
      ShareParams(
        title: 'تصدير المشتركين',
        files: [
          XFile(
            file.path,
            mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
          ),
        ],
      ),
    );
  } catch (e) {
    if (context.mounted) _snack(context, 'تعذر تصدير Excel: $e');
  }
}

Future<void> _importExcel(BuildContext context, AppController c) async {
  try {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'xls'],
    );
    if (result.isEmpty) return;
    final bytes = await result.first.xFile.readAsBytes();
    final book = xl.Excel.decodeBytes(bytes);
    final sheet = book.tables.values.firstOrNull;
    if (sheet == null) throw Exception('الملف لا يحتوي ورقة بيانات');
    final rows = sheet.rows;
    if (rows.length < 2) throw Exception('لا توجد بيانات لاستيرادها');
    final headers = rows.first
        .map((cell) => '${cell?.value ?? ''}'.trim().toLowerCase())
        .toList();
    String val(List<xl.Data?> row, List<String> aliases) {
      for (var i = 0; i < headers.length && i < row.length; i++) {
        if (aliases.any(headers[i].contains)) {
          return '${row[i]?.value ?? ''}'.trim();
        }
      }
      return '';
    }

    var added = 0;
    for (final row in rows.skip(1)) {
      final name = val(row, ['الاسم', 'firstname', 'name', 'full name']);
      if (name.isEmpty) continue;
      final phone = val(row, ['الهاتف', 'phone', 'mobile']);
      final profile = val(row, ['الاشتراك', 'username', 'profile']);
      final expiry = val(row, ['انتهاء', 'expiration', 'expiry']);
      await c.upsertCustomer({
        'id': DateTime.now().microsecondsSinceEpoch.toString(),
        'name': name,
        'phone': phone,
        'subscriptionName': profile,
        'package': val(row, ['الباقة', 'package', 'plan']),
        'price': double.tryParse(val(row, ['السعر', 'price'])) ?? 0,
        'renewalDate': _parseDate(expiry),
        'activationDate': DateFormat('yyyy-MM-dd').format(DateTime.now()),
        'status': 'active',
      });
      added++;
    }
    if (context.mounted) _snack(context, 'تم استيراد $added مشترك');
  } catch (e) {
    if (context.mounted) _snack(context, 'تعذر استيراد Excel: $e');
  }
}

String _parseDate(String value) {
  final normalized = value.replaceAllMapped(
    RegExp('[٠-٩]'),
    (m) => '${'٠١٢٣٤٥٦٧٨٩'.indexOf(m[0]!)}',
  );
  final parsed =
      DateTime.tryParse(normalized) ??
      DateTime.tryParse(normalized.replaceAll('/', '-'));
  return parsed == null
      ? DateFormat('yyyy-MM-dd')
            .format(DateTime.now().add(const Duration(days: 30)))
      : DateFormat('yyyy-MM-dd').format(parsed);
}

Future<void> _editOffice(BuildContext context, AppController c) async {
  final name = TextEditingController(text: '${c.settings['officeName'] ?? ''}');
  final phone = TextEditingController(
    text: '${c.settings['officePhone'] ?? ''}',
  );
  final hours = TextEditingController(
    text: '${c.settings['officeHours'] ?? ''}',
  );
  final address = TextEditingController(
    text: '${c.settings['officeAddress'] ?? ''}',
  );
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('معلومات المكتب'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: name,
            decoration: const InputDecoration(labelText: 'اسم المكتب'),
          ),
          TextField(
            controller: phone,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(labelText: 'رقم الهاتف'),
          ),
          TextField(
            controller: hours,
            decoration: const InputDecoration(labelText: 'أوقات الدوام'),
          ),
          TextField(
            controller: address,
            decoration: const InputDecoration(labelText: 'العنوان'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          onPressed: () async {
            await c.setSetting('officeName', name.text.trim());
            await c.setSetting('officePhone', phone.text.trim());
            await c.setSetting('officeHours', hours.text.trim());
            await c.setSetting('officeAddress', address.text.trim());
            if (ctx.mounted) Navigator.pop(ctx);
          },
          child: const Text('حفظ'),
        ),
      ],
    ),
  );
}

Future<void> _editMessageTemplate(
  BuildContext context,
  AppController controller,
  MessageTemplate template,
) async {
  final savedTemplates = Map<String, dynamic>.from(
    controller.settings['messageTemplates'] is Map
        ? controller.settings['messageTemplates'] as Map
        : const <String, dynamic>{},
  );
  final editor = TextEditingController(
    text: '${savedTemplates[template.id] ?? template.defaultText}',
  );
  final screenHeight = MediaQuery.sizeOf(context).height;
  final keyboardHeight = MediaQuery.viewInsetsOf(context).bottom;
  final dialogHeight = math.min(
    screenHeight * .84,
    screenHeight - keyboardHeight - 36,
  );
  await showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
      child: SizedBox(
        height: math.max(300, dialogHeight),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 14),
          child: Column(
            children: [
              Row(
                children: [
                  IconButton(
                    tooltip: 'إغلاق',
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      'تعديل ${template.title}',
                      textAlign: TextAlign.right,
                      style: const TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 18,
                      ),
                    ),
                  ),
                ],
              ),
              const Divider(),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.only(top: 6, bottom: 12),
                  children: [
                    Text(
                      'المتغيرات المتاحة',
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        color: Theme.of(ctx).colorScheme.primary,
                      ),
                      textAlign: TextAlign.right,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      template.variables.join('  ·  '),
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        color: Theme.of(ctx).hintColor,
                        height: 1.65,
                      ),
                    ),
                    if (template.conditions.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.all(11),
                        decoration: BoxDecoration(
                          color: Theme.of(ctx).colorScheme.primaryContainer
                              .withValues(alpha: .55),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          template.conditions,
                          textAlign: TextAlign.right,
                          style: const TextStyle(height: 1.55),
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    TextField(
                      controller: editor,
                      minLines: 10,
                      maxLines: null,
                      keyboardType: TextInputType.multiline,
                      textAlign: TextAlign.right,
                      decoration: const InputDecoration(
                        labelText: 'نص الرسالة',
                        alignLabelWithHint: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => editor.text = template.defaultText,
                      icon: const Icon(Icons.restore),
                      label: const Text('النص الافتراضي'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () async {
                        savedTemplates[template.id] = editor.text.trim();
                        await controller.setSetting(
                          'messageTemplates',
                          savedTemplates,
                        );
                        if (ctx.mounted) Navigator.pop(ctx);
                      },
                      icon: const Icon(Icons.save_outlined),
                      label: const Text('حفظ'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
  editor.dispose();
}

String _money(Object? value) {
  final number = value is num ? value : double.tryParse('$value') ?? 0;
  return '${NumberFormat('#,##0', 'en_US').format(number)} د.ع';
}

void _snack(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
  );
}
