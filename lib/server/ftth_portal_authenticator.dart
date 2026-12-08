import 'dart:async';

import '../services/ftth_api.dart';
import 'agent_identity.dart';

/// الحد الأدنى من جلسة بوابة المشروع الوطني الذي يحتاجه موصّل المصادقة.
///
/// واجهة صغيرة كي تُختبر المصادقة واستخراج الهوية بلا شبكة وبلا تخزين أسرار،
/// ويُستهلك فيها `FtthApi` الحقيقي كما هو دون تغيير آليته.
abstract interface class PortalSessionApi {
  Future<void> login(String username, String password);
  Future<Map<String, dynamic>> currentUser();
}

/// جلسة تخص محاولة دخول واحدة وتُغلق بعدها.
abstract interface class DisposablePortalSession implements PortalSessionApi {
  void dispose();
}

/// تنفيذ على `FtthApi` الحقيقي (نفس آلية الدخول المعتمدة في التطبيق).
class FtthPortalSession implements DisposablePortalSession {
  FtthPortalSession(this._api);

  /// جلسة معزولة لمحاولة واحدة: رمزها لا يراه غيرها ولا تُحفظ بياناتها.
  factory FtthPortalSession.isolated() =>
      FtthPortalSession(FtthApi(persistCredentials: false));

  final FtthApi _api;

  /// العميل الذي تم به الدخول.
  FtthApi get api => _api;

  @override
  Future<void> login(String username, String password) =>
      _api.login(username, password);

  @override
  Future<Map<String, dynamic>> currentUser() => _api.currentUser();

  @override
  void dispose() => _api.close();
}

/// يستخرج هوية الوكيل من استجابة `/api/current-user`.
///
/// **لا يُخترع الحقل:** العقد الكامل غير موثّق في المستودع، والمثبت فقط من كود
/// التطبيق القائم أن `model['self']['id']` هو معرّف الحساب. يُحقن هذا المحلّل
/// بعد توثيق الحقول الحقيقية للاسم، وإلا تُرجع الهوية فارغة بلا اسم ملفّق.
typedef AgentIdentityResolver = AgentIdentity? Function(
    Map<String, dynamic> currentUser);

/// متغير بيئة يسمي فيه **المالك** حقل اسم الوكيل بعد توثيقه من استجابة حقيقية.
const String agentNameFieldVariable = 'MILANO_AGENT_NAME_FIELD';

/// محلّل يقرأ الاسم من مسار منقّط يحدده المالك (مثل `a.b`). null = غير معيّن،
/// فيبقى الدخول مغلقاً. المسار للعرض فقط: هوية الحساب تبقى `self.id`.
AgentIdentityResolver? agentNameFromField(String? path) {
  final value = (path ?? '').trim();
  if (value.isEmpty) return null;
  if (!RegExp(r'^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+){0,5}$').hasMatch(value)) {
    throw const FormatException('مسار حقل اسم الوكيل غير صالح');
  }
  final keys = value.split('.');
  return (model) {
    Object? node = model;
    for (final key in keys) {
      node = node is Map ? node[key] : null;
    }
    // نص فقط: لا يُحوَّل رقم أو كائن إلى «اسم».
    final name = node is String ? node.trim() : '';
    if (name.isEmpty || name.length > 120) return null;
    return AgentIdentity(portalAccountId: '', agentName: name);
  };
}

/// تسليم يخص محاولة واحدة: لا مخزن مشترك يُبحث فيه باسم المستخدم.
class _Handoff implements PortalHandoff {
  _Handoff(this._session, this._accept);

  PortalSessionApi? _session;
  Future<void> Function()? _accept;

  @override
  Future<void> accept() async {
    final run = _accept;
    _accept = null;
    await run?.call();
  }

  @override
  void discard() {
    final session = _session;
    _session = null;
    _accept = null;
    if (session is DisposablePortalSession) session.dispose();
  }
}

