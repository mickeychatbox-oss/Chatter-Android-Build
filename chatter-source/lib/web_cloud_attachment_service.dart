import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'attachment_retry_crypto.dart';
import 'backend_retry.dart';

/// Shared browser/Android encrypted attachment upload. Both platforms use the
/// same MCBX2 framing and Supabase uploadBinary transport.
class WebCloudAttachmentService {
  WebCloudAttachmentService({SupabaseClient? client})
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;
  static const bucket = 'chat-attachments';
  static const maxBytes = 25 * 1024 * 1024;
  static const _chunkBytes = 64 * 1024;
  static final _aes = AesGcm.with256bits();

  static String createUploadKey() => base64UrlEncode(
        List<int>.generate(32, (_) => Random.secure().nextInt(256)),
      );

  static String _aad(String attachmentId, int index) =>
      'chatter-cloud-attachment-v2:$attachmentId:$index';

  static bool _sameBytes(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Future<Map<String, dynamic>> uploadBytes({
    required Uint8List bytes,
    required String recipientId,
    required String attachmentId,
    required String name,
    required String kind,
    String? encryptionKey,
  }) async {
    final senderId = _client.auth.currentUser?.id;
    if (senderId == null) throw StateError('Sign in before sending attachments.');
    if (senderId == recipientId) throw ArgumentError('Cannot send an attachment to yourself.');
    if (attachmentId.isEmpty || attachmentId.contains('/') || attachmentId.contains('..')) {
      throw ArgumentError.value(attachmentId, 'attachmentId', 'Invalid attachment identifier.');
    }
    if (bytes.isEmpty || bytes.length > maxBytes) {
      throw StateError('File is too large or empty.');
    }
    if (name.trim().isEmpty || name.length > 180) throw ArgumentError.value(name, 'name');

    final keyBytes = encryptionKey == null
        ? List<int>.generate(32, (_) => Random.secure().nextInt(256))
        : base64Url.decode(base64Url.normalize(encryptionKey));
    if (keyBytes.length != 32) throw StateError('Attachment upload encryption key is invalid.');

    final output = BytesBuilder(copy: false)..add(ascii.encode('MCBX2'));
    var offset = 0;
    var index = 0;
    while (offset < bytes.length) {
      final end = (offset + _chunkBytes).clamp(0, bytes.length);
      final clear = bytes.sublist(offset, end);
      final nonce = encryptionKey == null
          ? List<int>.generate(12, (_) => Random.secure().nextInt(256))
          : await AttachmentRetryCrypto.deriveChunkNonce(
              keyBytes: keyBytes,
              attachmentId: attachmentId,
              chunkIndex: index,
              plaintextChunk: clear,
            );
      final box = await _aes.encrypt(
        clear,
        secretKey: SecretKey(keyBytes),
        nonce: nonce,
        aad: utf8.encode(_aad(attachmentId, index)),
      );
      final header = ByteData(4)..setUint32(0, clear.length, Endian.big);
      output.add(header.buffer.asUint8List());
      output.add(box.nonce);
      output.add(box.mac.bytes);
      output.add(box.cipherText);
      offset = end;
      index++;
    }

    final storagePath = '$senderId/$recipientId/$attachmentId.mcbx';
    final encryptedBytes = output.takeBytes();
    try {
      await BackendRetry.run(
        () => _client.storage.from(bucket).uploadBinary(
          storagePath,
          encryptedBytes,
          fileOptions: const FileOptions(
            contentType: 'application/octet-stream',
            upsert: false,
          ),
        ).timeout(const Duration(minutes: 2)),
      );
    } catch (error) {
      // A timeout can occur after Storage committed the object. Verify exact
      // ciphertext before treating the upload as successful or retrying.
      try {
        final remote = await BackendRetry.run(
          () => _client.storage.from(bucket).download(storagePath),
        );
        if (!_sameBytes(remote, encryptedBytes)) {
          Error.throwWithStackTrace(error, StackTrace.current);
        }
      } catch (_) {
        Error.throwWithStackTrace(error, StackTrace.current);
      }
    }

    return {
      'kind': 'attachment',
      'attachment_id': attachmentId,
      'storage_path': storagePath,
      'name': name,
      'size': bytes.length,
      'media_kind': kind,
      'format_version': 2,
      'key': base64UrlEncode(keyBytes),
    };
  }
}
