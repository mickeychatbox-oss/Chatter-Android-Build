import 'package:flutter_test/flutter_test.dart';
import 'package:chatter/secure_chat_retry_policy.dart';

void main() {
  group('SecureChatRetryPolicy', () {
    test('uses increasing delays and caps at 45 seconds', () {
      expect(SecureChatRetryPolicy.delayForAttempt(0), const Duration(seconds: 2));
      expect(SecureChatRetryPolicy.delayForAttempt(1), const Duration(seconds: 5));
      expect(SecureChatRetryPolicy.delayForAttempt(2), const Duration(seconds: 10));
      expect(SecureChatRetryPolicy.delayForAttempt(3), const Duration(seconds: 20));
      expect(SecureChatRetryPolicy.delayForAttempt(4), const Duration(seconds: 45));
      expect(SecureChatRetryPolicy.delayForAttempt(9), const Duration(seconds: 45));
    });

    test('rejects negative attempt numbers', () {
      expect(() => SecureChatRetryPolicy.delayForAttempt(-1), throwsArgumentError);
    });

    test('retries temporary transport and server errors', () {
      expect(SecureChatRetryPolicy.shouldRetry(Exception('network timeout')), isTrue);
      expect(SecureChatRetryPolicy.shouldRetry(Exception('server unavailable')), isTrue);
    });

    test('does not retry permanent identity and key errors', () {
      expect(SecureChatRetryPolicy.shouldRetry(Exception('encryption identity missing')), isFalse);
      expect(SecureChatRetryPolicy.shouldRetry(Exception('key changed')), isFalse);
    });

    test('retries while the peer has not opened Chatter yet', () {
      // The peer may register their public key after opening the app. This is
      // a recoverable state and must use the bounded retry schedule.
      expect(
        SecureChatRetryPolicy.shouldRetry(Exception('peer has not opened Chatter')),
        isTrue,
      );
    });
  });
}
