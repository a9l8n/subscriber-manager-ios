import 'dart:convert';

import 'package:http/http.dart' as http;

typedef DriveSnapshot = ({String id, String name, DateTime time, int size});

/// Append-only Google Drive backup transport.
class DriveBackupStore {
  DriveBackupStore(this._client, this._token);

  static const folderName = 'MILANO Smart Control Backups';
  static const prefix = 'milano-backup-';
  final http.Client _client;
  final String _token;

  Map<String, String> get _headers => {'Authorization': 'Bearer $_token'};
  static Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.https('www.googleapis.com', path, query);

  http.Response _checked(http.Response r) {
    if (r.statusCode < 200 || r.statusCode >= 300) {
      throw FormatException('تعذّر الوصول إلى Google Drive (${r.statusCode})');
    }
    return r;
  }

  Future<List<Map<String, dynamic>>> _list(String query, String space,
      {bool optionalLegacy = false}) async {
    final output = <Map<String, dynamic>>[];
    String? next;
    final seenPages = <String>{};
    do {
      final response = await _client
          .get(
              _uri('/drive/v3/files', {
                'q': query,
                'spaces': space,
                'pageSize': '100',
                'orderBy': 'createdTime desc',
                'fields': 'nextPageToken,files(id,name,createdTime,size)',
                if (next != null) 'pageToken': next,
              }),
              headers: _headers)
          .timeout(const Duration(seconds: 30));
      if (optionalLegacy && [401, 403, 404].contains(response.statusCode))
        break;
      final body = jsonDecode(_checked(response).body) as Map;
      for (final row in (body['files'] as List? ?? const []).whereType<Map>()) {
        output.add(Map<String, dynamic>.from(row));
      }
      next = body['nextPageToken'] as String?;
    } while (next != null && seenPages.add(next));
    return output;
  }

  Future<String?> folder({bool create = false}) async {
    final files = await _list(
      "name = '$folderName' and mimeType = 'application/vnd.google-apps.folder'"
          " and 'root' in parents and trashed = false",
      'drive',
    );
    if (files.isNotEmpty) return files.last['id'] as String;
    if (!create) return null;
    final response = _checked(await _client
        .post(
          _uri('/drive/v3/files', {'fields': 'id'}),
          headers: {..._headers, 'Content-Type': 'application/json'},
          body: jsonEncode({
            'name': folderName,
            'mimeType': 'application/vnd.google-apps.folder'
          }),
        )
        .timeout(const Duration(seconds: 30)));
    return (jsonDecode(response.body) as Map)['id'] as String;
  }

  Future<void> upload(String envelope,
      {required String version, required DateTime now}) async {
    final stamp = now.toUtc().toIso8601String().replaceAll(':', '-');
    final id = await uploadFile('$prefix$stamp-v$version.json', envelope);
    if (await download(id) != envelope) {
      throw const FormatException('النسخة المرفوعة لا تطابق المحتوى الأصلي');
    }
  }

  /// يضيف ملفاً جديداً داخل مجلد النسخ ويتحقق من حجمه؛ لا يستبدل شيئاً.
  Future<String> uploadFile(String name, String envelope) async {
    final parent = await folder(create: true);
    final boundary = 'milano_${DateTime.now().microsecondsSinceEpoch}';
    final metadata = jsonEncode({
      'name': name,
      'mimeType': 'application/json',
      'parents': [parent],
    });
    final body = utf8.encode(
        '--$boundary\r\nContent-Type: application/json; charset=UTF-8'
        '\r\n\r\n$metadata\r\n--$boundary\r\nContent-Type: application/json; charset=UTF-8'
        '\r\n\r\n$envelope\r\n--$boundary--\r\n');
    final response = _checked(await _client
        .post(
          _uri('/upload/drive/v3/files',
              {'uploadType': 'multipart', 'fields': 'id,size'}),
          headers: {
            ..._headers,
            'Content-Type': 'multipart/related; boundary=$boundary'
          },
          body: body,
        )
        .timeout(const Duration(seconds: 60)));
    final file = jsonDecode(response.body) as Map;
    final id = file['id'];
    if (id is! String ||
        id.isEmpty ||
        int.tryParse(file['size'].toString()) != utf8.encode(envelope).length) {
      throw const FormatException('حجم النسخة المرفوعة لا يطابق المصدر');
    }
    return id;
  }

  /// معرّف ملف بهذا الاسم داخل مجلد النسخ، أو null.
  Future<String?> findByName(String name) async {
    final parent = await folder();
    if (parent == null) return null;
    final files = await _list(
        "name = '$name' and '$parent' in parents and trashed = false", 'drive');
    return files.isEmpty ? null : files.first['id'] as String?;
  }

  Future<List<DriveSnapshot>> snapshots() async {
    const query = "trashed = false and (name contains '$prefix' "
        "or name = 'wakeel-app-backup.json' or name contains 'wakeel-snap-')";
    final rows = [
      ...await _list(query, 'drive'),
      ...await _list(query, 'appDataFolder', optionalLegacy: true),
    ];
    final files = <DriveSnapshot>[
      for (final row in rows)
        if (row['id'] is String && row['name'] is String)
          (
            id: row['id'] as String,
            name: row['name'] as String,
            time: DateTime.tryParse(row['createdTime'].toString()) ??
                DateTime.utc(1970),
            size: int.tryParse(row['size'].toString()) ?? 0
          ),
    ];
    files.sort((a, b) => b.time.compareTo(a.time));
    return files;
  }

  Future<String> download(String id) async {
    final response = _checked(await _client
        .get(
          _uri('/drive/v3/files/$id', {'alt': 'media'}),
          headers: _headers,
        )
        .timeout(const Duration(seconds: 60)));
    return utf8.decode(response.bodyBytes);
  }
}
