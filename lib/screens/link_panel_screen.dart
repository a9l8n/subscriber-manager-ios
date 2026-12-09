import 'package:flutter/material.dart';
import '../core/i18n.dart';

import '../services/app_state.dart';
import '../services/ftth_api.dart';
import 'central_connect_screen.dart';
import '../core/semantic_colors.dart';

/// ربط لوحة المشروع الوطني (FTTH - Earthlink)
class LinkPanelScreen extends StatefulWidget {
  const LinkPanelScreen({super.key});
  @override
  State<LinkPanelScreen> createState() => _LinkPanelScreenState();
}

class _LinkPanelScreenState extends State<LinkPanelScreen> {
  final _user = TextEditingController();
  final _pass = TextEditingController();
  bool _busy = false, _hide = true;
  String? _err;
  String? _linkedUser;
  bool _checked = false;
  bool _changing = false;

  @override
  void initState() {
    super.initState();
    AppState.i.api.savedUser().then((u) {
      if (mounted) {
        setState(() {
          _linkedUser = u;
          _checked = true;
        });
      }
    });
  }

  Future<void> _refreshNow() async {
    setState(() => _busy = true);
    try {
      await AppState.i.refresh();
    } catch (_) {}
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _unlink() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(Tr.t('فصل الحساب')),
        content: Text(Tr.t('سيُفصل الحساب المربوط ويُحذف من هذا الجهاز. المتابعة؟')),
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
    await AppState.i.logout();
    if (mounted) {
      setState(() {
        _linkedUser = null;
        _changing = false;
      });
    }
  }

