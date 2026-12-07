/// محاولة كتابة انطلاقاً من لقطة قديمة: الصف تغيّر منذ قراءتها.
class StaleWriteException implements Exception {
  final String table;
  final String key;
  final int expectedRevision;
  final int actualRevision;
  const StaleWriteException({
    required this.table,
    required this.key,
    required this.expectedRevision,
    required this.actualRevision,
  });
  @override
  String toString() =>
      'StaleWriteException($table/$key: expected=$expectedRevision actual=$actualRevision)';
}

/// أكثر من عميل محلي يطابق نفس الهوية: لا يُخمَّن أي عميل.
class AmbiguousSubscriberException implements Exception {
  final String subject;
  final List<String> candidates;
  const AmbiguousSubscriberException(this.subject, this.candidates);
  @override
  String toString() =>
      'AmbiguousSubscriberException($subject → ${candidates.join(', ')})';
}

/// لقطة محرك قديمة: القاعدة تغيّرت منذ بنائها، فتُرفض العملية بلا أثر.
class StaleAllocationSnapshotException implements Exception {
  final String expected;
  final String actual;
  const StaleAllocationSnapshotException(this.expected, this.actual);
  @override
  String toString() =>
      'StaleAllocationSnapshotException($expected != $actual)';
}

/// شرط مالي سابق (رصيد/دين متوقع) لم يعد صالحاً داخل المعاملة.
class StaleBalanceException implements Exception {
  final String subject;
  final double expected;
  final double actual;
  const StaleBalanceException({
    required this.subject,
    required this.expected,
    required this.actual,
  });
  @override
  String toString() =>
      'StaleBalanceException($subject: expected=$expected actual=$actual)';
}
