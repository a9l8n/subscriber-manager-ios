import 'dart:io';

/// تعذّر إثبات الملكية الحصرية: لا استبدال ولا حذف.
class RestoreLockTimeout implements Exception {
  final String path;
  final Duration waited;
  const RestoreLockTimeout(this.path, this.waited);
  @override
  String toString() => 'RestoreLockTimeout($path بعد ${waited.inMilliseconds}ms)';
}

/// قفل ملف نظامي (advisory) على `<dbPath>.restore.lock`:
///
/// - كل اتصال قاعدة يمسك قفلاً **مشتركاً** مدة حياته.
/// - الاستعادة تطلب قفلاً **حصرياً**: لا ينجح إلا بعد إغلاق كل الاتصالات
///   في كل العزل والعمليات (قفل نظام الملفات، لا mutex داخل العزل).
/// - عند طلب حصري، لا تُمنح أقفال مشتركة جديدة → لا اتصالات جديدة أثناء الاستعادة.
/// - عند انتهاء المهلة: فشل مغلق بلا أي تعديل.
///
/// حدود: الأقفال استشارية؛ أي نسخة لا تحترم البروتوكول لا يمكن منعها.
class RestoreCoordinator {
  const RestoreCoordinator._();

  static const String lockSuffix = '.restore.lock';
  static String lockPathFor(String dbPath) => '$dbPath$lockSuffix';

  static final Map<String, RandomAccessFile> _shared = {};
  static final Map<String, int> _sharedCounts = {};

  static Future<void> acquireShared(
    String dbPath, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final held = _shared[dbPath];
    if (held != null) {
      _sharedCounts[dbPath] = (_sharedCounts[dbPath] ?? 1) + 1;
      return;
    }
    final raf = await File(lockPathFor(dbPath)).open(mode: FileMode.append);
    final watch = Stopwatch()..start();
    while (true) {
      try {
        await raf.lock(FileLock.shared);
        _shared[dbPath] = raf;
        _sharedCounts[dbPath] = 1;
        return;
      } on FileSystemException {
        if (watch.elapsed >= timeout) {
          await raf.close();
          throw RestoreLockTimeout(dbPath, watch.elapsed);
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  }

  static Future<void> releaseShared(String dbPath) async {
    final count = (_sharedCounts[dbPath] ?? 1) - 1;
    if (count > 0) {
      _sharedCounts[dbPath] = count;
      return;
    }
    _sharedCounts.remove(dbPath);
    final raf = _shared.remove(dbPath);
    if (raf == null) return;
    try {
      await raf.unlock();
    } catch (_) {}
    await raf.close();
  }

  /// قفل حصري للاستعادة. يجب استدعاء [ExclusiveRestoreLock.release] دائماً.
  static Future<ExclusiveRestoreLock> acquireExclusive(
    String dbPath, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final raf = await File(lockPathFor(dbPath)).open(mode: FileMode.append);
    final watch = Stopwatch()..start();
    while (true) {
      try {
        await raf.lock(FileLock.exclusive);
        return ExclusiveRestoreLock._(raf);
      } on FileSystemException {
        if (watch.elapsed >= timeout) {
          await raf.close();
          throw RestoreLockTimeout(dbPath, watch.elapsed);
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  }
}

class ExclusiveRestoreLock {
  ExclusiveRestoreLock._(this._raf);
  final RandomAccessFile _raf;
  bool _released = false;

  Future<void> release() async {
    if (_released) return;
    _released = true;
    try {
      await _raf.unlock();
    } catch (_) {}
    await _raf.close();
  }
}
