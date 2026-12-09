import 'package:flutter/material.dart';
import '../core/i18n.dart';

import '../services/app_state.dart';
import '../services/ftth_api.dart';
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
      await AppState.i.api.login(_user.text.trim(), _pass.text);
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
    if (!_checked) {
      return Scaffold(
        appBar:
            AppBar(title: Text(Tr.t('ربط المشروع الوطني')), centerTitle: true),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    if (_linkedUser != null && !_changing) return _linkedView(context);
    return _formView(context);
  }

  Widget _linkedView(BuildContext context) {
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

  Widget _formView(BuildContext context) => Scaffold(
        appBar:
            AppBar(title: Text(Tr.t('ربط المشروع الوطني')), centerTitle: true),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const Icon(Icons.public, size: 64),
            const SizedBox(height: 8),
            const Text(
              'أدخل حساب الوكيل في لوحة المشروع الوطني',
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
