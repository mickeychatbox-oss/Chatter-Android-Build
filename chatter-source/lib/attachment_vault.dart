import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

/// Keeps original attachment bytes encrypted in this device's app-private area.
/// The stored file is ciphertext; metadata is persisted inside the encrypted chat vault.
class AttachmentVault {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: false),
  );
  static const _keyName = 'mickey_chatbox.attachment_key.v1';
  static final _algorithm = AesGcm.with256bits();

  static Future<SecretKey> _key() async {
    final stored = await _storage.read(key: _keyName);
    if (stored != null) {
      final bytes = base64Url.decode(stored);
      if (bytes.length != 32) {
        throw StateError('Attachment encryption key is invalid. Existing files were left untouched.');
      }
      return SecretKey(bytes);
    }
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    await _storage.write(key: _keyName, value: base64UrlEncode(bytes));
    return SecretKey(bytes);
  }

  static Future<Map<String, dynamic>> save({
    required String sourcePath,
    required String fileName,
    required int originalSize,
    required String kind,
  }) async {
    final source = File(sourcePath);
    if (!await source.exists()) throw StateError('The selected file is no longer available.');
    if (await source.length() != originalSize) {
      throw StateError('The selected file changed while it was being prepared. Please select it again.');
    }
    final directory = await getApplicationSupportDirectory();
    final folder = Directory('${directory.path}/attachments');
    await folder.create(recursive: true);
    final id = '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}';
    final stored = File('${folder.path}/$id.mcbx');
    final key = await _key();
    final sink = stored.openWrite();
    sink.add(ascii.encode('MCB2'));
    var written = 0;
    try {
      await for (final block in source.openRead()) {
        var offset = 0;
        while (offset < block.length) {
          final end = (offset + 64 * 1024).clamp(0, block.length).toInt();
          final plain = block.sublist(offset, end);
          final box = await _algorithm.encrypt(plain, secretKey: key);
          final header = ByteData(4)..setUint32(0, plain.length, Endian.big);
          sink.add(header.buffer.asUint8List());
          sink.add(box.nonce);
          sink.add(box.mac.bytes);
          sink.add(box.cipherText);
          written += plain.length;
          offset = end;
        }
      }
      await sink.flush();
      await sink.close();
    } catch (_) {
      await sink.close();
      if (await stored.exists()) await stored.delete();
      rethrow;
    }
    if (written != originalSize) {
      if (await stored.exists()) await stored.delete();
      throw StateError('The file changed while it was being encrypted. Please select it again.');
    }
    return <String, dynamic>{
      'id': id,
      'name': fileName,
      'size': originalSize,
      'kind': kind,
      'path': stored.path,
    };
  }

  /// Encrypts a picked media stream directly into app-private storage.
  /// This deliberately avoids assuming Android Photo Picker / SAF items have
  /// a stable filesystem path: providers may expose only a temporary URI grant.
  static Future<Map<String, dynamic>> saveStream({
    required Stream<List<int>> sourceStream,
    required String fileName,
    required int originalSize,
    required String kind,
  }) async {
    if (originalSize < 1) {
      throw StateError('The selected attachment is empty or its size is unavailable.');
    }
    final directory = await getApplicationSupportDirectory();
    final folder = Directory('${directory.path}/attachments');
    await folder.create(recursive: true);
    final id = '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}';
    final stored = File('${folder.path}/$id.mcbx');
    final key = await _key();
    final sink = stored.openWrite();
    sink.add(ascii.encode('MCB2'));
    final pending = BytesBuilder(copy: false);
    var pendingLength = 0;
    var written = 0;

    Future<void> flushChunk() async {
      final plain = pending.takeBytes();
      pendingLength = 0;
      if (plain.isEmpty) return;
      final box = await _algorithm.encrypt(plain, secretKey: key);
      final header = ByteData(4)..setUint32(0, plain.length, Endian.big);
      sink.add(header.buffer.asUint8List());
      sink.add(box.nonce);
      sink.add(box.mac.bytes);
      sink.add(box.cipherText);
      written += plain.length;
    }

    try {
      await for (final block in sourceStream) {
        var offset = 0;
        while (offset < block.length) {
          final take = (64 * 1024 - pendingLength).clamp(1, block.length - offset).toInt();
          pending.add(block.sublist(offset, offset + take));
          pendingLength += take;
          offset += take;
          if (pendingLength == 64 * 1024) await flushChunk();
        }
      }
      if (pendingLength > 0) await flushChunk();
      await sink.flush();
      await sink.close();
    } catch (_) {
      await sink.close();
      if (await stored.exists()) await stored.delete();
      rethrow;
    }

    if (written != originalSize) {
      if (await stored.exists()) await stored.delete();
      throw StateError('The selected attachment was incomplete while being saved. Please select it again.');
    }
    return <String, dynamic>{
      'id': id,
      'name': fileName,
      'size': originalSize,
      'kind': kind,
      'path': stored.path,
    };
  }

  /// Rejects a decrypted copy whose byte count differs from the original.
  /// This detects complete encrypted chunks lost from the end of a truncated
  /// MCB2 file, which authenticated chunk decryption alone cannot detect.
  static void validateDecryptedSize(int actualSize, Object? expectedValue) {
    if (expectedValue == null) return; // Backward compatibility with old records.
    if (expectedValue is! num || expectedValue < 0) {
      throw StateError('Attachment size metadata is invalid.');
    }
    if (actualSize != expectedValue.toInt()) {
      throw StateError('The attachment is incomplete or damaged.');
    }
  }

  /// Streams plaintext from the encrypted local vault without creating an
  /// unencrypted temporary file. Each authenticated MCB2 chunk is yielded only
  /// after AES-GCM verification; legacy single-chunk records remain readable.
  static Stream<List<int>> decryptStream(Map<String, dynamic> attachment) async* {
    final sourcePath = attachment['source_path'];
    if (sourcePath is String && sourcePath.isNotEmpty) {
      final source = File(sourcePath);
      if (!await source.exists()) {
        throw StateError('The original attachment is no longer available. Select it again.');
      }
      final expected = (attachment['size'] as num?)?.toInt();
      if (expected != null && await source.length() != expected) {
        throw StateError('The original attachment changed after selection.');
      }
      var written = 0;
      await for (final block in source.openRead()) {
        written += block.length;
        yield block;
      }
      validateDecryptedSize(written, expected);
      return;
    }

    final rawPath = attachment['path'];
    if (rawPath is! String || rawPath.isEmpty) {
      throw StateError('The saved attachment has no local vault path.');
    }
    final input = await File(rawPath).open();
    var written = 0;
    try {
      final prefix = await input.read(4);
      final key = await _key();
      if (ascii.decode(prefix, allowInvalid: true) == 'MCB2') {
        while (await input.position() < await input.length()) {
          final header = await input.read(4);
          if (header.length != 4) throw const FormatException('Attachment chunk header is incomplete.');
          final length = ByteData.sublistView(Uint8List.fromList(header)).getUint32(0, Endian.big);
          if (length == 0 || length > 64 * 1024) throw const FormatException('Attachment chunk size is invalid.');
          final nonce = await input.read(12);
          final mac = await input.read(16);
          final cipherText = await input.read(length);
          if (nonce.length != 12 || mac.length != 16 || cipherText.length != length) {
            throw const FormatException('Attachment chunk is incomplete.');
          }
          final plain = await _algorithm.decrypt(
            SecretBox(cipherText, nonce: nonce, mac: Mac(mac)),
            secretKey: key,
          );
          written += plain.length;
          yield Uint8List.fromList(plain);
        }
      } else {
        final remaining = await input.read(await input.length() - await input.position());
        final all = <int>[...prefix, ...remaining];
        if (all.length < 28) throw StateError('This attachment is incomplete or damaged.');
        final plain = await _algorithm.decrypt(
          SecretBox(all.sublist(28), nonce: all.sublist(0, 12), mac: Mac(all.sublist(12, 28))),
          secretKey: key,
        );
        written = plain.length;
        yield Uint8List.fromList(plain);
      }
      validateDecryptedSize(written, attachment['size']);
    } finally {
      await input.close();
    }
  }

  static Future<File> decryptToTemporary(Map<String, dynamic> attachment) async {
    // New outgoing attachments keep the selected file's source reference
    // rather than duplicating its bytes in AttachmentVault. Create a disposable
    // temp copy only for APIs that require a filesystem path (preview/share).
    final sourcePath = attachment['source_path'];
    if (sourcePath is String && sourcePath.isNotEmpty) {
      final source = File(sourcePath);
      if (!await source.exists()) {
        throw StateError('The original attachment is no longer available on this device. Select it again.');
      }
      final directory = await getTemporaryDirectory();
      final safeName = (attachment['name'] as String? ?? 'attachment')
          .replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
      final output = File('${directory.path}/mickey-source-${DateTime.now().microsecondsSinceEpoch}-$safeName');
      final expected = (attachment['size'] as num?)?.toInt();
      if (expected != null && await source.length() != expected) {
        throw StateError('The original attachment changed after it was selected. Select it again.');
      }
      return source.copy(output.path);
    }
    final stored = File(attachment['path'] as String);
    final input = await stored.open();
    final directory = await getTemporaryDirectory();
    final safeName = (attachment['name'] as String).replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final output = File('${directory.path}/mickey-share-${DateTime.now().microsecondsSinceEpoch}-$safeName');
    final sink = output.openWrite();
    var sinkClosed = false;
    try {
      final prefix = await input.read(4);
      if (ascii.decode(prefix, allowInvalid: true) == 'MCB2') {
        while (await input.position() < await input.length()) {
          final lengthBytes = await input.read(4);
          if (lengthBytes.length != 4) throw const FormatException('Attachment chunk header is incomplete.');
          final length = ByteData.sublistView(Uint8List.fromList(lengthBytes)).getUint32(0, Endian.big);
          if (length == 0 || length > 64 * 1024) throw const FormatException('Attachment chunk size is invalid.');
          final nonce = await input.read(12);
          final mac = await input.read(16);
          final cipherText = await input.read(length);
          if (nonce.length != 12 || mac.length != 16 || cipherText.length != length) {
            throw const FormatException('Attachment chunk is incomplete.');
          }
          final plain = await _algorithm.decrypt(
            SecretBox(cipherText, nonce: nonce, mac: Mac(mac)),
            secretKey: await _key(),
          );
          sink.add(plain);
        }
      } else {
        final rest = await input.read(await input.length() - await input.position());
        final all = <int>[...prefix, ...rest];
        if (all.length < 28) throw StateError('This attachment is incomplete or damaged.');
        final plain = await _algorithm.decrypt(
          SecretBox(
            all.sublist(28),
            nonce: all.sublist(0, 12),
            mac: Mac(all.sublist(12, 28)),
          ),
          secretKey: await _key(),
        );
        sink.add(plain);
      }
      await sink.flush();
      await sink.close();
      sinkClosed = true;
      validateDecryptedSize(
        await output.length(),
        attachment['size'],
      );
      return output;
    } catch (_) {
      if (!sinkClosed) await sink.close();
      if (await output.exists()) await output.delete();
      rethrow;
    } finally {
      await input.close();
    }
  }

  /// Verifies the encrypted local copy can actually be decrypted. A file's
  /// existence alone is not enough: interrupted writes or key mismatches can
  /// leave a path that exists but can never render.
  static Future<bool> isReadable(Map<String, dynamic> attachment) async {
    File? temporary;
    try {
      final sourcePath = attachment['source_path'];
      if (sourcePath is String && sourcePath.isNotEmpty) {
        final source = File(sourcePath);
        if (!await source.exists()) return false;
        final expected = (attachment['size'] as num?)?.toInt();
        return expected == null || await source.length() == expected;
      }
      final rawPath = attachment['path'];
      if (rawPath is! String || rawPath.isEmpty) return false;
      final stored = File(rawPath);
      if (!await stored.exists() || await stored.length() == 0) return false;
      temporary = await decryptToTemporary(attachment);
      final expected = (attachment['size'] as num?)?.toInt();
      if (expected != null && await temporary.length() != expected) return false;
      return true;
    } catch (_) {
      return false;
    } finally {
      if (temporary != null) {
        try { if (await temporary.exists()) await temporary.delete(); } catch (_) {}
      }
    }
  }

  static Future<void> deleteStoredAttachment(Map<String, dynamic> attachment) async {
    final rawPath = attachment['path'];
    if (rawPath is! String || rawPath.isEmpty) return;
    final directory = await getApplicationSupportDirectory();
    final folder = Directory('${directory.path}/attachments');
    final target = File(rawPath);
    final normalizedFolder = folder.absolute.path;
    final normalizedTarget = target.absolute.path;
    if (!normalizedTarget.startsWith('$normalizedFolder/')) {
      throw StateError('Refusing to delete an attachment outside Chatter storage.');
    }
    if (await target.exists()) await target.delete();
  }

  static Future<void> clearAll() async {
    final directory = await getApplicationSupportDirectory();
    final folder = Directory('${directory.path}/attachments');
    if (await folder.exists()) await folder.delete(recursive: true);
    await _storage.delete(key: _keyName);
  }

  
}
