import '../widgets/cloud_backup_passphrase.dart';
import '../core/i18n.dart';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../services/app_state.dart';
import '../services/central/central_bootstrap.dart';
import '../services/cloud_backup_service.dart';
import '../services/local_auth.dart';
import 'central_connect_screen.dart';
import 'shell.dart';

class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> with WidgetsBindingObserver {
  late final Future<void> _startup = _initialize();
  DateTime? _pausedAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _pausedAt = DateTime.now();
    } else if (state == AppLifecycleState.resumed) {
      final at = _pausedAt;
      _pausedAt = null;
      if (at != null &&
          AppState.i.settings['faceIdLock'] == true &&
          DateTime.now().difference(at) >
              Duration(
                  minutes:
                      (AppState.i.settings['faceIdLockMinutes'] as num?)
                              ?.toInt() ??
                          2)) {
        LocalAuthService.instance.lock();
      }
    }
  }

  Future<void> _initialize() async {
    // مع إعداد اتصال محفوظ: السيرفر المركزي هو المصدر ولا قاعدة تشغيل محلية.
    if (!await CentralBootstrap.instance.tryAttach(AppState.i)) {
      await AppState.i.loadLocal();
    }
    await LocalAuthService.instance.initialize();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
        future: _startup,
        builder: (context, startup) {
          if (startup.connectionState != ConnectionState.done) {
            return const Scaffold(
              body: Center(child: CircularProgressIndicator()),
            );
          }
          return ListenableBuilder(
            listenable: LocalAuthService.instance,
            builder: (context, _) {
              final auth = LocalAuthService.instance;
              if (auth.authenticated) return const Shell();
              if (!auth.hasAccount) {
                // لا حساب محلي بديل للمالك: الهوية من بوابة FTTH عبر السيرفر
                // المركزي. الجهاز المربوط يدخل مباشرة؛ غير المربوط يُعدّ أولاً.
                if (CentralBootstrap.instance.configured) return const Shell();
                return CentralConnectScreen(
                  firstRun: true,
                  onDone: () => setState(() {}),
                );
              }
              return LocalAccessScreen(isSetup: false);
            },
          );
        },
      );
}

class LocalAccessScreen extends StatefulWidget {
  final bool isSetup;
  const LocalAccessScreen({super.key, required this.isSetup});

  @override
  State<LocalAccessScreen> createState() => _LocalAccessScreenState();
}

