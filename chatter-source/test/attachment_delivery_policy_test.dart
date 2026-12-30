import 'package:flutter_test/flutter_test.dart';
import 'package:chatter/attachment_delivery_policy.dart';
import 'package:chatter/attachment_delivery_coordinator.dart';
import 'package:chatter/attachment_retry_crypto.dart';

void main() {
  group('Android attachment retry policy', () {
    test('Send retries queued, failed, and stale sending attachments', () {
      expect(shouldRetryAndroidAttachmentOnSend(null), isTrue);
      expect(shouldRetryAndroidAttachmentOnSend('queued'), isTrue);
      expect(shouldRetryAndroidAttachmentOnSend('failed'), isTrue);
      expect(shouldRetryAndroidAttachmentOnSend('sending'), isTrue);
      expect(shouldRetryAndroidAttachmentOnSend('sent'), isFalse);
      expect(shouldRetryAndroidAttachmentOnSend('delivered'), isFalse);
    });

    test('background recovery only retries queued work', () {
      expect(shouldRetryAndroidAttachmentInBackground('queued'), isTrue);
      expect(shouldRetryAndroidAttachmentInBackground('sending'), isFalse);
      expect(shouldRetryAndroidAttachmentInBackground('failed'), isFalse);
      expect(shouldRetryAndroidAttachmentInBackground('sent'), isFalse);
      expect(shouldRetryAndroidAttachmentInBackground(null), isFalse);
    });
  });

  group('Incoming attachment placeholder', () {
    test('preserves attachment identity and metadata', () {
      final placeholder = incomingAttachmentPlaceholder({
        'attachment_id': 'attachment-123',
        'name': 'sample.mp4',
        'size': 2048,
        'media_kind': 'video',
      }, 'message-123');

      expect(placeholder['id'], 'attachment-123');
      expect(placeholder['name'], 'sample.mp4');
      expect(placeholder['size'], 2048);
      expect(placeholder['kind'], 'video');
      expect(placeholder['download_state'], 'downloading');
    });

    test('uses safe defaults for incomplete metadata', () {
      final placeholder = incomingAttachmentPlaceholder({}, 'message-456');

      expect(placeholder['id'], 'message-456');
      expect(placeholder['name'], 'Attachment');
      expect(placeholder['size'], 0);
      expect(placeholder['kind'], 'file');
      expect(placeholder['download_state'], 'downloading');
    });
  });

  group('Attachment delivery coordinator', () {
    test('only one operation can own a message ID at a time', () {
      expect(AttachmentDeliveryCoordinator.tryAcquire('message-1'), isTrue);
      expect(AttachmentDeliveryCoordinator.tryAcquire('message-1'), isFalse);
      expect(AttachmentDeliveryCoordinator.isActive('message-1'), isTrue);
      AttachmentDeliveryCoordinator.release('message-1');
      expect(AttachmentDeliveryCoordinator.tryAcquire('message-1'), isTrue);
      AttachmentDeliveryCoordinator.release('message-1');
    });

    test('different messages can be delivered independently', () {
      expect(AttachmentDeliveryCoordinator.tryAcquire('message-a'), isTrue);
      expect(AttachmentDeliveryCoordinator.tryAcquire('message-b'), isTrue);
      AttachmentDeliveryCoordinator.release('message-a');
      AttachmentDeliveryCoordinator.release('message-b');
    });
  });
  group('Retry-stable attachment encryption', () {
    final key = List<int>.generate(32, (index) => index + 1);

    test('same attachment chunk produces the same nonce across retries', () async {
      final first = await AttachmentRetryCrypto.deriveChunkNonce(
        keyBytes: key,
        attachmentId: 'attachment-1',
        chunkIndex: 0,
        plaintextChunk: List<int>.generate(4096, (index) => index % 251),
      );
      final retry = await AttachmentRetryCrypto.deriveChunkNonce(
        keyBytes: key,
        attachmentId: 'attachment-1',
        chunkIndex: 0,
        plaintextChunk: List<int>.generate(4096, (index) => index % 251),
      );
      expect(retry, equals(first));
      expect(first, hasLength(12));
    });

    test('changed chunk contents produce a different nonce', () async {
      final first = await AttachmentRetryCrypto.deriveChunkNonce(
        keyBytes: key,
        attachmentId: 'attachment-1',
        chunkIndex: 0,
        plaintextChunk: List<int>.generate(4096, (index) => index % 251),
      );
      final changed = await AttachmentRetryCrypto.deriveChunkNonce(
        keyBytes: key,
        attachmentId: 'attachment-1',
        chunkIndex: 0,
        plaintextChunk: List<int>.generate(4096, (index) => (index + 1) % 251),
      );
      expect(changed, isNot(equals(first)));
    });

    test('different chunk indexes produce different nonces', () async {
      final chunk = List<int>.generate(4096, (index) => index % 251);
      final first = await AttachmentRetryCrypto.deriveChunkNonce(
        keyBytes: key,
        attachmentId: 'attachment-1',
        chunkIndex: 0,
        plaintextChunk: chunk,
      );
      final second = await AttachmentRetryCrypto.deriveChunkNonce(
        keyBytes: key,
        attachmentId: 'attachment-1',
        chunkIndex: 1,
        plaintextChunk: chunk,
      );
      expect(second, isNot(equals(first)));
    });
  });

}
