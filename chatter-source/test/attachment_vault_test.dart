import 'package:flutter_test/flutter_test.dart';
import 'package:chatter/attachment_vault.dart';

void main() {
  group('AttachmentVault decrypted size validation', () {
    test('accepts a complete decrypted attachment', () {
      expect(
        () => AttachmentVault.validateDecryptedSize(1024, 1024),
        returnsNormally,
      );
    });

    test('rejects a truncated attachment even when all remaining chunks decrypt', () {
      // A lost complete MCB2 chunk is not detected by AES-GCM authentication
      // of the chunks that remain. The original byte count catches the loss.
      expect(
        () => AttachmentVault.validateDecryptedSize(64 * 1024, 128 * 1024),
        throwsA(isA<StateError>()),
      );
    });

    test('rejects invalid size metadata', () {
      expect(
        () => AttachmentVault.validateDecryptedSize(10, -1),
        throwsA(isA<StateError>()),
      );
      expect(
        () => AttachmentVault.validateDecryptedSize(10, '10'),
        throwsA(isA<StateError>()),
      );
    });

    test('keeps compatibility with older records without a size field', () {
      expect(
        () => AttachmentVault.validateDecryptedSize(10, null),
        returnsNormally,
      );
    });
  });
}
