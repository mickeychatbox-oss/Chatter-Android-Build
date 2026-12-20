/// Shares one in-flight asynchronous initialization per key.
///
/// Successful values remain cached for the lifetime of this cache. Failed
/// loads are evicted so a later call can retry instead of inheriting a
/// permanently failed Future.
class SingleFlightFutureCache<K, V> {
  final Map<K, Future<V>> _values = <K, Future<V>>{};

  Future<V> get(K key, Future<V> Function() load) {
    final existing = _values[key];
    if (existing != null) return existing;

    late final Future<V> created;
    created = Future<V>.sync(load).catchError((Object error) {
      if (identical(_values[key], created)) {
        _values.remove(key);
      }
      throw error;
    });
    _values[key] = created;
    return created;
  }
}