class _LocalAccessScreenState extends State<LocalAccessScreen> {
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _hidePassword = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (!widget.isSetup) {
      final auth = LocalAuthService.instance;
      _username.text = auth.username ?? '';
      _password.text = auth.savedPassword ?? '';
      if (AppState.i.settings['faceIdLock'] == true) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _faceId());
      }
    }
  }

  Future<void> _faceId() async {
    if (_busy) return;
    final ok = await LocalAuthService.instance.signInWithBiometric();
    if (!ok && mounted) {
      setState(() => _error = 'ما تمّت المصادقة. استعمل كلمة المرور أو جرّب مرة ثانية');
    }
  }

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final user = _username.text.trim();
    final password = _password.text;
    if (user.isEmpty || password.isEmpty) {
      setState(() => _error = 'أدخل اسم المستخدم وكلمة المرور');
      return;
    }
    if (widget.isSetup && password.length < 6) {
      setState(() => _error = 'اجعل كلمة المرور 6 أحرف على الأقل');
      return;
    }
    if (widget.isSetup && password != _confirm.text) {
      setState(() => _error = 'كلمتا المرور غير متطابقتين');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (widget.isSetup) {
        await LocalAuthService.instance.createAccount(user, password);
      } else {
        final success = await LocalAuthService.instance.signIn(user, password);
        if (!success) {
          setState(() => _error = 'اسم المستخدم أو كلمة المرور غير صحيحة');
        }
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'ما نجح حفظ بيانات الدخول على الجهاز');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restoreCloudBackup({required bool fromICloud}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final cloud = CloudBackupService.instance;
      String? email;
      String? json;
      if (fromICloud) {
        json = await cloud.downloadICloudBackup();
      } else {
        email = await cloud.connectGoogleDrive();
        json = await cloud.downloadGoogleDriveBackup(allowPrompt: false);
      }
      if (json == null || json.isEmpty) {
        throw const FormatException('لم نعثر على نسخة احتياطية في السحابة');
      }
      if (!mounted) return;
      final plain = await unlockCloudBackup(context, json);
      if (plain == null) return;
      final decoded = jsonDecode(plain);
      if (decoded is! Map) {
        throw const FormatException('ملف النسخة الاحتياطية غير صالح');
      }
      final backup = Map<String, dynamic>.from(decoded);
      await AppState.i.importBackup(backup, merge: true);
      if (fromICloud) {
        await AppState.i.setSetting('cloudBackupICloudEnabled', true);
      } else {
        await AppState.i.setSetting('cloudBackupGoogleEmail', email);
        await AppState.i.setSetting('cloudBackupGoogleDriveEnabled', true);
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(Tr.t('تم تنزيل ودمج النسخة الاحتياطية'))),
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error is FormatException
              ? error.message
              : 'ما نجح استعادة النسخة؛ بيانات الجهاز بقيت محفوظة';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: Theme.of(context).brightness == Brightness.dark
                ? const [
                    Color(0xFF101116),
                    Color(0xFF171923),
                    Color(0xFF101116)
                  ]
                : const [
                    Color(0xFFF7F5FF),
                    Color(0xFFEAF2FF),
                    Color(0xFFF8F6FF)
                  ],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(22),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 100,
                      height: 100,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFF9E9),
                        borderRadius: BorderRadius.circular(29),
                        boxShadow: [
                          BoxShadow(
                            color: scheme.primary.withOpacity(.24),
                            blurRadius: 24,
                            offset: const Offset(0, 9),
                          ),
                        ],
                      ),
                      child: Image.asset('assets/brand/app_icon.png'),
                    ),
                    const SizedBox(height: 18),
                    const Text(
                      'إدارة المشتركين',
                      style:
                          TextStyle(fontSize: 27, fontWeight: FontWeight.w900),
                    ),
                    const SizedBox(height: 7),
                    Text(
                      widget.isSetup
                          ? 'أنشئ حسابك المحلي على هذا الجهاز'
                          : 'سجّل الدخول إلى حسابك المحلي',
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 25),
                    Card(
                      elevation: 5,
                      shadowColor: scheme.primary.withOpacity(.12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(27),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          children: [
                            TextField(
                              controller: _username,
                              textDirection: TextDirection.ltr,
                              textInputAction: TextInputAction.next,
                              decoration: InputDecoration(
                                labelText: Tr.t('الرقم أو اسم المستخدم المحلي'),
                                prefixIcon: Icon(Icons.person_outline_rounded),
                              ),
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: _password,
                              obscureText: _hidePassword,
                              textDirection: TextDirection.ltr,
                              textInputAction: widget.isSetup
                                  ? TextInputAction.next
                                  : TextInputAction.done,
                              onSubmitted: (_) {
                                if (!widget.isSetup) _submit();
                              },
                              decoration: InputDecoration(
                                labelText: Tr.t('كلمة المرور المحلية'),
                                prefixIcon:
                                    const Icon(Icons.lock_outline_rounded),
                                suffixIcon: IconButton(
                                  onPressed: () => setState(
                                      () => _hidePassword = !_hidePassword),
                                  icon: Icon(_hidePassword
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined),
                                ),
                              ),
                            ),
                            if (widget.isSetup) ...[
                              const SizedBox(height: 12),
                              TextField(
                                controller: _confirm,
                                obscureText: _hidePassword,
                                textDirection: TextDirection.ltr,
                                textInputAction: TextInputAction.done,
                                onSubmitted: (_) => _submit(),
                                decoration: InputDecoration(
                                  labelText: Tr.t('تأكيد كلمة المرور'),
                                  prefixIcon:
                                      Icon(Icons.verified_user_outlined),
                                ),
                              ),
                            ],
                            if (_error != null) ...[
                              const SizedBox(height: 12),
                              Align(
                                alignment: Alignment.centerRight,
                                child: Text(
                                  _error!,
                                  style: TextStyle(color: scheme.error),
                                ),
                              ),
                            ],
                            const SizedBox(height: 18),
                            SizedBox(
                              width: double.infinity,
                              height: 54,
                              child: FilledButton(
                                onPressed: _busy ? null : _submit,
                                child: _busy
                                    ? const SizedBox(
                                        width: 21,
                                        height: 21,
                                        child: CircularProgressIndicator(
                                            strokeWidth: 2),
                                      )
                                    : Text(widget.isSetup
                                        ? 'إنشاء الحساب المحلي'
                                        : 'تسجيل الدخول'),
                              ),
                            ),
                            if (!widget.isSetup &&
                                AppState.i.settings['faceIdLock'] == true) ...[
                              const SizedBox(height: 8),
                              SizedBox(
                                width: double.infinity,
                                child: OutlinedButton.icon(
                                  onPressed: _busy ? null : _faceId,
                                  icon: const Icon(Icons.face_rounded),
                                  label: Text(Tr.t('الدخول ببصمة الوجه')),
                                ),
                              ),
                            ],
                            const SizedBox(height: 8),
                            SizedBox(
                              width: double.infinity,
                              child: OutlinedButton.icon(
                                onPressed: _busy
                                    ? null
                                    : () => _restoreCloudBackup(
                                          fromICloud: false,
                                        ),
                                icon: const Icon(Icons.cloud_download_outlined),
                                label: const Text(
                                  'استعادة نسخة من Google Drive',
                                ),
                              ),
                            ),
                            if (defaultTargetPlatform == TargetPlatform.iOS)
                              SizedBox(
                                width: double.infinity,
                                child: OutlinedButton.icon(
                                  onPressed: _busy
                                      ? null
                                      : () => _restoreCloudBackup(
                                            fromICloud: true,
                                          ),
                                  icon: const Icon(Icons.cloud_circle_outlined),
                                  label: Text(Tr.t('استعادة نسخة من iCloud')),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      'حساب الدخول محلي لهذا الجهاز. ربط حساب البوابة يصير من داخل التطبيق.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          color: scheme.onSurfaceVariant, fontSize: 12),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
