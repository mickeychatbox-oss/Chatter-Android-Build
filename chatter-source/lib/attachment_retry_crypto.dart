import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Retry-stable AES-GCM nonce derivation for one immutable attachment.
///
/// The per-attachment 256-bit key is generated randomly and persisted before
/// upload. A keyed digest binds each nonce to the attachment, chunk index and
/// plaintext digest. Identical retries therefore recreate the same ciphertext;
/// changed chunk bytes receive a different nonce.
class AttachmentRetryCrypto {
  AttachmentRetryCrypto._();

  static Future<List<int>> deriveChunkNonce({
    required List<int> keyBytes,
    required String attachmentId,
    required int chunkIndex,
    required List<int> plaintextChunk,
  }) async {
    if (keyBytes.length != 32) {
      throw ArgumentError.value(keyBytes.length, 'keyBytes', 'Expected a 256-bit key.');
    }
    if (attachmentId.isEmpty || chunkIndex < 0 || plaintextChunk.isEmpty) {
      throw ArgumentError('Attachment ID, chunk index and plaintext chunk are required.');
    }
    final digest = await Sha256().hash(plaintextChunk);
    final input = BytesBuilder(copy: false)
      ..add(utf8.encode('chatter-attachment-retry-v1:$attachmentId:$chunkIndex:'))
      ..add(digest.bytes);
    final mac = await Hmac.sha256().calculateMac(
      input.takeBytes(),
      secretKey: SecretKey(keyBytes),
    );
    return mac.bytes.sublist(0, 12);
  }
}
