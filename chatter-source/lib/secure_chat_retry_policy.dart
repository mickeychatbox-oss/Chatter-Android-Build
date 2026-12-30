/// Retry policy for establishing secure direct-message sessions.
class SecureChatRetryPolicy {
  const SecureChatRetryPolicy._();

  static const List<int> _delaysInSeconds = [2, 5, 10, 20, 45];

  /// Returns a capped exponential-like backoff for the zero-based attempt.
  static Duration delayForAttempt(int attempt) {
    if (attempt < 0) {
      throw ArgumentError.value(attempt, 'attempt', 'must be zero or greater');
    }
    final index = attempt < _delaysInSeconds.length
        ? attempt
        : _delaysInSeconds.length - 1;
    return Duration(seconds: _delaysInSeconds[index]);
  }

  /// Identity/key failures need user intervention and must not be retried.
  static bool shouldRetry(Object error) {
    final detail = error.toString().toLowerCase();
    // A contact may still be opening the app on another device. Their public
    // key can appear later, so keep retrying this recoverable state with the
    // capped backoff instead of leaving the conversation permanently offline.
    return !(detail.contains('encryption identity') ||
        detail.contains('key changed'));
  }
}
