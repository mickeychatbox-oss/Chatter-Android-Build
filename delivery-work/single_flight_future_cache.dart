/// Shares one in-flight asynchronous initialization per key.
///
/// Successful values remain cached for the lifetime of this cache. Failed
/// loads are evicted so a later call can retry instead of inheriting a
/// permanently failed Future.
class SingleFlightFutureCache<K, V> {
  final Map<K, Future<V>> _values = <K, Future<V>>{};
  final Map<K, Future<V>> _running = <K, Future<V>>{};

  /// Shares an in-flight operation, then evicts it after completion.
  /// Unlike [get], this does not cache the successful result.
  Future<V> run(K key, Future<V> Function() operation) {
    final existing = _running[key];
    if (existing != null) return existing;

    late final Future<V> created;
    created = Future<V>.sync(operation).whenComplete(() {
      if (identical(_running[key], created)) {
        _running.remove(key);
      }
    });
    _running[key] = created;
    return created;
  }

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
