import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'backend_retry.dart';
import 'attachment_retry_crypto.dart';

/// End-to-end encrypted attachment transport. Storage receives ciphertext only.
/// New uploads use independently authenticated 64 KiB chunks to bound memory.
class CloudAttachmentService {
  CloudAttachmentService({SupabaseClient? client})
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;
  static const bucket = 'chat-attachments';
  static const maxBytes = 100 * 1024 * 1024;
  static const _chunkBytes = 64 * 1024;
  static final _aes = AesGcm.with256bits();

  /// A per-attachment key persisted by Android before the first upload.
  static String createUploadKey() => base64UrlEncode(
    List<int>.generate(32, (_) => Random.secure().nextInt(256)),
  );

  static String _aad(String attachmentId, int index) =>
      'chatter-cloud-attachment-v2:$attachmentId:$index';

  Future<Map<String, dynamic>> upload({
    required String sourcePath,
    required String recipientId,
    required String attachmentId,
    required String name,
    required String kind,
  }) async {
    final source = File(sourcePath);
    if (!await source.exists()) throw StateError('The selected attachment is no longer available.');
    final size = await source.length();
    return uploadStream(
      sourceStream: source.openRead(),
      size: size,
      recipientId: recipientId,
      attachmentId: attachmentId,
      name: name,
      kind: kind,
    );
  }

