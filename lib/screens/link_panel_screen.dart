import 'package:flutter/material.dart';

import '../services/app_state.dart';
import '../services/ftth_api.dart';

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

  Future<void> _go() async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      await AppState.i.api.login(_user.text.trim(), _pass.text);
      await AppState.i.refresh();
      if (!mounted) return;
      Navigator.of(context).pop();
    } on FtthApiException catch (e) {
      setState(
        () => _err = e.status == 400 || e.status == 401
            ? 'اسم المستخدم أو كلمة المرور غير صحيحة'
            : e.message,
      );
    } catch (_) {
      setState(() => _err = 'تعذر الاتصال، تحقق من الإنترنت');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar:
            AppBar(title: const Text('ربط المشروع الوطني'), centerTitle: true),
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
              decoration: const InputDecoration(
                labelText: 'اسم المستخدم',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _pass,
              obscureText: _hide,
              decoration: InputDecoration(
                labelText: 'كلمة المرور',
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
                child: Text(_err!, style: const TextStyle(color: Colors.red)),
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
                  : const Text('ربط'),
            ),
            const SizedBox(height: 12),
            const Text(
              'تُحفظ البيانات مشفّرة على جهازك فقط.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12),
            ),
          ],
        ),
      );
}
