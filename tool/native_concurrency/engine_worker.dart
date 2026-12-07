// مدخل محرك Flutter ثانٍ لاختبار التزامن الأصلي.
//
// لا يُستدعى في تطبيق الإنتاج. يُحقن في هارنس أصلي (Android/iOS/Windows)
// عبر DartEntrypoint(functionName: 'engineWorkerMain').
//
// البروتوكول مع الهارنس عبر MethodChannel 'milano.test/concurrency':
//   readyForWork → يرجع {dbPath, workerId, writes}
//   workerDone   ← {workerId, writes, ok}
@pragma('vm:entry-point')
Future<void> engineWorkerMain() async {
  // imports مؤجلة حتى يبقى الملف صالحاً للتوثيق فقط.
  throw UnimplementedError(
      'هارنس المحرك الثاني يُفعّل في M5 على منصة أصلية متاحة');
}
