import 'dart:async';
import 'dart:math';

/// Retries only transient transport/server failures. Validation, permission,
/// authentication, and application errors are returned immediately.
class BackendRetry {
  static final Random _random = Random.secure();

  static Future<T> run<T>(
    Future<T> Function() operation, {
    int maxAttempts = 4,
  }) async {
    if (maxAttempts < 1 || maxAttempts > 6) {
      throw ArgumentError.value(maxAttempts, 'maxAttempts', 'must be 1..6');
    }
    for (var attempt = 0; ; attempt++) {
      try {
        return await operation();
      } catch (error) {
        if (attempt + 1 >= maxAttempts || !_isTransient(error)) rethrow;
        final backoff = 350 * (1 << attempt);
        await Future<void>.delayed(
          Duration(milliseconds: backoff + _random.nextInt(250)),
        );
      }
    }
  }

  static bool _isTransient(Object error) {
    if (error is TimeoutException) return true;
    final message = error.toString().toLowerCase();
    return message.contains('socketexception') ||
        message.contains('httpexception') ||
        message.contains('clientexception') ||
        message.contains('xmlhttprequest error') ||
        message.contains('failed host lookup') ||
        message.contains('connection reset') ||
        message.contains('connection refused') ||
        message.contains('network is unreachable') ||
        message.contains('handshakeexception') ||
        RegExp(r'\b(408|429|500|502|503|504|520|522|524)\b').hasMatch(message);
  }
}
