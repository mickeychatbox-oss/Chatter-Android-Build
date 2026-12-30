import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'attachment_vault.dart';
import 'cloud_attachment_service.dart';

/// Android adapter that deliberately uses the same byte-buffer encryption and
/// Supabase uploadBinary path as the web client. No temporary ciphertext file,
/// File upload API, resumable/TUS transport, or alternate native upload route.
class AndroidAttachmentSender {
  AndroidAttachmentSender._();

  static Future<Map<String, dynamic>> upload({
    required Map<String, dynamic> attachment,
    required String recipientId,
    required String messageId,
    required String name,
    required String kind,
    required String encryptionKey,
  }) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      throw UnsupportedError('AndroidAttachmentSender is Android-only.');
    }

    final expectedSize = (attachment['size'] as num?)?.toInt() ?? 0;
    if (expectedSize < 1 || expectedSize > CloudAttachmentService.maxBytes) {
      throw StateError('The selected attachment has an invalid size.');
    }

    // Match the browser's upload contract exactly: read the saved local
    // attachment, then pass its bytes to CloudAttachmentService.uploadBytes().
    // This removes Android's separate uploadStream()/upload(File) transport.
    final plaintext = BytesBuilder(copy: false);
    var received = 0;
    await for (final chunk in AttachmentVault.decryptStream(attachment)) {
      received += chunk.length;
      if (received > expectedSize || received > CloudAttachmentService.maxBytes) {
        throw StateError('The selected attachment size changed while reading it.');
      }
      plaintext.add(chunk);
    }
    if (received != expectedSize) {
      throw StateError('The selected attachment could not be read completely.');
    }

    final bytes = plaintext.takeBytes();
    if (bytes.length != expectedSize) {
      throw StateError('The selected attachment could not be read completely.');
    }

    return CloudAttachmentService().uploadBytes(
      bytes: Uint8List.fromList(bytes),
      recipientId: recipientId,
      attachmentId: messageId,
      name: name,
      kind: kind,
      encryptionKey: encryptionKey,
    );
  }
}