  Future<void> _go() async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      final name = _user.text.trim();
      // حساب مختلف: لا تختلط بيانات الحساب السابق بالجديد (تُصفّر لقطة البوابة أولاً).
      if (_linkedUser != null &&
          _linkedUser!.toLowerCase() != name.toLowerCase()) {
        await AppState.i.logout();
      }
      await AppState.i.api.login(name, _pass.text);
      await AppState.i.refresh();
      if (!mounted) return;
      setState(() {
        _linkedUser = _user.text.trim();
        _changing = false;
        _pass.clear();
      });
    } on FtthApiException catch (e) {
      setState(
        () => _err = e.status == 400 || e.status == 401
            ? 'اسم المستخدم أو كلمة المرور غير صحيحة'
            : e.message,
      );
    } catch (_) {
      setState(() => _err = 'ما نجح الاتصال، تحقق من الإنترنت');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (AppState.i.centralMode) return _serverManagedView(context);
    if (!_checked) {
      return Scaffold(
        appBar:
            AppBar(title: Text(Tr.t('ربط المشروع الوطني')), centerTitle: true),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    return ValueListenableBuilder<PortalSessionState>(
      valueListenable: AppState.i.api.sessionState,
      builder: (context, session, _) {
        // انتهت الصلاحية وتعذّر التجديد: النموذج الوحيد يظهر هنا فقط، باسم الحساب جاهزاً.
        if (session == PortalSessionState.needsReauth &&
            _linkedUser != null &&
            !_changing) {
          if (_user.text.isEmpty) _user.text = _linkedUser!;
          return _formView(context, reauth: true);
        }
        if (_linkedUser != null && !_changing) return _linkedView(context, session);
        return _formView(context);
      },
    );
  }

  /// الوضع المركزي: السيرفر يملك جلسة البوابة؛ لا نموذج دخول ولا بيانات اعتماد هنا.
  Widget _serverManagedView(BuildContext context) => Scaffold(
        appBar:
            AppBar(title: Text(Tr.t('حساب البوابة')), centerTitle: true),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const SizedBox(height: 12),
            Icon(Icons.dns_rounded,
                size: 72, color: SemanticColors.of(context).ok),
            const SizedBox(height: 10),
            Text(Tr.t('جلسة البوابة يديرها السيرفر المركزي'),
                textAlign: TextAlign.center,
                style:
                    const TextStyle(fontSize: 20, fontWeight: FontWeight.w900)),
            const SizedBox(height: 12),
            Text(
                Tr.t('الدخول لبوابة FTTH يتم مرة واحدة عند تأسيس المكتب على السيرفر، وتجديد الجلسة تلقائي هناك. هذا الجهاز يعمل باقترانه وصلاحيات حسابه، ولا يحمل بيانات دخول البوابة.'),
                textAlign: TextAlign.center),
            const SizedBox(height: 18),
            OutlinedButton.icon(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => const CentralConnectScreen())),
              icon: const Icon(Icons.dns_outlined),
              label: Text(Tr.t('السيرفر المركزي')),
            ),
          ],
        ),
      );

  static String _sessionText(PortalSessionState s) => switch (s) {
        PortalSessionState.active => 'الجلسة صالحة وتتجدد تلقائياً',
        PortalSessionState.refreshing => 'دا تتجدد الجلسة…',
        PortalSessionState.offline =>
          'انقطاع مؤقت عن البوابة؛ الحساب يبقى مربوطاً ويُعاد الاتصال تلقائياً',
        PortalSessionState.needsReauth =>
          'انتهت صلاحية الجلسة وتعذّر تجديدها: أعد المصادقة',
        _ => 'الجلسة محفوظة على هذا الجهاز',
      };

  Widget _linkedView(BuildContext context, PortalSessionState session) {
    final st = AppState.i;
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar:
          AppBar(title: Text(Tr.t('ربط المشروع الوطني')), centerTitle: true),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const SizedBox(height: 12),
          Icon(Icons.check_circle_rounded,
              size: 72, color: SemanticColors.of(context).ok),
          const SizedBox(height: 10),
          Text(Tr.t('الحساب مربوط'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900)),
          const SizedBox(height: 18),
          Card(
            child: Column(children: [
              ListTile(
                leading: const Icon(Icons.person_outline_rounded),
                title: Text(Tr.t('الحساب')),
                subtitle: Text(_linkedUser ?? ''),
              ),
              ListTile(
                leading: Icon(
                    session == PortalSessionState.offline
                        ? Icons.cloud_off_rounded
                        : Icons.verified_user_outlined,
                    color: session == PortalSessionState.offline
                        ? SemanticColors.of(context).warn
                        : SemanticColors.of(context).ok),
                title: Text(Tr.t('الجلسة')),
                subtitle: Text(Tr.t(_sessionText(session))),
              ),
              ListTile(
                leading: const Icon(Icons.people_outline_rounded),
                title: Text(Tr.t('عدد المشتركين')),
                subtitle: Text('${st.subs.length}'),
              ),
            ]),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _busy ? null : _refreshNow,
            icon: _busy
                ? const SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.sync_rounded),
            label: Text(Tr.t('تحديث البيانات هسه')),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: () => setState(() => _changing = true),
            icon: const Icon(Icons.swap_horiz_rounded),
            label: Text(Tr.t('تغيير الحساب')),
          ),
          const SizedBox(height: 10),
          TextButton.icon(
            onPressed: _unlink,
            icon: Icon(Icons.link_off_rounded, color: cs.error),
            label: Text(Tr.t('فصل الحساب'), style: TextStyle(color: cs.error)),
          ),
        ],
      ),
    );
  }

  Widget _formView(BuildContext context, {bool reauth = false}) => Scaffold(
        appBar:
            AppBar(title: Text(Tr.t('ربط المشروع الوطني')), centerTitle: true),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const Icon(Icons.public, size: 64),
            const SizedBox(height: 8),
            Text(
              Tr.t(reauth
                  ? 'انتهت صلاحية الجلسة وتعذّر تجديدها. أعد إدخال كلمة مرور بوابة FTTH'
                  : 'أدخل حساب الوكيل في لوحة المشروع الوطني'),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            TextField(
              controller: _user,
              decoration: InputDecoration(
                labelText: Tr.t('اسم المستخدم'),
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _pass,
              obscureText: _hide,
              decoration: InputDecoration(
                labelText: Tr.t('كلمة المرور'),
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: Icon(_hide ? Icons.visibility : Icons.visibility_off),
                  onPressed: () => setState(() => _hide = !_hide),
                ),
              ),
            ),
            if (_err != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(_err!, style: TextStyle(color: SemanticColors.of(context).bad)),
              ),
            const SizedBox(height: 20),
            FilledButton(
              onPressed: _busy ? null : _go,
              child: _busy
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(Tr.t('ربط')),
            ),
            const SizedBox(height: 12),
            const Text(
              'تُحفظ البيانات مشفّرة على جهازك بس.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12),
            ),
          ],
        ),
      );
}