  /// Encrypts a plaintext stream directly into a temporary ciphertext object.
  /// This lets Android upload from its encrypted local vault without ever
  /// materializing a plaintext temporary file on disk.
  Future<Map<String, dynamic>> uploadStream({
    required Stream<List<int>> sourceStream,
    required int size,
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
    if (size <= 0 || size > maxBytes) {
      throw StateError('Attachments must be between 1 byte and 100 MB.');
    }
    if (name.trim().isEmpty || name.length > 180) throw ArgumentError.value(name, 'name');

    final keyBytes = encryptionKey == null
        ? List<int>.generate(32, (_) => Random.secure().nextInt(256))
        : base64Url.decode(base64Url.normalize(encryptionKey));
    if (keyBytes.length != 32) {
      throw StateError('Attachment upload encryption key is invalid.');
    }
    final directory = await getTemporaryDirectory();
    final encryptedFile = File(
      '${directory.path}/mickey-upload-${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}.mcbx',
    );
    final sink = encryptedFile.openWrite();
    sink.add(ascii.encode('MCBX2'));
    var written = 0;
    var chunkIndex = 0;
    final pending = <int>[];
    try {
      await for (final block in sourceStream) {
        var offset = 0;
        while (offset < block.length) {
          final take = (block.length - offset).clamp(0, _chunkBytes - pending.length).toInt();
          pending.addAll(block.skip(offset).take(take));
          offset += take;
          if (pending.length == _chunkBytes) {
            await _writeEncryptedChunk(sink, pending, keyBytes, attachmentId, chunkIndex++, deterministicNonce: encryptionKey != null);
            written += pending.length;
            pending.clear();
          }
        }
      }
      if (pending.isNotEmpty) {
        await _writeEncryptedChunk(sink, pending, keyBytes, attachmentId, chunkIndex++, deterministicNonce: encryptionKey != null);
        written += pending.length;
        pending.clear();
      }
      await sink.flush();
      await sink.close();
      if (written != size) {
        throw StateError('The selected attachment was incomplete while being encrypted.');
      }

      final storagePath = '$senderId/$recipientId/$attachmentId.mcbx';
      try {
        await BackendRetry.run(() => _client.storage.from(bucket).upload(
          storagePath,
          encryptedFile,
          fileOptions: const FileOptions(contentType: 'application/octet-stream', upsert: false),
        ));
      } catch (error) {
        try {
          final remote = await BackendRetry.run(
            () => _client.storage.from(bucket).download(storagePath),
          );
          final local = await encryptedFile.readAsBytes();
          if (!_sameBytes(remote, local)) rethrow;
        } catch (_) {
          Error.throwWithStackTrace(error, StackTrace.current);
        }
      }
      return {
        'kind': 'attachment',
        'attachment_id': attachmentId,
        'storage_path': storagePath,
        'name': name,
        'size': size,
        'media_kind': kind,
        'format_version': 2,
        'key': base64UrlEncode(keyBytes),
      };
    } catch (error) {
      try { await sink.close(); } catch (_) {}
      throw StateError('Encrypted attachment upload failed: $error');
    } finally {
      if (await encryptedFile.exists()) {
        try { await encryptedFile.delete(); } catch (_) {}
      }
    }
  }

  /// Direct byte-buffer upload used by the browser and Android. Android
  /// deliberately enters this same method so both platforms use identical
  /// encryption framing and Supabase uploadBinary behavior.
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
      throw StateError('Attachments must be between 1 byte and 100 MB.');
    }
    if (name.trim().isEmpty || name.length > 180) throw ArgumentError.value(name, 'name');
    final keyBytes = encryptionKey == null
        ? List<int>.generate(32, (_) => Random.secure().nextInt(256))
        : base64Url.decode(base64Url.normalize(encryptionKey));
    if (keyBytes.length != 32) {
      throw StateError('Attachment upload encryption key is invalid.');
    }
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
      await BackendRetry.run(() => _client.storage.from(bucket).uploadBinary(
        storagePath,
        encryptedBytes,
        fileOptions: const FileOptions(contentType: 'application/octet-stream', upsert: false),
      ));
    } catch (error) {
      try {
        final remote = await BackendRetry.run(
          () => _client.storage.from(bucket).download(storagePath),
        );
        if (!_sameBytes(remote, encryptedBytes)) rethrow;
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

  /// Streams and authenticates one encrypted cloud chunk at a time into the
  /// caller's local vault. Only legacy pre-chunked objects use a whole-file buffer.
  Stream<List<int>> downloadDecryptedStream(Map<String, dynamic> metadata) async* {
    final path = metadata['storage_path'];
    final encodedKey = metadata['key'];
    final attachmentId = metadata['attachment_id'];
    final expected = (metadata['size'] as num?)?.toInt();
    if (path is! String || encodedKey is! String ||
        attachmentId is! String || attachmentId.isEmpty ||
        !path.endsWith('.mcbx') || path.split('/').length != 3 ||
        path.split('/').any((part) => part.isEmpty || part == '.' || part == '..') ||
        expected == null || expected < 1 || expected > maxBytes) {
      throw const FormatException('Encrypted attachment reference is invalid.');
    }
    final keyBytes = base64Url.decode(base64Url.normalize(encodedKey));
    if (keyBytes.length != 32) throw StateError('Attachment decryption key is invalid.');
    final signedUrl = await _client.storage.from(bucket).createSignedUrl(path, 300);
    final uri = Uri.tryParse(signedUrl);
    if (uri == null || uri.scheme != 'https') {
      throw StateError('Storage returned an invalid attachment download URL.');
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
    try {
      final request = await client.getUrl(uri);
      final response = await request.close().timeout(const Duration(minutes: 2));
      if (response.statusCode != HttpStatus.ok) {
        final code = response.statusCode;
        await response.drain<void>();
        throw StateError('Attachment download failed (HTTP $code).');
      }
      final iterator = StreamIterator<List<int>>(response);
      var current = <int>[];
      var position = 0;
      Future<Uint8List> readExact(int count) async {
        final output = BytesBuilder(copy: false);
        var collected = 0;
        while (collected < count) {
          if (position >= current.length) {
            if (!await iterator.moveNext()) {
              throw const FormatException('Encrypted attachment ended unexpectedly.');
            }
            current = iterator.current;
            position = 0;
          }
          final take = (count - collected).clamp(0, current.length - position).toInt();
          output.add(current.sublist(position, position + take));
          position += take;
          collected += take;
        }
        return output.takeBytes();
      }

      final prefix = await readExact(5);
      if (ascii.decode(prefix, allowInvalid: true) != 'MCBX2') {
        // Legacy files used one AES-GCM record rather than authenticated chunks.
        // They were historically small; keep compatibility while new files stream.
        final legacy = BytesBuilder(copy: false)..add(prefix);
        if (position < current.length) legacy.add(current.sublist(position));
        while (await iterator.moveNext()) {
          legacy.add(iterator.current);
        }
        final bytes = legacy.takeBytes();
        if (bytes.length < 28) throw StateError('Encrypted attachment is incomplete.');
        final clear = await _aes.decrypt(
          SecretBox(bytes.sublist(28), nonce: bytes.sublist(0, 12), mac: Mac(bytes.sublist(12, 28))),
          secretKey: SecretKey(keyBytes),
        );
        if (clear.length != expected) {
          throw const FormatException('Decrypted attachment length did not match its metadata.');
        }
        yield Uint8List.fromList(clear);
        return;
      }

      var total = 0;
      var chunkIndex = 0;
      while (total < expected) {
        final header = await readExact(4);
        final length = ByteData.sublistView(header).getUint32(0, Endian.big);
        if (length < 1 || length > _chunkBytes || length > expected - total) {
          throw const FormatException('Encrypted attachment chunk size is invalid.');
        }
        final nonce = await readExact(12);
        final mac = await readExact(16);
        final ciphertext = await readExact(length);
        final clear = await _aes.decrypt(
          SecretBox(ciphertext, nonce: nonce, mac: Mac(mac)),
          secretKey: SecretKey(keyBytes),
          aad: utf8.encode(_aad(attachmentId, chunkIndex++)),
        );
        if (clear.length != length) {
          throw const FormatException('Decrypted attachment chunk length is invalid.');
        }
        total += clear.length;
        yield Uint8List.fromList(clear);
      }
      if (position < current.length || await iterator.moveNext()) {
        throw const FormatException('Encrypted attachment contains unexpected trailing bytes.');
      }
    } finally {
      client.close(force: true);
    }
  }

  Future<Uint8List> downloadBytes(Map<String, dynamic> metadata) async {
    final path = metadata['storage_path'];
    final encodedKey = metadata['key'];
    final attachmentId = metadata['attachment_id'];
    if (path is! String || encodedKey is! String ||
        attachmentId is! String || attachmentId.isEmpty ||
        !path.endsWith('.mcbx') || path.split('/').length != 3 ||
        path.split('/').any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const FormatException('Encrypted attachment reference is invalid.');
    }
    final keyBytes = base64Url.decode(base64Url.normalize(encodedKey));
    if (keyBytes.length != 32) throw StateError('Attachment decryption key is invalid.');
    final downloaded = await BackendRetry.run(
      () => _client.storage.from(bucket).download(path),
    );
    final expected = (metadata['size'] as num?)?.toInt();
    if (expected == null || expected < 1 || expected > maxBytes) {
      throw const FormatException('Attachment size metadata is invalid.');
    }
    if (downloaded.length >= 5 &&
        ascii.decode(downloaded.sublist(0, 5), allowInvalid: true) == 'MCBX2') {
      var offset = 5;
      var index = 0;
      var total = 0;
      final output = BytesBuilder(copy: false);
      while (offset < downloaded.length) {
        if (downloaded.length - offset < 32) {
          throw const FormatException('Encrypted attachment chunk header is incomplete.');
        }
        final length = ByteData.sublistView(downloaded, offset, offset + 4).getUint32(0, Endian.big);
        offset += 4;
        if (length < 1 || length > _chunkBytes ||
            downloaded.length - offset < 28 + length) {
          throw const FormatException('Encrypted attachment chunk size is invalid.');
        }
        final nonce = downloaded.sublist(offset, offset + 12);
        offset += 12;
        final mac = downloaded.sublist(offset, offset + 16);
        offset += 16;
        final ciphertext = downloaded.sublist(offset, offset + length);
        offset += length;
        final clear = await _aes.decrypt(
          SecretBox(ciphertext, nonce: nonce, mac: Mac(mac)),
          secretKey: SecretKey(keyBytes),
          aad: utf8.encode(_aad(attachmentId, index++)),
        );
        total += clear.length;
        if (total > maxBytes) throw const FormatException('Attachment exceeds the allowed size.');
        output.add(clear);
      }
      if (total != expected) {
        throw const FormatException('Decrypted attachment length did not match its metadata.');
      }
      return output.takeBytes();
    }
    if (downloaded.length < 28) throw StateError('Encrypted attachment is incomplete.');
    final plain = await _aes.decrypt(
      SecretBox(
        downloaded.sublist(28),
        nonce: downloaded.sublist(0, 12),
        mac: Mac(downloaded.sublist(12, 28)),
      ),
      secretKey: SecretKey(keyBytes),
    );
    if (plain.length != expected) {
      throw const FormatException('Decrypted attachment length did not match its metadata.');
    }
    return Uint8List.fromList(plain);
  }

  Future<void> _writeEncryptedChunk(
    IOSink sink,
    List<int> clear,
    List<int> keyBytes,
    String attachmentId,
    int index, {
    required bool deterministicNonce,
  }) async {
    final List<int> nonce;
    if (deterministicNonce) {
      // The key is unique to one immutable local attachment. Binding the
      // nonce to the chunk index and plaintext digest reproduces ciphertext
      // on retry without reusing a nonce for changed chunk contents.
      nonce = await AttachmentRetryCrypto.deriveChunkNonce(
        keyBytes: keyBytes,
        attachmentId: attachmentId,
        chunkIndex: index,
        plaintextChunk: clear,
      );
    } else {
      nonce = List<int>.generate(12, (_) => Random.secure().nextInt(256));
    }
    final box = await _aes.encrypt(
      clear,
      secretKey: SecretKey(keyBytes),
      nonce: nonce,
      aad: utf8.encode(_aad(attachmentId, index)),
    );
    final header = ByteData(4)..setUint32(0, clear.length, Endian.big);
    sink.add(header.buffer.asUint8List());
    sink.add(box.nonce);
    sink.add(box.mac.bytes);
    sink.add(box.cipherText);
  }

  Future<File> download(Map<String, dynamic> metadata) async {
    final path = metadata['storage_path'];
    final encodedKey = metadata['key'];
    final attachmentId = metadata['attachment_id'];
    if (path is! String || encodedKey is! String ||
        attachmentId is! String || attachmentId.isEmpty ||
        !path.endsWith('.mcbx') || path.split('/').length != 3 ||
        path.split('/').any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const FormatException('Encrypted attachment reference is invalid.');
    }
    final keyBytes = base64Url.decode(base64Url.normalize(encodedKey));
    if (keyBytes.length != 32) throw StateError('Attachment decryption key is invalid.');
    final downloaded = await _client.storage.from(bucket).download(path);
    final directory = await getTemporaryDirectory();
    final safeName = (metadata['name'] as String? ?? 'attachment')
        .replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final file = File(
      '${directory.path}/mickey-cloud-${DateTime.now().microsecondsSinceEpoch}-$safeName',
    );

    if (downloaded.length >= 5 &&
        ascii.decode(downloaded.sublist(0, 5), allowInvalid: true) == 'MCBX2') {
      final sink = file.openWrite();
      var offset = 5;
      var index = 0;
      var total = 0;
      try {
        while (offset < downloaded.length) {
          if (downloaded.length - offset < 32) {
            throw const FormatException('Encrypted attachment chunk header is incomplete.');
          }
          final length = ByteData.sublistView(
            downloaded.sublist(offset, offset + 4),
          ).getUint32(0, Endian.big);
          offset += 4;
          if (length < 1 || length > _chunkBytes ||
              downloaded.length - offset < 28 + length) {
            throw const FormatException('Encrypted attachment chunk size is invalid.');
          }
          final nonce = downloaded.sublist(offset, offset + 12);
          offset += 12;
          final mac = downloaded.sublist(offset, offset + 16);
          offset += 16;
          final ciphertext = downloaded.sublist(offset, offset + length);
          offset += length;
          final clear = await _aes.decrypt(
            SecretBox(ciphertext, nonce: nonce, mac: Mac(mac)),
            secretKey: SecretKey(keyBytes),
            aad: utf8.encode(_aad(attachmentId, index++)),
          );
          total += clear.length;
          if (total > maxBytes) throw const FormatException('Attachment exceeds the allowed size.');
          sink.add(clear);
        }
        await sink.flush();
        await sink.close();
        final expected = (metadata['size'] as num?)?.toInt();
        if (expected == null || total != expected) {
          throw const FormatException('Decrypted attachment length did not match its metadata.');
        }
        return file;
      } catch (_) {
        await sink.close();
        if (await file.exists()) await file.delete();
        rethrow;
      }
    }

    // Backward compatibility for previously uploaded single-shot AES-GCM files.
    if (downloaded.length < 28) throw StateError('Encrypted attachment is incomplete.');
    try {
      final plain = await _aes.decrypt(
        SecretBox(
          downloaded.sublist(28),
          nonce: downloaded.sublist(0, 12),
          mac: Mac(downloaded.sublist(12, 28)),
        ),
        secretKey: SecretKey(keyBytes),
      );
      if (plain.length != (metadata['size'] as num?)?.toInt()) {
        throw const FormatException('Decrypted attachment length did not match its metadata.');
      }
      await file.writeAsBytes(plain, flush: true);
      return file;
    } catch (_) {
      if (await file.exists()) await file.delete();
      rethrow;
    }
  }

  static bool _sameBytes(List<int> left, List<int> right) {
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index++) {
      if (left[index] != right[index]) return false;
    }
    return true;
  }

  Future<void> delete(String storagePath) async {
    await BackendRetry.run(
      () => _client.storage.from(bucket).remove([storagePath]),
    );
  }
}
