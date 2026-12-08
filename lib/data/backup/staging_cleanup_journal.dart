import 'dart:convert';
import 'dart:io';

import '../db/async_mutex.dart';
import 'storage_operations.dart';

/// سجل التنظيف المعلّق غير صالح أو غير قابل للقراءة: لا يُحذف شيء (فشل مغلق).
class StagingCleanupJournalException implements Exception {
  final String message;
  const StagingCleanupJournalException(this.message);
  @override
  String toString() => 'StagingCleanupJournalException($message)';
}

/// مدخل تنظيف معلّق: مسار ونوع وجذر وتاريخ فقط.
///
/// لا يُخزَّن أي محتوى ملف أو مفتاح أو عبارة تشفير أو حمولة نسخة — المسارات
/// ليست أسراراً، والسجل لا يصلح لتسريب بيانات القاعدة.
class StagingCleanupEntry {
  const StagingCleanupEntry({
    required this.path,
    required this.kind,
    required this.root,
    required this.recordedAt,
  });

  final String path;
  final String kind;
  final String root;
  final String recordedAt;

  Map<String, Object?> toJson() =>
      {'path': path, 'kind': kind, 'root': root, 'recordedAt': recordedAt};

  static StagingCleanupEntry? fromJson(Object? value) {
    if (value is! Map) return null;
    final path = value['path'];
    final kind = value['kind'];
    final root = value['root'];
    final at = value['recordedAt'];
    if (path is! String ||
        path.isEmpty ||
        kind is! String ||
        kind.isEmpty ||
        root is! String ||
        root.isEmpty ||
        at is! String) {
      return null;
    }
    return StagingCleanupEntry(
        path: path, kind: kind, root: root, recordedAt: at);
  }

  bool sameAs(StagingCleanupEntry other) =>
      path == other.path && kind == other.kind;
}

class StagingCleanupReport {
  const StagingCleanupReport({
    required this.deleted,
    required this.remaining,
    required this.refused,
  });
  final List<String> deleted;
  final List<StagingCleanupEntry> remaining;
  final List<String> refused;
  bool get pending => remaining.isNotEmpty;
}

/// سجل دوام لبقايا staging التي فشل حذفها، مع استعادة آمنة قابلة للتكرار.
///
/// - الكتابة ذرّية ومُفرَّغة إلى القرص (flush ثم rename).
/// - الاستعادة لا تحذف إلا مسارات مسموحة صراحةً من نوعها، وترفض دائماً
///   القاعدة النشطة ونسخة التراجع (`before-restore`) وjournal الاستعادة
///   والمرشّح وملف القفل والنية والسجل نفسه.
/// - المدخلات المرفوضة تبقى في السجل للمراجعة اليدوية، ولا تُحذف بصمت.
/// - تكرار الاستعادة آمن: الملف المحذوف/المفقود يُسقط من السجل بلا حذف ثانٍ.
class StagingCleanupJournal {
  StagingCleanupJournal({required this.path, required this.storage});

  final String path;
  final StorageOperations storage;

  static const int version = 1;
  static const int maxEntries = 64;

  static final Map<String, AsyncMutex> _localLocks = {};

