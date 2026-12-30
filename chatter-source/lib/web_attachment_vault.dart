import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hive_ce/hive.dart';

/// Encrypted, chunked browser attachment storage. Hive CE uses IndexedDB on Web.
class WebAttachmentVault {
  static const int maxAttachmentBytes = 100 * 1024 * 1024;
  WebAttachmentVault._(this._userId, this._box, this._key);

  static final FlutterSecureStorage _secure = FlutterSecureStorage();
  static final AesGcm _cipher = AesGcm.with256bits();
  static final Map<String, Future<WebAttachmentVault>> _opening = {};

  final String _userId;
  final LazyBox<dynamic> _box;
  final SecretKey _key;

  static Future<WebAttachmentVault> open({required String userId}) {
    final safe = userId.toLowerCase().replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return _opening.putIfAbsent(safe, () => _open(safe));
  }

  static Future<void> clearForUser({required String userId}) async {
    final safe = userId.toLowerCase().replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final boxName = 'mickey_web_attachments_$safe';
    if (Hive.isBoxOpen(boxName)) await Hive.deleteBoxFromDisk(boxName);
    await _secure.delete(key: 'mickey.web.attach.key.$safe');
    _opening.remove(safe);
  }

  static Future<WebAttachmentVault> _open(String userId) async {
    final keyName = 'mickey.web.attach.key.$userId';
    final encoded = await _secure.read(key: keyName);
    final keyBytes = encoded == null
        ? List<int>.generate(32, (_) => Random.secure().nextInt(256))
        : base64Url.decode(base64Url.normalize(encoded));
    if (keyBytes.length != 32) throw StateError('Browser attachment key is invalid.');
    if (encoded == null) await _secure.write(key: keyName, value: base64UrlEncode(keyBytes));
    final boxName = 'mickey_web_attachments_$userId';
    final box = Hive.isBoxOpen(boxName)
        ? Hive.lazyBox<dynamic>(boxName)
        : await Hive.openLazyBox<dynamic>(boxName);
    return WebAttachmentVault._(userId, box, SecretKey(keyBytes));
  }

  String _aad(String id, int index) => 'mickey-web-attachment-v1:$_userId:$id:$index';

  Future<void> saveStream({
    required String id,
    required Stream<List<int>> bytes,
    required int expectedSize,
  }) async {
    if (id.isEmpty || expectedSize < 1 || expectedSize > maxAttachmentBytes) throw ArgumentError('Invalid attachment metadata or unsupported size.');
    final metaKey = '$id:meta';
    if (await _box.get(metaKey) != null) throw StateError('Attachment already exists.');
    var index = 0;
    var total = 0;
    final pending = <int>[];
    try {
      await for (final block in bytes) {
        var offset = 0;
        while (offset < block.length) {
          final take = (block.length - offset).clamp(0, 64 * 1024 - pending.length).toInt();
          pending.addAll(block.skip(offset).take(take));
          if (total + pending.length > expectedSize || total + pending.length > maxAttachmentBytes) {
            throw StateError('Received attachment exceeded its declared size or the 100 MB limit.');
          }
          offset += take;
          if (pending.length == 64 * 1024) {
            await _writeChunk(id, index++, pending);
            total += pending.length;
            pending.clear();
          }
        }
      }
      if (pending.isNotEmpty) {
        await _writeChunk(id, index++, pending);
        total += pending.length;
        pending.clear();
      }
      if (total != expectedSize) throw StateError('Received file length did not match its declaration.');
      await _box.put(metaKey, {'chunks': index, 'size': total});
    } catch (_) {
      for (var i = 0; i <= index; i++) { await _box.delete('$id:$i'); }
      await _box.delete(metaKey);
      rethrow;
    }
  }

  Future<void> saveBytes({required String id, required Uint8List bytes}) =>
      saveStream(id: id, bytes: Stream<List<int>>.value(bytes), expectedSize: bytes.length);

  Future<void> _writeChunk(String id, int index, List<int> clear) async {
    final nonce = List<int>.generate(12, (_) => Random.secure().nextInt(256));
    final box = await _cipher.encrypt(clear, secretKey: _key, nonce: nonce, aad: utf8.encode(_aad(id, index)));
    await _box.put('$id:$index', {
      'nonce': Uint8List.fromList(box.nonce),
      'mac': Uint8List.fromList(box.mac.bytes),
      'cipher': Uint8List.fromList(box.cipherText),
    });
  }

  Future<Uint8List> readBytes(String id) async {
    final meta = await _box.get('$id:meta');
    if (meta is! Map) throw StateError('This attachment is no longer available on this device.');
    final chunks = (meta['chunks'] as num).toInt();
    final output = BytesBuilder(copy: false);
    for (var i = 0; i < chunks; i++) {
      final item = await _box.get('$id:$i');
      if (item is! Map) throw StateError('Attachment data is incomplete.');
      final clear = await _cipher.decrypt(
        SecretBox(
          List<int>.from(item['cipher'] as List),
          nonce: List<int>.from(item['nonce'] as List),
          mac: Mac(List<int>.from(item['mac'] as List)),
        ),
        secretKey: _key,
        aad: utf8.encode(_aad(id, i)),
      );
      output.add(clear);
    }
    final bytes = output.takeBytes();
    if (bytes.length != (meta['size'] as num).toInt()) throw StateError('Attachment data failed its length check.');
    return bytes;
  }

  Future<void> delete(String id) async {
    final meta = await _box.get('$id:meta');
    if (meta is Map) {
      final count = (meta['chunks'] as num?)?.toInt() ?? 0;
      for (var i = 0; i < count; i++) { await _box.delete('$id:$i'); }
    }
    await _box.delete('$id:meta');
  }
}
