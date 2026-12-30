import 'dart:convert';

import 'chat_store.dart';
import 'web_chat_store.dart';
import 'web_chat_store_backend.dart';

List<Map<String, dynamic>> _copyChats(List<Map<String, dynamic>> chats) =>
    (jsonDecode(jsonEncode(chats)) as List)
        .map((chat) => Map<String, dynamic>.from(chat as Map))
        .toList();

/// Synchronous in-memory view required by the shared shell, with encrypted,
/// serialized browser persistence delegated to WebChatStore.
class BrowserChatStore implements ChatStore {
  BrowserChatStore._(this._store, this._contacts, this._chats);

  /// Allows deterministic backend tests without depending on browser APIs.
  static Future<BrowserChatStore> fromBackend(EncryptedChatStoreBackend store) async {
    final contacts = await store.loadContacts();
    final chats = await store.loadChats();
    return BrowserChatStore._(
      store,
      List<String>.from(contacts),
      _copyChats(chats),
    );
  }

  final EncryptedChatStoreBackend _store;
  List<String> _contacts;
  List<Map<String, dynamic>> _chats;
  Future<void> _writes = Future<void>.value();

  static Future<BrowserChatStore> open({required String userId}) async {
    final store = await WebChatStore.open(userId: userId);
    return fromBackend(store);
  }

  @override
  List<String> loadContacts() => List<String>.from(_contacts);

  @override
  List<Map<String, dynamic>> loadChats() =>
      _copyChats(_chats);

  Future<void> _enqueue(Future<void> Function() operation) {
    final next = _writes.then((_) => operation());
    _writes = next.catchError((Object _) {});
    return next;
  }

  @override
  Future<void> saveContacts(List<String> contacts) {
    _contacts = List<String>.from(contacts);
    final snapshot = List<String>.from(_contacts);
    return _enqueue(() => _store.saveContacts(snapshot));
  }

  @override
  Future<void> saveChats(List<Map<String, dynamic>> chats) {
    _chats = _copyChats(chats);
    final snapshot = _copyChats(_chats);
    return _enqueue(() => _store.saveChats(snapshot));
  }

  @override
  Future<void> replaceAll({
    required List<String> contacts,
    required List<Map<String, dynamic>> chats,
  }) {
    _contacts = List<String>.from(contacts);
    _chats = _copyChats(chats);
    final contactsSnapshot = List<String>.from(_contacts);
    final chatsSnapshot = _copyChats(_chats);
    return _enqueue(() => _store.replaceAll(
      contacts: contactsSnapshot,
      chats: chatsSnapshot,
    ));
  }

  @override
  Future<void> clearAllData() async {
    await _writes;
    _contacts.clear();
    _chats.clear();
    await _store.clearAllData();
  }
}
