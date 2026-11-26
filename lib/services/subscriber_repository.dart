import '../models/subscriber.dart';

/// واجهة التخزين. المرحلة 1: ذاكرة. المرحلة 2: sqflite + Firestore.
abstract class SubscriberRepository {
  Future<List<Subscriber>> all();
  Future<void> save(Subscriber s);
  Future<void> delete(String id);
}

class InMemorySubscriberRepository implements SubscriberRepository {
  final _items = <Subscriber>[];
  @override
  Future<List<Subscriber>> all() async => List.unmodifiable(_items);
  @override
  Future<void> save(Subscriber s) async {
    _items.removeWhere((e) => e.id == s.id);
    _items.add(s);
  }

  @override
  Future<void> delete(String id) async => _items.removeWhere((e) => e.id == id);
}