/// مصادقة بوابة FTTH لعقد الـAPI المركزي.
///
/// - كلمة المرور تُمرَّر لـ`FtthApi` فقط ولا تُحفظ هنا ولا تظهر في أي رسالة.
/// - عند غياب [AgentIdentityResolver] يفشل الدخول برسالة صريحة بدل عرض اسم
///   مخترع. هذا مانع موثّق لا نجاح مزعوم.
class FtthApiPortalAuthenticator implements HandoffPortalAuthenticator {
  /// [newSession] (المعتمد في الإنتاج) جلسة مستقلة لكل محاولة. [session] جلسة
  /// واحدة مشتركة، فتُنفَّذ المحاولات عليها بالتتابع. [onAccepted] يستلم جلسة
  /// المحاولة المقبولة نفسها، لذلك يتطلب [newSession].
  FtthApiPortalAuthenticator({
    PortalSessionApi? session,
    PortalSessionApi Function()? newSession,
    AgentIdentityResolver? identityResolver,
    Future<void> Function(
            PortalSessionApi verified, String username, String password)?
        onAccepted,
  })  : assert((session == null) != (newSession == null)),
        assert(onAccepted == null || newSession != null),
        _session = session,
        _newSession = newSession,
        _onAccepted = onAccepted,
        _identityResolver = identityResolver;

  final PortalSessionApi? _session;
  final PortalSessionApi Function()? _newSession;
  final Future<void> Function(
      PortalSessionApi verified, String username, String password)? _onAccepted;
  final AgentIdentityResolver? _identityResolver;

  Future<void> _tail = Future.value();

  static const String identityBlockedMessage =
      'تم الدخول إلى البوابة، لكن تعذّر استخراج اسم الوكيل من استجابة الحساب '
      'لأن عقد /api/current-user غير موثّق في المشروع. لم يُستخدم اسم بديل.';

  @override
  Future<AgentIdentity> authenticate({
    required String username,
    required String password,
  }) async {
    final held =
        await authenticateHeld(username: username, password: password);
    held.handoff.discard();
    return held.identity;
  }

  @override
  Future<({AgentIdentity identity, PortalHandoff handoff})> authenticateHeld({
    required String username,
    required String password,
  }) async {
    final factory = _newSession;
    if (factory != null) {
      final session = factory();
      final accepted = _onAccepted;
      final handoff = _Handoff(
        session,
        accepted == null
            ? null
            : () => accepted(session, username.trim(), password),
      );
      try {
        return (
          identity: await _identify(session, username, password),
          handoff: handoff,
        );
      } catch (_) {
        handoff.discard();
        rethrow;
      }
    }
    // الدخول وقراءة الهوية خطوتان على نفس الرمز: لا يتداخل معهما دخول آخر.
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    await previous;
    try {
      return (
        identity: await _identify(_session!, username, password),
        handoff: _Handoff(null, null),
      );
    } finally {
      done.complete();
    }
  }

  Future<AgentIdentity> _identify(
      PortalSessionApi session, String username, String password) async {
    try {
      await session.login(username.trim(), password);
    } on FtthApiException catch (error) {
      throw PortalAuthException(_loginMessage(error), retryable: error.status == null);
    } catch (_) {
      throw const PortalAuthException(
        'تعذّر الاتصال ببوابة المشروع الوطني. تحقق من الإنترنت وحاول مجدداً.',
        retryable: true,
      );
    }

    final Map<String, dynamic> model;
    try {
      model = await session.currentUser();
    } on FtthApiException catch (error) {
      throw PortalAuthException(_loginMessage(error));
    } catch (_) {
      throw const PortalAuthException(
        'تعذّر جلب بيانات حساب الوكيل من البوابة.',
        retryable: true,
      );
    }

    final self = model['self'];
    final portalAccountId =
        self is Map ? '${self['id'] ?? ''}'.trim() : '';
    final resolved = _identityResolver?.call(model);
    final agentName = resolved?.agentName.trim() ?? '';
    if (portalAccountId.isEmpty || agentName.isEmpty) {
      throw const PortalAuthException(identityBlockedMessage);
    }
    return AgentIdentity(
      portalAccountId: portalAccountId,
      agentName: agentName,
      officeName: resolved?.officeName,
      partnerId: resolved?.partnerId ?? portalAccountId,
    );
  }

  static String _loginMessage(FtthApiException error) {
    if (error.status == 401 || error.status == 403) {
      return 'اسم المستخدم أو كلمة المرور غير صحيحة.';
    }
    if (error.status == 429) {
      return 'محاولات كثيرة على البوابة. انتظر قليلاً ثم أعد المحاولة.';
    }
    return 'تعذّر الاتصال ببوابة المشروع الوطني (${error.status ?? 'شبكة'}).';
  }
}
