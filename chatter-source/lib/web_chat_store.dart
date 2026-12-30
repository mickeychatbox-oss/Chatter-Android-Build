import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'web_attachment_vault.dart';
import 'web_chat_store_backend.dart';

/// Browser-only encrypted chat cache. It is isolated from the native file vault:
/// browser data is scoped to this origin and can be lost when site data is cleared.
class WebChatStore implements EncryptedChatStoreBackend {
  WebChatStore._(this._userId, this._key);

  static const FlutterSecureStorage _storage = FlutterSecureStorage();
  static final AesGcm _cipher = AesGcm.with256bits();

  final String _userId;
  final SecretKey _key;
  String get userId => _userId;
  String get _dataName => 'mickey.web.v1.data.$_userId';

  // Serialize read-modify-encrypt-write transactions without retaining a second
  // decrypted copy of the user's entire message history in memory.
  Future<void> _writeQueue = Future<void>.value();
  bool _cleared = false;

  static Future<WebChatStore> open({required String userId}) async {
    if (userId.trim().isEmpty) throw ArgumentError.value(userId, 'userId');
    final safeId = userId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final keyName = 'mickey.web.v1.key.$safeId';
    final dataName = 'mickey.web.v1.data.$safeId';
    final storedKey = await _storage.read(key: keyName);
    final storedData = await _storage.read(key: dataName);
    if (storedKey == null && storedData != null) {
      throw StateError('Browser encryption key is missing. Existing chat data was not overwritten.');
    }
    final keyBytes = storedKey == null
        ? List<int>.generate(32, (_) => Random.secure().nextInt(256))
        : base64Url.decode(base64Url.normalize(storedKey));
    if (keyBytes.length != 32) {
      throw StateError('Browser encryption key is invalid. Existing chat data was not overwritten.');
    }
    if (storedKey == null) await _storage.write(key: keyName, value: base64UrlEncode(keyBytes));
    return WebChatStore._(safeId, SecretKey(keyBytes));
  }

  Future<Map<String, dynamic>> _read() async {
    if (_cleared) throw StateError('This browser chat store has been cleared.');
    final encoded = await _storage.read(key: _dataName);
    if (encoded == null) return {'contacts': <String>[], 'chats': <Map<String, dynamic>>[]};
    try {
      final value = Map<String, dynamic>.from(jsonDecode(encoded) as Map);
      final nonce = base64Url.decode(base64Url.normalize(value['nonce'] as String));
      final mac = base64Url.decode(base64Url.normalize(value['mac'] as String));
      final bytes = base64Url.decode(base64Url.normalize(value['ciphertext'] as String));
      final clear = await _cipher.decrypt(
        SecretBox(bytes, nonce: nonce, mac: Mac(mac)),
        secretKey: _key,
        aad: utf8.encode('mickey-web-local-v1:$_userId'),
      );
      final state = Map<String, dynamic>.from(jsonDecode(utf8.decode(clear)) as Map);
      final contacts = (state['contacts'] as List? ?? const []).cast<String>();
      final chats = (state['chats'] as List? ?? const [])
          .map((item) => Map<String, dynamic>.from(item as Map))
          .toList();
      return {'contacts': contacts, 'chats': chats};
    } catch (_) {
      throw StateError('Browser chat data could not be decrypted. Existing data was left untouched.');
    }
  }

  Future<void> _write(Map<String, dynamic> state) async {
    final nonce = List<int>.generate(12, (_) => Random.secure().nextInt(256));
    final box = await _cipher.encrypt(
      utf8.encode(jsonEncode(state)),
      secretKey: _key,
      nonce: nonce,
      aad: utf8.encode('mickey-web-local-v1:$_userId'),
    );
    await _storage.write(key: _dataName, value: jsonEncode({
      'nonce': base64UrlEncode(box.nonce),
      'mac': base64UrlEncode(box.mac.bytes),
      'ciphertext': base64UrlEncode(box.cipherText),
    }));
  }

  Future<T> _serialize<T>(Future<T> Function() operation) async {
    if (_cleared) throw StateError('This browser chat store has been cleared.');
    final completer = Completer<T>();
    final next = _writeQueue.then((_) async {
      try {
        completer.complete(await operation());
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    _writeQueue = next.catchError((Object _) {});
    return completer.future;
  }

  Future<List<String>> loadContacts() async =>
      List<String>.from((await _read())['contacts'] as List);

  Future<List<Map<String, dynamic>>> loadChats() async =>
      (await _read())['chats'] as List<Map<String, dynamic>>;

  Future<void> saveContacts(List<String> contacts) => _serialize(() async {
    final state = await _read();
    state['contacts'] = List<String>.from(contacts);
    await _write(state);
  });

  Future<void> saveChats(List<Map<String, dynamic>> chats) => _serialize(() async {
    final state = await _read();
    state['chats'] = chats.map((chat) => Map<String, dynamic>.from(chat)).toList();
    await _write(state);
  });

  Future<void> replaceAll({required List<String> contacts, required List<Map<String, dynamic>> chats}) =>
      _serialize(() => _write({
        'contacts': List<String>.from(contacts),
        'chats': chats.map((chat) => Map<String, dynamic>.from(chat)).toList(),
      }));

  Future<void> clearAllData() async {
    _cleared = true;
    await _writeQueue;
    await _storage.delete(key: _dataName);
    await WebAttachmentVault.clearForUser(userId: _userId);
  }
}
