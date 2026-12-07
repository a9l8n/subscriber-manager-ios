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
