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

/// تنفيذ على `FtthApi` الحقيقي (نفس آلية الدخول المعتمدة في التطبيق).
class FtthPortalSession implements PortalSessionApi {
  FtthPortalSession(this._api);

  final FtthApi _api;

  @override
  Future<void> login(String username, String password) =>
      _api.login(username, password);

  @override
  Future<Map<String, dynamic>> currentUser() => _api.currentUser();
}

/// يستخرج هوية الوكيل من استجابة `/api/current-user`.
///
/// **لا يُخترع الحقل:** العقد الكامل غير موثّق في المستودع، والمثبت فقط من كود
/// التطبيق القائم أن `model['self']['id']` هو معرّف الحساب. يُحقن هذا المحلّل
/// بعد توثيق الحقول الحقيقية للاسم، وإلا تُرجع الهوية فارغة بلا اسم ملفّق.
typedef AgentIdentityResolver = AgentIdentity? Function(
    Map<String, dynamic> currentUser);

/// مصادقة بوابة FTTH لعقد الـAPI المركزي.
///
/// - كلمة المرور تُمرَّر لـ`FtthApi` فقط ولا تُحفظ هنا ولا تظهر في أي رسالة.
/// - عند غياب [AgentIdentityResolver] يفشل الدخول برسالة صريحة بدل عرض اسم
///   مخترع. هذا مانع موثّق لا نجاح مزعوم.
class FtthApiPortalAuthenticator implements PortalAuthenticator {
  FtthApiPortalAuthenticator({
    required PortalSessionApi session,
    AgentIdentityResolver? identityResolver,
  })  : _session = session,
        _identityResolver = identityResolver;

  final PortalSessionApi _session;
  final AgentIdentityResolver? _identityResolver;

  static const String identityBlockedMessage =
      'تم الدخول إلى البوابة، لكن تعذّر استخراج اسم الوكيل من استجابة الحساب '
      'لأن عقد /api/current-user غير موثّق في المشروع. لم يُستخدم اسم بديل.';

  @override
  Future<AgentIdentity> authenticate({
    required String username,
    required String password,
  }) async {
    try {
      await _session.login(username.trim(), password);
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
      model = await _session.currentUser();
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
