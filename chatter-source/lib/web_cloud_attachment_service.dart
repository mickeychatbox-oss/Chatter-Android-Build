import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Browser-safe encrypted attachment upload. Storage receives ciphertext only.
class WebCloudAttachmentService {
  WebCloudAttachmentService({SupabaseClient? client})
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;
  static const maxBytes = 100 * 1024 * 1024;
  static const _chunkBytes = 64 * 1024;
  static final _aes = AesGcm.with256bits();

  static String _aad(String attachmentId, int index) =>
      'chatter-cloud-attachment-v2:$attachmentId:$index';

  Future<Map<String, dynamic>> uploadBytes({
    required Uint8List bytes,
    required String recipientId,
    required String attachmentId,
    required String name,
    required String kind,
  }) async {
    final senderId = _client.auth.currentUser?.id;
    if (senderId == null) throw StateError('Sign in before sending attachments.');
    if (senderId == recipientId) throw ArgumentError('Cannot send an attachment to yourself.');
    if (attachmentId.isEmpty || attachmentId.contains('/') || attachmentId.contains('..')) {
      throw ArgumentError.value(attachmentId, 'attachmentId', 'Invalid attachment identifier.');
    }
    if (bytes.isEmpty || bytes.length > maxBytes) {
      throw StateError('Attachments must be between 1 byte and 100 MB.');
    }
    if (name.trim().isEmpty || name.length > 180) throw ArgumentError.value(name, 'name');

    final keyBytes = List<int>.generate(32, (_) => Random.secure().nextInt(256));
    final output = BytesBuilder(copy: false)..add(ascii.encode('MCBX2'));
    var offset = 0;
    var index = 0;
    while (offset < bytes.length) {
      final end = (offset + _chunkBytes).clamp(0, bytes.length);
      final clear = bytes.sublist(offset, end);
      final nonce = List<int>.generate(12, (_) => Random.secure().nextInt(256));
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
    await _client.storage.from('chat-attachments').uploadBinary(
      storagePath,
      output.takeBytes(),
      fileOptions: const FileOptions(contentType: 'application/octet-stream', upsert: false),
    );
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
