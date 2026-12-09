import 'dart:io';

import 'package:flutter/material.dart';

import '../core/i18n.dart';
import '../core/semantic_colors.dart';
import '../services/app_state.dart';
import '../services/central/admin_api.dart';
import '../services/central/central_api_client.dart';
import '../services/central/central_bootstrap.dart';
import '../services/central/central_session.dart';
import 'server_trust_dialog.dart';

/// الاتصال بالسيرفر المركزي: اقتران جهاز بالرمز (أو دخول الوكيل لأول جهاز)،
/// وإدارة الأجهزة وحالة السيرفر لمن يملك الصلاحية. بنفس مكوّنات وألوان الشاشات
/// القائمة؛ الشكل البصري النهائي ينتظر المرجع المعتمد للاقتران.
class CentralConnectScreen extends StatefulWidget {
  const CentralConnectScreen(
      {super.key, this.bootstrap, this.firstRun = false, this.onDone});

  /// أول تشغيل: لا رجوع للخلف؛ الدخول الافتراضي ببوابة FTTH، وبعد الاتصال
  /// يظهر زر «إنهاء الإعداد والدخول» ينقل للتطبيق.
  final bool firstRun;
  final VoidCallback? onDone;

  /// للاختبارات.
  final CentralBootstrap? bootstrap;

  @override
  State<CentralConnectScreen> createState() => _CentralConnectScreenState();
}

class _CentralConnectScreenState extends State<CentralConnectScreen> {
  final _urls = TextEditingController();
  final _code = TextEditingController();
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _device = TextEditingController(text: _defaultDeviceName());
  bool _byCode = true, _busy = false, _hide = true;
  String? _error;
  CentralSessionInfo? _info;
  List<Map<String, dynamic>> _devices = const [];
  String? _newCode;
  Map<String, dynamic>? _status;
  List<Map<String, dynamic>> _backups = const [];

  CentralBootstrap get _boot => widget.bootstrap ?? CentralBootstrap.instance;

  static String _defaultDeviceName() {
    try {
      return Platform.localHostname;
    } catch (_) {
      return Tr.t('جهاز');
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.firstRun) _byCode = false;
    _load();
  }

  @override
  void dispose() {
    for (final c in [_urls, _code, _user, _pass, _device]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final saved = await _boot.savedUrls();
    if (mounted && saved.isNotEmpty) {
      _urls.text = saved.join('، ');
    } else if (mounted && Platform.isWindows && _urls.text.isEmpty) {
      // حاسبة المكتب: السيرفر على نفس الجهاز افتراضياً.
      _urls.text = 'https://127.0.0.1:4848';
    }
    final repos = _boot.repos;
    if (repos != null && AppState.i.centralMode) {
      try {
        final info = await repos.session.current();
        if (mounted) setState(() => _info = info);
        if (info.can('server.admin')) await _loadAdmin(repos.client);
      } catch (e) {
        if (mounted) setState(() => _error = _text(e));
      }
    }
  }

  Future<void> _loadAdmin(CentralApiClient client) async {
    final admin = AdminApi(client);
    final devices = await admin.devices();
    final status = await admin.serverStatus();
    List<Map<String, dynamic>> backups = const [];
    try {
      final b = await admin.backups();
      backups = [
        for (final i in (b['items'] as List? ?? const []))
          if (i is Map) Map<String, dynamic>.from(i)
      ];
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _backups = backups;
      _devices = [
        for (final d in (devices['items'] as List? ?? const []))
          if (d is Map) Map<String, dynamic>.from(d)
      ];
      _status = status;
    });
  }

  String _text(Object e) {
    if (e is CentralApiException) return e.message;
    if (e is CentralApiConfigException) return e.message;
    if (e is CentralApiIdentityException) {
      return Tr.t(
          'هوية السيرفر غير مطابقة للمثبّتة. إن لم تغيّر شهادة السيرفر فقد يكون الاتصال غير آمن؛ وإن غيّرتَها فافصل الجهاز وأعد الاقتران وطابق البصمة.');
    }
    if (e is CentralApiUnreachable) return Tr.t('تعذّر الوصول إلى السيرفر.');
    if (e is StateError) return e.message;
    return '$e';
  }

  List<Uri> _parsedUrls() => [
        for (final part in _urls.text.split(RegExp(r'[،,\s]+')))
          if (part.trim().isNotEmpty)
            Uri.parse(part.trim().contains('://') ? part.trim() : 'https://${part.trim()}')
      ];