  /// يمنع فقدان تحديث متزامن: قفل داخل العزل + قفل ملف نظامي (بين العزل
  /// والعمليات) حول القراءة-التعديل-الكتابة وحدها.
  Future<T> _withUpdateLock<T>(Future<T> Function() action) {
    final key = canonical(path);
    final local = _localLocks.putIfAbsent(key, AsyncMutex.new);
    return local.run(() async {
      final raf = await File('$path.lock').open(mode: FileMode.append);
      final watch = Stopwatch()..start();
      try {
        while (true) {
          try {
            await raf.lock(FileLock.exclusive);
            break;
          } on FileSystemException {
            if (watch.elapsed >= const Duration(seconds: 10)) {
              throw const StagingCleanupJournalException(
                  'تعذّر قفل السجل خلال المهلة');
            }
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
        }
        return await action();
      } finally {
        try {
          await raf.unlock();
        } catch (_) {}
        await raf.close();
      }
    });
  }

  /// مسار قانوني للمقارنة: مطلق، مُطَّبع، وبأحرف صغيرة على Windows.
  static String canonical(String value) {
    String out;
    try {
      out = File(value).resolveSymbolicLinksSync();
    } catch (_) {
      out = File(value).absolute.uri.normalizePath().toFilePath();
    }
    return Platform.isWindows ? out.toLowerCase() : out;
  }

  Future<List<StagingCleanupEntry>> pending() async {
    if (!await storage.exists(path)) return const [];
    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(await storage.readBytes(path)));
    } catch (_) {
      throw const StagingCleanupJournalException('السجل تالف: تعذّرت قراءته');
    }
    if (decoded is! Map ||
        decoded['version'] != version ||
        decoded['entries'] is! List ||
        (decoded['entries'] as List).length > maxEntries) {
      throw const StagingCleanupJournalException('السجل تالف أو بإصدار غير مدعوم');
    }
    final entries = <StagingCleanupEntry>[];
    for (final item in decoded['entries'] as List) {
      final entry = StagingCleanupEntry.fromJson(item);
      if (entry == null) {
        throw const StagingCleanupJournalException('مدخل سجل غير صالح');
      }
      entries.add(entry);
    }
    return entries;
  }

  Future<void> record(StagingCleanupEntry entry) => _withUpdateLock(() async {
        final entries = [...await pending()];
        if (entries.any((e) => e.sameAs(entry))) return;
        if (entries.length >= maxEntries) {
          // لا يُحذف قديم بصمت: الحد يمنع نمواً بلا نهاية، والمستدعي يحافظ
          // على الخطأ الأصلي ولا يدّعي نجاح التنظيف.
          throw const StagingCleanupJournalException('السجل ممتلئ');
        }
        entries.add(entry);
        await _write(entries);
      });

  Future<void> _write(List<StagingCleanupEntry> entries) async {
    final temp = '$path.writing';
    final bytes = utf8.encode(jsonEncode({
      'version': version,
      'entries': [for (final entry in entries) entry.toJson()],
    }));
    await storage.writeBytes(temp, bytes, flush: true);
    await storage.rename(temp, path);
  }

  Future<void> _rewrite(List<StagingCleanupEntry> entries) async {
    if (entries.isEmpty) {
      try {
        await storage.delete(path);
      } catch (_) {
        // يبقى سجل فارغ؛ الاستعادة التالية تقرأه وتنتهي بلا حذف.
      }
      return;
    }
    await _write(entries);
  }

  /// ينفّذ التنظيف المعلّق. على المستدعي أن يمسك القفل الحصري المناسب قبلها.
  Future<StagingCleanupReport> recover({
    required String protectedPath,
    required bool Function(StagingCleanupEntry entry) isAllowed,
  }) =>
      _withUpdateLock(() async {
        final entries = await pending();
        final guarded = canonical(protectedPath);
        const guardedPrefixes = [
          '.before-restore-',
          '.restore-candidate-',
          '.mismatched-',
        ];
        const guardedExact = [
          '.restore-journal.json',
          '.restore.lock',
          '.restore.intent',
          '.staging-cleanup.json',
          '.staging-cleanup.json.writing',
          '.staging-cleanup.json.lock',
        ];

        bool isGuarded(String value) {
          final p = canonical(value);
          if (p == guarded) return true;
          if (guardedPrefixes.any((suffix) => p.startsWith('$guarded$suffix'))) {
            return true;
          }
          return guardedExact.any((suffix) => p == '$guarded$suffix');
        }

        final deleted = <String>[];
        final refused = <String>[];
        final remaining = <StagingCleanupEntry>[];
        for (final entry in entries) {
          if (isGuarded(entry.path) || !isAllowed(entry)) {
            refused.add(entry.path);
            remaining.add(entry);
            continue;
          }
          try {
            if (!await storage.exists(entry.path)) {
              // مفقود سابقاً: يُسقط من السجل بلا ادعاء حذف جديد (تكرار آمن).
              continue;
            }
            await storage.delete(entry.path);
            if (await storage.exists(entry.path)) {
              remaining.add(entry);
            } else {
              deleted.add(entry.path);
            }
          } catch (_) {
            remaining.add(entry);
          }
        }
        await _rewrite(remaining);
        return StagingCleanupReport(
            deleted: deleted, remaining: remaining, refused: refused);
      });
}
