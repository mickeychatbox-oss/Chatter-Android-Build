import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:path_provider/path_provider.dart';

import 'chat_store.dart';

class LocalVault implements ChatStore {
  LocalVault._(this._box, this._boxName, this._keyName);

  static String _boxNameFor(String userId) => 'chatter_private_v1_${userId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_')}';
  static String _keyNameFor(String userId) => 'chatter.local.v1.database_key.${userId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_')}';
  static const FlutterSecureStorage _secureStorage = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: false),
  );
  late Box<String> _box;
  final String _boxName;
  final String _keyName;

  static Future<LocalVault> open({required String userId}) async {
    if (userId.trim().isEmpty) throw ArgumentError.value(userId, 'userId', 'must not be empty');
    final boxName = _boxNameFor(userId);
    final keyName = _keyNameFor(userId);
    final directory = await getApplicationSupportDirectory();
    Hive.init(directory.path);
    final stored = await _secureStorage.read(key: keyName);
    late final Uint8List key;
    if (stored == null) {
      final existingDatabase = File('${directory.path}/$boxName.hive');
      if (await existingDatabase.exists()) {
        throw StateError('The encryption key is missing while an existing database is present. Chatter refused to replace the key or overwrite your data.');
      }
      final random = Random.secure();
      key = Uint8List.fromList(
        List<int>.generate(32, (_) => random.nextInt(256)),
      );
      await _secureStorage.write(key: keyName, value: base64UrlEncode(key));
    } else {
      try {
        key = Uint8List.fromList(base64Url.decode(stored));
      } on FormatException {
        throw StateError('The local database key cannot be decoded. Existing data was left untouched.');
      }
      if (key.length != 32) {
        throw StateError('The local database key has an invalid length. Existing data was left untouched.');
      }
    }
    final box = await Hive.openBox<String>(
      boxName,
      encryptionCipher: HiveAesCipher(key),
    );
    return LocalVault._(box, boxName, keyName);
  }

  @override
  List<String> loadContacts() {
    final raw = _box.get('contacts');
    if (raw == null) return <String>[];
    final decoded = jsonDecode(raw);
    if (decoded is! List) throw const FormatException('Contacts data is invalid.');
    return decoded.cast<String>();
  }

  @override
  List<Map<String, dynamic>> loadChats() {
    final raw = _box.get('chats');
    if (raw == null) return <Map<String, dynamic>>[];
    final decoded = jsonDecode(raw);
    if (decoded is! List) throw const FormatException('Chats data is invalid.');
    return decoded.map((value) => Map<String, dynamic>.from(value as Map)).toList();
  }

  @override
  Future<void> saveContacts(List<String> contacts) async {
    await _box.put('contacts', jsonEncode(contacts));
    await _box.flush();
  }

  @override
  Future<void> saveChats(List<Map<String, dynamic>> chats) async {
    await _box.put('chats', jsonEncode(chats));
    await _box.flush();
  }

  @override
  Future<void> replaceAll({required List<String> contacts, required List<Map<String, dynamic>> chats}) async {
    await _box.putAll({
      'contacts': jsonEncode(contacts),
      'chats': jsonEncode(chats),
    });
    await _box.flush();
  }

  @override
  Future<void> clearAllData() async {
    // Delete the encrypted database file; clearing records alone may leave old pages.
    await _box.close();
    await Hive.deleteBoxFromDisk(_boxName);
    await _secureStorage.delete(key: _keyName);
    final random = Random.secure();
    final key = Uint8List.fromList(
      List<int>.generate(32, (_) => random.nextInt(256)),
    );
    await _secureStorage.write(key: _keyName, value: base64UrlEncode(key));
    _box = await Hive.openBox<String>(
      _boxName,
      encryptionCipher: HiveAesCipher(key),
    );
  }

  Future<void> close() => _box.close();
}

class MemoryChatStore implements ChatStore {
  List<String> _contacts = <String>[];
  List<Map<String, dynamic>> _chats = <Map<String, dynamic>>[];

  @override
  List<String> loadContacts() => List<String>.from(_contacts);

  @override
  List<Map<String, dynamic>> loadChats() =>
      _chats.map((chat) => Map<String, dynamic>.from(chat)).toList();

  @override
  Future<void> saveContacts(List<String> contacts) async {
    _contacts = List<String>.from(contacts);
  }

  @override
  Future<void> saveChats(List<Map<String, dynamic>> chats) async {
    _chats = chats.map((chat) => Map<String, dynamic>.from(chat)).toList();
  }

  @override
  Future<void> replaceAll({required List<String> contacts, required List<Map<String, dynamic>> chats}) async {
    _contacts = List<String>.from(contacts);
    _chats = chats.map((chat) => Map<String, dynamic>.from(chat)).toList();
  }

  @override
  Future<void> clearAllData() async {
    _contacts.clear();
    _chats.clear();
  }
}