  Future<void> _connect() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final urls = _parsedUrls();
      if (urls.isEmpty) throw StateError(Tr.t('أدخل عنوان السيرفر'));
      if (!await confirmServerIdentity(context, _boot, urls)) {
        throw StateError(Tr.t('لم تُؤكَّد هوية السيرفر؛ لا اتصال.'));
      }
      final info = await _boot.connect(
        urls,
        pairingCode: _byCode ? _code.text.trim() : null,
        username: _byCode ? null : _user.text.trim(),
        password: _byCode ? null : _pass.text,
        deviceName: _device.text.trim().isEmpty ? Tr.t('جهاز') : _device.text.trim(),
        platform: Platform.operatingSystem,
      );
      await AppState.i.attachCentral(_boot.ops,
          devicePrefs: await AppState.loadDevicePrefs());
      if (!mounted) return;
      setState(() => _info = info);
      if (info.can('server.admin')) await _loadAdmin(_boot.repos!.client);
    } catch (e) {
      if (mounted) setState(() => _error = _text(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disconnect() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(Tr.t('فصل الجهاز')),
        content: Text(
            Tr.t('سيُفصل هذا الجهاز عن السيرفر المركزي ولن تظهر بيانات حتى تعيد الاقتران. بياناتك القديمة على الجهاز تبقى محفوظة، ولا يعود التطبيق للعمل المحلي المستقل. المتابعة؟')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: Text(Tr.t('إلغاء'))),
          FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(Tr.t('فصل'))),
        ],
      ),
    );
    if (ok != true) return;
    await _boot.disconnect();
    AppState.i.detachCentral();
    if (mounted) {
      setState(() {
        _info = null;
        _devices = const [];
        _status = null;
      });
    }
  }

  Future<void> _newPairingCode() async {
    try {
      final data = await AdminApi(_boot.repos!.client)
          .pairingCode(role: 'partner');
      if (mounted) setState(() => _newCode = '${data['code']}');
    } catch (e) {
      if (mounted) setState(() => _error = _text(e));
    }
  }

  Future<void> _backupNow() async {
    final controller = TextEditingController();
    final phrase = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(Tr.t('نسخة احتياطية مشفّرة')),
        content: TextField(
          controller: controller,
          obscureText: true,
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(
              labelText: Tr.t('عبارة التشفير (12 حرفاً فأكثر)'),
              helperText: Tr.t('لا تُحفظ في أي مكان؛ بدونها لا تُستعاد النسخة')),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c), child: Text(Tr.t('إلغاء'))),
          FilledButton(
              onPressed: () => Navigator.pop(c, controller.text),
              child: Text(Tr.t('إنشاء'))),
        ],
      ),
    );
    controller.dispose();
    if (phrase == null || phrase.isEmpty) return;
    setState(() => _busy = true);
    try {
      final key = 'backup-${DateTime.now().microsecondsSinceEpoch}';
      await AdminApi(_boot.repos!.client)
          .createBackup(phrase, idempotencyKey: key);
      await _loadAdmin(_boot.repos!.client);
    } catch (e) {
      if (mounted) setState(() => _error = _text(e));
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _verify(String id) async {
    try {
      final r = await AdminApi(_boot.repos!.client).verifyBackup(id);
      final ok = r['valid'] == true;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(ok ? Tr.t('النسخة سليمة') : Tr.t('النسخة غير مطابقة للبصمة'))));
      }
    } catch (e) {
      if (mounted) setState(() => _error = _text(e));
    }
  }

  Future<void> _revoke(String id) async {
    try {
      await AdminApi(_boot.repos!.client)
          .revokeDevice(id, idempotencyKey: 'revoke-$id');
      await _loadAdmin(_boot.repos!.client);
    } catch (e) {
      if (mounted) setState(() => _error = _text(e));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
            automaticallyImplyLeading: !widget.firstRun,
            title: Text(widget.firstRun
                ? Tr.t('إعداد المكتب: السيرفر وبوابة FTTH')
                : Tr.t('السيرفر المركزي')),
            centerTitle: true),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            if (_error != null)
              Card(
                color: Theme.of(context).colorScheme.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(_error!),
                ),
              ),
            if (_info == null) ..._form(context) else ..._connected(context),
          ],
        ),
      );

  List<Widget> _form(BuildContext context) => [
        Text(Tr.t('اربط هذا الجهاز بالسيرفر المركزي'),
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
        const SizedBox(height: 14),
        TextField(
          controller: _urls,
          keyboardType: TextInputType.url,
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(
              labelText: Tr.t('عنوان السيرفر'),
              helperText: Tr.t('الشبكة المحلية أولاً ثم Tailscale، مفصولة بفاصلة')),
        ),
        SizedBox(height: 12),
        SegmentedButton<bool>(
          segments: [
            ButtonSegment(value: true, label: Text(Tr.t('رمز اقتران'))),
            ButtonSegment(
                value: false, label: Text(Tr.t('دخول بوابة FTTH (الوكيل)'))),
          ],
          selected: {_byCode},
          onSelectionChanged: (v) => setState(() => _byCode = v.first),
        ),
        const SizedBox(height: 12),
        if (_byCode)
          TextField(
            controller: _code,
            textDirection: TextDirection.ltr,
            decoration: InputDecoration(labelText: Tr.t('رمز الاقتران')),
          )
        else ...[
          TextField(
            controller: _user,
            textDirection: TextDirection.ltr,
            decoration:
                InputDecoration(labelText: Tr.t('رقم/اسم مستخدم بوابة FTTH')),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _pass,
            obscureText: _hide,
            textDirection: TextDirection.ltr,
            decoration: InputDecoration(
              labelText: Tr.t('كلمة مرور بوابة FTTH'),
              suffixIcon: IconButton(
                icon: Icon(_hide ? Icons.visibility_off : Icons.visibility),
                onPressed: () => setState(() => _hide = !_hide),
              ),
            ),
          ),
        ],
        const SizedBox(height: 8),
        TextField(
          controller: _device,
          decoration: InputDecoration(labelText: Tr.t('اسم هذا الجهاز')),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _busy ? null : _connect,
          icon: _busy
              ? const SizedBox(
                  height: 18,
                  width: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.link_rounded),
          label: Text(Tr.t('اتصال')),
        ),
      ];

  List<Widget> _connected(BuildContext context) {
    final info = _info!;
    return [
      Icon(Icons.check_circle_rounded,
          size: 64, color: SemanticColors.of(context).ok),
      const SizedBox(height: 8),
      Text(Tr.t('الجهاز مربوط بالسيرفر'),
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900)),
      const SizedBox(height: 14),
      if (widget.firstRun && widget.onDone != null) ...[
        FilledButton.icon(
          onPressed: widget.onDone,
          icon: const Icon(Icons.login_rounded),
          label: Text(Tr.t('إنهاء الإعداد والدخول للتطبيق')),
        ),
        const SizedBox(height: 14),
      ],
      Card(
        child: Column(children: [
          ListTile(
            leading: const Icon(Icons.devices_rounded),
            title: Text(Tr.t('هذا الجهاز')),
            subtitle: Text(info.deviceName),
          ),
          ListTile(
            leading: const Icon(Icons.badge_outlined),
            title: Text(Tr.t('الدور')),
            subtitle: Text(info.role),
          ),
          ListTile(
            leading: const Icon(Icons.people_outline_rounded),
            title: Text(Tr.t('عدد المشتركين')),
            subtitle: Text('${AppState.i.subs.length}'),
          ),
          if (_status != null)
            ListTile(
              leading: const Icon(Icons.dns_outlined),
              title: Text(Tr.t('حالة السيرفر')),
              subtitle: Text('${_status!['role'] ?? ''} · '
                  '${_status!['state'] ?? Tr.t('يعمل')}'),
            ),
        ]),
      ),
      const SizedBox(height: 12),
      FilledButton.icon(
        onPressed: _busy
            ? null
            : () async {
                setState(() => _busy = true);
                try {
                  await AppState.i.refreshCentral(force: true);
                } catch (e) {
                  _error = _text(e);
                }
                if (mounted) setState(() => _busy = false);
              },
        icon: const Icon(Icons.sync_rounded),
        label: Text(Tr.t('تحديث الآن')),
      ),
      if (info.can('server.admin')) ...[
        const SizedBox(height: 20),
        Text(Tr.t('الأجهزة'),
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
        const SizedBox(height: 6),
        for (final d in _devices)
          Card(
            child: ListTile(
              leading: const Icon(Icons.smartphone_rounded),
              title: Text('${d['name'] ?? ''}'),
              subtitle: Text('${d['role'] ?? ''}'
                  '${d['revokedAt'] != null ? ' · ${Tr.t('ملغى')}' : ''}'),
              trailing: d['revokedAt'] != null || d['deviceId'] == info.deviceId
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.block_rounded),
                      tooltip: Tr.t('إلغاء الجهاز'),
                      onPressed: () => _revoke('${d['deviceId']}'),
                    ),
            ),
          ),
        OutlinedButton.icon(
          onPressed: _newPairingCode,
          icon: const Icon(Icons.add_link_rounded),
          label: Text(Tr.t('رمز اقتران لجهاز جديد')),
        ),
        if (_newCode != null)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: SelectableText(_newCode!,
                textAlign: TextAlign.center,
                textDirection: TextDirection.ltr,
                style: const TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 3)),
          ),
      ],
      if (info.can('backup.run')) ...[
        const SizedBox(height: 20),
        Text(Tr.t('النسخ الاحتياطي'),
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
        const SizedBox(height: 6),
        for (final b in _backups.take(8))
          Card(
            child: ListTile(
              leading: const Icon(Icons.lock_outline_rounded),
              title: Text('${b['backupId'] ?? b['id'] ?? ''}',
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(fontSize: 12)),
              subtitle: Text('${b['createdAt'] ?? b['at'] ?? ''}'),
              trailing: IconButton(
                icon: const Icon(Icons.verified_outlined),
                tooltip: Tr.t('تحقق'),
                onPressed: () => _verify('${b['backupId'] ?? b['id']}'),
              ),
            ),
          ),
        OutlinedButton.icon(
          onPressed: _busy ? null : _backupNow,
          icon: const Icon(Icons.backup_outlined),
          label: Text(Tr.t('نسخة احتياطية الآن')),
        ),
      ],
      const SizedBox(height: 20),
      OutlinedButton.icon(
        onPressed: _disconnect,
        icon: const Icon(Icons.link_off_rounded),
        label: Text(Tr.t('فصل هذا الجهاز')),
      ),
    ];
  }
}
