/// هوية الوكيل كما توفّرها بوابة المشروع الوطني، وعقد مصادقتها.
library;

/// بيانات حساب الوكيل الموثوقة. الاسم يُؤخذ من البوابة كما هو ولا يُستبدل
/// باسم ثابت في الكود.
class AgentIdentity {
  const AgentIdentity({
    required this.portalAccountId,
    required this.agentName,
    this.officeName,
    this.partnerId,
  });

  /// معرّف الحساب في البوابة (لا يُستخدم كاسم عرض).
  final String portalAccountId;

  /// الاسم الحقيقي للوكيل/المكتب كما تعيده البوابة.
  final String agentName;

  /// اسم المكتب إن وفرته البوابة منفصلاً.
  final String? officeName;

  /// معرّف الشريك في البوابة إن وُجد.
  final String? partnerId;

  bool get isUsable => portalAccountId.trim().isNotEmpty && agentName.trim().isNotEmpty;

  Map<String, Object?> toJson() => {
        'portalAccountId': portalAccountId,
        'agentName': agentName,
        if (officeName != null && officeName!.trim().isNotEmpty) 'officeName': officeName,
        if (partnerId != null && partnerId!.trim().isNotEmpty) 'partnerId': partnerId,
      };

  static AgentIdentity? fromJson(Map<String, Object?>? json) {
    if (json == null) return null;
    final id = '${json['portalAccountId'] ?? ''}'.trim();
    final name = '${json['agentName'] ?? ''}'.trim();
    if (id.isEmpty || name.isEmpty) return null;
    final office = '${json['officeName'] ?? ''}'.trim();
    final partner = '${json['partnerId'] ?? ''}'.trim();
    return AgentIdentity(
      portalAccountId: id,
      agentName: name,
      officeName: office.isEmpty ? null : office,
      partnerId: partner.isEmpty ? null : partner,
    );
  }
}

/// فشل مصادقة البوابة برسالة عربية آمنة للعرض (بلا تفاصيل شبكة داخلية).
class PortalAuthException implements Exception {
  const PortalAuthException(this.message, {this.retryable = false});

  final String message;
  final bool retryable;

  @override
  String toString() => 'PortalAuthException($message)';
}

/// عقد المصادقة مع بوابة المشروع الوطني FTTH.
///
/// التنفيذ الحقيقي يغلّف `FtthApi` (نفس آلية الدخول الرسمية المعتمدة)،
/// والاختبارات تستخدم تنفيذاً وهمياً. العقد لا يمرر كلمة المرور لأي تخزين:
/// الخادم يستدعي [authenticate] ثم يتخلص منها.
/// الجلسة التي تحقق منها دخول واحد، محجوزة له وحده حتى يقرر السيرفر.
abstract interface class PortalHandoff {
  /// بعد قبول الوكيل: تنتقل الجلسة نفسها إلى العميل الدائم (للمزامنة).
  Future<void> accept();

  /// تُتلف الجلسة. تُستدعى دائماً، بعد القبول أو الرفض.
  void discard();
}

abstract interface class PortalAuthenticator {
  Future<AgentIdentity> authenticate({
    required String username,
    required String password,
  });
}

/// مصادِق يسلّم جلسته المتحقَّقة لمن يقبل الهوية، فلا يلزم دخول ثانٍ.
abstract interface class HandoffPortalAuthenticator
    implements PortalAuthenticator {
  Future<({AgentIdentity identity, PortalHandoff handoff})> authenticateHeld({
    required String username,
    required String password,
  });
}
