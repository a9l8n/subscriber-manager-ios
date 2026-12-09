import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';

import '../../data/crypto/key_contract.dart';
import 'central_api_client.dart';

/// قراءة من السيرفر أو من المخبأ. [fromCache] يجب أن يظهر للمستخدم مع
/// [fetchedAt]: ما في المخبأ قديم ولا تُبنى عليه كتابة.
class CentralRead {
  const CentralRead(this.data,
      {required this.fetchedAt, required this.fromCache});

  final Map<String, dynamic> data;
  final DateTime fetchedAt;
  final bool fromCache;
}

/// مخبأ قراءة مشفّر (AES-256-GCM) لآخر ما قرأه هذا الجهاز من السيرفر.
///
/// - للقراءة فقط: لا طابور كتابة، ولا قاعدة تشغيلية على الجهاز.
/// - لا يُقرأ منه إلا عند تعذّر الوصول؛ رد السيرفر (حتى بخطأ) هو المرجع، وفشل
///   هوية السيرفر لا يُغطّى بمخبأ.
/// - سحب الجلسة أو الصلاحية يمسحه، وكذلك الدخول والخروج.
/// - المفتاح في التخزين المحمي للجهاز، ولا يوجد أي محتوى نصي على القرص.
class CentralReadCache {
  CentralReadCache({
    required this.directory,
    required this.keys,
    this.maxAge = const Duration(days: 7),
    this.maxEntries = 300,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final Directory directory;
  final KeyManager keys;
  final Duration maxAge;
  final int maxEntries;
  final DateTime Function() _now;

  /// قراءات العرض فقط. الجلسات والأجهزة والنسخ الاحتياطية لا تُخبأ.
  static const List<String> cacheablePrefixes = [
    '/api/v1/subscribers',
    '/api/v1/state/snapshot',
    '/api/v1/finance/',
    '/api/v1/inventory/',
  ];

  static const String _suffix = '.cache';

  final AesGcm _cipher = AesGcm.with256bits();
  int _generation = 0;

  static bool isCacheable(String path) =>
      cacheablePrefixes.any(path.startsWith);

  /// يقرأ من السيرفر ويحدّث المخبأ، أو يعيد المخبأ عند تعذّر الوصول فقط.
  Future<CentralRead> get(CentralApiClient client, String path,
      {Map<String, String>? query}) async {
    final cacheable = isCacheable(path);
    final id = _identity(path, query);
    final generation = _generation;
    try {
      final data = await client.get(path, query: query);
      final at = _now().toUtc();
      // مسح حدث أثناء الطلب (خروج/سحب) يمنع كتابة رد الجلسة السابقة.
      if (cacheable && generation == _generation) {
        try {
          await _write(id, data, at);
        } on FileSystemException {
          // المخبأ تحسين: تعذّر حفظه لا يُفشل قراءة ناجحة.
        }
      }
      return CentralRead(data, fetchedAt: at, fromCache: false);
    } on CentralApiException catch (error) {
      if (error.status == 401 || error.status == 403) await clear();
      rethrow;
    } on CentralApiUnreachable {
      final cached = cacheable ? await _read(id) : null;
      if (cached == null) rethrow;
      return cached;
    }
  }

  /// يمسح كل المحتوى. يُستدعى عند الدخول والخروج وسحب الجلسة.
  Future<void> clear() async {
    _generation++;
    if (!await directory.exists()) return;
    await for (final entry in directory.list()) {
      if (entry is File && entry.path.contains(_suffix)) {
        await entry.delete();
      }
    }
  }

  static String _identity(String path, Map<String, String>? query) {
    final ordered = (query ?? const {}).entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    return jsonEncode([
      path,
      for (final e in ordered) [e.key, e.value]
    ]);
  }

  Future<File> _file(String id) async {
    final digest = await Sha256().hash(utf8.encode(id));
    final name = digest.bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    return File('${directory.path}${Platform.pathSeparator}$name$_suffix');
  }

  Future<SecretKey> _key() async {
    var bytes = await keys.readKey();
    if (bytes == null || bytes.length != 32) {
      bytes = await (await _cipher.newSecretKey()).extractBytes();
      await keys.writeKey(bytes);
    }
    return SecretKey(bytes);
  }

  Future<void> _write(String id, Map<String, dynamic> data, DateTime at) async {
    await directory.create(recursive: true);
    // معرّف الطلب ضمن البيانات المصدّقة: لا يُقرأ ملف طلب مكان طلب آخر.
    final box = await _cipher.encrypt(
      utf8.encode(jsonEncode({'at': at.toIso8601String(), 'data': data})),
      secretKey: await _key(),
      aad: utf8.encode(id),
    );
    final file = await _file(id);
    final temp = File('${file.path}.writing');
    await temp.writeAsBytes(box.concatenation(), flush: true);
    await temp.rename(file.path);
    await _prune();
  }

  Future<CentralRead?> _read(String id) async {
    final file = await _file(id);
    if (!await file.exists()) return null;
    try {
      final box = SecretBox.fromConcatenation(await file.readAsBytes(),
          nonceLength: _cipher.nonceLength,
          macLength: _cipher.macAlgorithm.macLength);
      final clear = await _cipher.decrypt(box,
          secretKey: await _key(), aad: utf8.encode(id));
      final json = jsonDecode(utf8.decode(clear)) as Map;
      final at = DateTime.parse('${json['at']}');
      if (_now().toUtc().difference(at) > maxAge) {
        await file.delete();
        return null;
      }
      return CentralRead(Map<String, dynamic>.from(json['data'] as Map),
          fetchedAt: at, fromCache: true);
    } catch (_) {
      // تالف أو معبوث به أو بمفتاح آخر: يُحذف ولا يُعرض.
      try {
        await file.delete();
      } on FileSystemException {
        // يبقى غير مقروء.
      }
      return null;
    }
  }

  Future<void> _prune() async {
    final files = <({File file, DateTime at})>[];
    await for (final entry in directory.list()) {
      if (entry is File && entry.path.endsWith(_suffix)) {
        files.add((file: entry, at: await entry.lastModified()));
      }
    }
    if (files.length <= maxEntries) return;
    files.sort((a, b) => a.at.compareTo(b.at));
    for (final old in files.take(files.length - maxEntries)) {
      await old.file.delete();
    }
  }
}
