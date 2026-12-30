import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'attachment_vault.dart';
import 'web_cloud_attachment_service.dart';

/// Android adapter for the same encrypted upload implementation used by web.
/// It only reads the existing local vault and hands the resulting bytes to the
/// shared uploadBinary transport. It never stages a second encrypted file.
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
    if (expectedSize < 1 || expectedSize > WebCloudAttachmentService.maxBytes) {
      throw StateError('The selected attachment is too large or unavailable.');
    }
    final plaintext = BytesBuilder(copy: false);
    var received = 0;
    await for (final chunk in AttachmentVault.decryptStream(attachment)) {
      received += chunk.length;
      if (received > expectedSize || received > WebCloudAttachmentService.maxBytes) {
        throw StateError('The selected attachment could not be read completely.');
      }
      plaintext.add(chunk);
    }
    if (received != expectedSize) {
      throw StateError('The selected attachment could not be read completely.');
    }
    // takeBytes() already returns Uint8List; avoid a second full-size copy.
    final bytes = plaintext.takeBytes();
    if (bytes.length != expectedSize) {
      throw StateError('The selected attachment could not be read completely.');
    }
    return WebCloudAttachmentService().uploadBytes(
      bytes: bytes,
      recipientId: recipientId,
      attachmentId: messageId,
      name: name,
      kind: kind,
      encryptionKey: encryptionKey,
    );
  }
}
