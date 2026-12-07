import 'dart:async';

/// قفل غير متزامن FIFO: المنتظرون يقفون في طابور Dart (لا في busy-wait أصلي)،
/// فيبقى حلقة الأحداث حرة لإكمال المعاملة النشطة.
class AsyncMutex {
  Future<void> _tail = Future.value();

  Future<T> run<T>(Future<T> Function() action) async {
    final previous = _tail;
    final release = Completer<void>();
    _tail = release.future;
    await previous;
    try {
      return await action();
    } finally {
      release.complete();
    }
  }
}
