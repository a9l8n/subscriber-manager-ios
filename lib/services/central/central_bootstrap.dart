import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'package:shared_preferences/shared_preferences.dart';

import '../../data/crypto/key_manager.dart';
import '../app_state.dart';
import 'central_api_client.dart';
import 'central_app_ops.dart';
import 'central_read_cache.dart';
import 'central_repositories.dart';
import 'central_session.dart';
import 'secure_session_store.dart';

/// إعداد الاتصال المحفوظ على الجهاز: عناوين السيرفر (LAN ثم Tailscale) فقط.
/// لا أسرار هنا؛ الرمز وسر الجهاز في التخزين المحمي.
class CentralBootstrap {
  CentralBootstrap._({SecureCentralSessionStore? store})
      : _store = store ?? const SecureCentralSessionStore();

  static final CentralBootstrap instance = CentralBootstrap._();

  /// للاختبارات: مخزن بديل.
  CentralBootstrap.forTest(SecureCentralSessionStore store) : _store = store;

  static const String configKey = 'milanoCentralConfigV1';

  final SecureCentralSessionStore _store;
  CentralRepositories? repos;

  Future<List<Uri>> savedUrls() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final value = jsonDecode(prefs.getString(configKey) ?? 'null');
      if (value is Map && value['urls'] is List) {
        return [
          for (final url in value['urls'] as List)
            if (Uri.tryParse('$url') case final Uri uri when uri.hasAuthority)
              uri
        ];
      }
    } catch (_) {}
    return const [];
  }

  bool get configured => repos != null;

  CentralReadCache? _cache;

  /// مخبأ القراءة المشفّر: مفتاحه في التخزين المحمي ومجلده في بيانات التطبيق.
  Future<CentralReadCache?> _readCache() async {
    if (_cache != null) return _cache;
    try {
      final dir = await getApplicationSupportDirectory();
      return _cache = CentralReadCache(
        directory: Directory('${dir.path}${Platform.pathSeparator}central_cache'),
        keys: const SecureStorageKeyManager(keyName: 'milano_central_read_cache'),
      );
    } catch (_) {
      return null; // بلا مخبأ: عند الانقطاع لا عرض، ولا كتابة أيضاً.
    }
  }

  Future<CentralRepositories> _build(List<Uri> urls) async {
    final client = CentralApiClient(
        config: CentralApiConfig(urls), tokens: _store);
    return CentralRepositories(
        client: client, store: _store, cache: await _readCache());
  }

  /// يحفظ العناوين بعد التحقق من سلامتها (HTTPS أو شبكة خاصة).
  Future<void> saveUrls(List<Uri> urls) async {
    CentralApiConfig(urls); // يرفض غير الآمن
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        configKey, jsonEncode({'urls': [for (final u in urls) '$u']}));
  }

  /// اقتران جهاز شريك برمز لمرة واحدة، أو دخول الوكيل لأول جهاز.
  Future<CentralSessionInfo> connect(
    List<Uri> urls, {
    String? pairingCode,
    String? username,
    String? password,
    required String deviceName,
    String platform = 'unknown',
  }) async {
    final built = await _build(urls);
    final session = CentralSessionService(
        client: built.client, store: _store);
    final info = pairingCode != null
        ? await session.pair(
            code: pairingCode, deviceName: deviceName, platform: platform)
        : await session.login(
            username: username ?? '',
            password: password ?? '',
            deviceName: deviceName,
            platform: platform);
    await saveUrls(urls);
    repos = built;
    return info;
  }

  /// عند بدء التطبيق: إن وُجد إعداد وجلسة يُربط `AppState` بالسيرفر.
  /// انقطاع السيرفر لا يعيد التطبيق للوضع المحلي: يبدأ فارغاً بحالة خطأ ويحدّث
  /// نفسه عند عودة السيرفر (لا قاعدة تشغيل على الجهاز).
  Future<bool> tryAttach(AppState app) async {
    await AppState.loadAdoption();
    final urls = await savedUrls();
    // معتمد سابقاً بلا اقتران حالي: يبقى مختوماً (لا رجوع للمحلي) حتى إعادة الاقتران.
    if (urls.isEmpty) {
      if (!AppState.centralAdopted) return false;
      await app.loadLocal(); // مختوم: حالة فارغة بقراءة فقط
      return true;
    }
    final built = await _build(urls);
    repos = built;
    final prefs = await AppState.loadDevicePrefs();
    await app.attachCentral(CentralAppOps(built),
        devicePrefs: prefs, tolerateOffline: true);
    return true;
  }

  /// عمليات التطبيق على الاتصال الحالي.
  CentralAppOps get ops => CentralAppOps(repos!);

  Future<void> disconnect() async {
    final current = repos;
    try {
      await current?.session.logout();
    } catch (_) {}
    // يُحذف الاقتران فقط؛ علامة الاعتماد تبقى فلا عودة للعمل المحلي.
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(configKey);
    try {
      await (current?.cache ?? _cache)?.clear();
    } catch (_) {}
    repos = null;
  }
}
