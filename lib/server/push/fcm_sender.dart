import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:googleapis_auth/auth_io.dart';
import 'package:http/http.dart' as http;

import 'push_service.dart';

/// مرسل FCM HTTP v1 على السيرفر فقط. اعتماد الخدمة لا يغادر السيرفر ولا يُسجَّل.
///
/// الحمولة: عنوان الفئة الثابت ومعرّف داخلي فقط (`PushMessage.data`).
/// **غير مؤهّل** مع مشروع Firebase حقيقي ولا مع APNs.
class FcmSender implements PushSender {
  FcmSender({
    required this.projectId,
    required Future<http.Client> Function() authorize,
    this.timeout = const Duration(seconds: 20),
  }) : _authorize = authorize;

  static const String scope =
      'https://www.googleapis.com/auth/firebase.messaging';

  final String projectId;
  final Duration timeout;
  final Future<http.Client> Function() _authorize;
  http.Client? _client;

  /// من ملف حساب الخدمة. يرمي [FormatException] إن لم يكن صالحاً.
  factory FcmSender.fromServiceAccountJson(String source) {
    final json = jsonDecode(source);
    if (json is! Map ||
        json['type'] != 'service_account' ||
        '${json['project_id'] ?? ''}'.isEmpty) {
      throw const FormatException('ملف حساب خدمة Firebase غير صالح');
    }
    final credentials = ServiceAccountCredentials.fromJson(json);
    return FcmSender(
      projectId: '${json['project_id']}',
      authorize: () => clientViaServiceAccount(credentials, [scope]),
    );
  }

  /// null إن لم يُعيَّن `MILANO_FIREBASE_SERVICE_ACCOUNT` (مسار الملف).
  static Future<FcmSender?> fromEnvironment(
      Map<String, String> environment) async {
    final path =
        (environment['MILANO_FIREBASE_SERVICE_ACCOUNT'] ?? '').trim();
    if (path.isEmpty) return null;
    return FcmSender.fromServiceAccountJson(await File(path).readAsString());
  }

  @override
  Future<PushResult> send(PushMessage message) async {
    try {
      final client = _client ??= await _authorize().timeout(timeout);
      final response = await client
          .post(
            Uri.https(
                'fcm.googleapis.com', '/v1/projects/$projectId/messages:send'),
            headers: {'Content-Type': 'application/json; charset=utf-8'},
            body: utf8.encode(jsonEncode({
              'message': {
                'token': message.token,
                'notification': {'title': message.category.title},
                'data': message.data,
              }
            })),
          )
          .timeout(timeout);
      if (response.statusCode == 200) return PushResult.sent;
      if (response.statusCode == 401) _reset();
      return _deadToken(response.body)
          ? PushResult.invalidToken
          : PushResult.retry;
    } catch (_) {
      // لا يُسجَّل نص الخطأ: قد يحمل الرمز أو الاعتماد.
      _reset();
      return PushResult.retry;
    }
  }

  void _reset() {
    _client?.close();
    _client = null;
  }

  /// فقط ما يعني أن الرمز نفسه مات؛ خطأ إعداد أو حمولة لا يحذف رموز الأجهزة.
  static bool _deadToken(String body) {
    try {
      final error = (jsonDecode(body) as Map)['error'] as Map;
      final details = error['details'];
      if (details is! List) return false;
      return details.whereType<Map>().any((d) =>
          d['errorCode'] == 'UNREGISTERED' ||
          d['errorCode'] == 'SENDER_ID_MISMATCH');
    } catch (_) {
      return false;
    }
  }
}
