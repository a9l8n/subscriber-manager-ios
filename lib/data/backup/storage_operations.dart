import 'dart:io';

/// فشل عملية تخزين (حقيقي أو محقون في الاختبار).
class StorageFailure implements Exception {
  final String operation;
  final String path;
  final String kind;
  const StorageFailure(this.operation, this.path, this.kind);
  @override
  String toString() => 'StorageFailure($kind: $operation $path)';
}

/// واجهة عمليات الملفات الحرجة للنسخ والاستعادة، قابلة للحقن في الاختبارات.
abstract class StorageOperations {
  Future<bool> exists(String path);
  Future<List<int>> readBytes(String path);
  Future<void> writeBytes(String path, List<int> bytes, {bool flush = true});
  Future<void> rename(String from, String to);
  Future<void> delete(String path);
}

/// التنفيذ الإنتاجي الحقيقي.
class IoStorageOperations implements StorageOperations {
  const IoStorageOperations();

  @override
  Future<bool> exists(String path) => File(path).exists();

  @override
  Future<List<int>> readBytes(String path) => File(path).readAsBytes();

  @override
  Future<void> writeBytes(String path, List<int> bytes, {bool flush = true}) =>
      File(path).writeAsBytes(bytes, flush: flush);

  @override
  Future<void> rename(String from, String to) => File(from).rename(to);

  @override
  Future<void> delete(String path) async {
    final file = File(path);
    if (await file.exists()) await file.delete();
  }
}
