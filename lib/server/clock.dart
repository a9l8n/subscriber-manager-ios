/// مصدر الوقت الموحد للـAPI المركزي (قابل للحقن في الاختبارات).
library;

typedef Clock = DateTime Function();

/// الساعة الحقيقية بتوقيت UTC. كل الطوابع الزمنية في الـAPI تُخزَّن نصاً
/// ISO-8601 بتوقيت UTC لتكون مقارنتها النصية صحيحة.
DateTime systemClock() => DateTime.now().toUtc();

String isoStamp(DateTime at) => at.toUtc().toIso8601String();
