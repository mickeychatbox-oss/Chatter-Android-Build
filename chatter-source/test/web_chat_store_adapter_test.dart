import 'package:flutter_test/flutter_test.dart';
import 'package:chatter/chat_store.dart';
import 'package:chatter/web_chat_store_adapter.dart';
import 'package:chatter/web_chat_store_backend.dart';

class _MemoryEncryptedBackend implements EncryptedChatStoreBackend {
  _MemoryEncryptedBackend({List<String>? contacts, List<Map<String, dynamic>>? chats})
      : contacts = List<String>.from(contacts ?? const []),
        chats = (chats ?? const []).map((chat) => Map<String, dynamic>.from(chat)).toList();

  List<String> contacts;
  List<Map<String, dynamic>> chats;
  int writes = 0;

  @override
  Future<List<String>> loadContacts() async => List<String>.from(contacts);

  @override
  Future<List<Map<String, dynamic>>> loadChats() async =>
      chats.map((chat) => Map<String, dynamic>.from(chat)).toList();

  @override
  Future<void> saveContacts(List<String> value) async {
    writes++;
    contacts = List<String>.from(value);
  }

  @override
  Future<void> saveChats(List<Map<String, dynamic>> value) async {
    writes++;
    chats = value.map((chat) => Map<String, dynamic>.from(chat)).toList();
  }

  @override
  Future<void> replaceAll({
    required List<String> contacts,
    required List<Map<String, dynamic>> chats,
  }) async {
    writes++;
    this.contacts = List<String>.from(contacts);
    this.chats = chats.map((chat) => Map<String, dynamic>.from(chat)).toList();
  }

  @override
  Future<void> clearAllData() async {
    writes++;
    contacts.clear();
    chats.clear();
  }
}

void main() {
  group('BrowserChatStore adapter', () {
    test('preloads encrypted backend state for synchronous shell reads', () async {
      final backend = _MemoryEncryptedBackend(
        contacts: ['peer-1'],
        chats: [{'name': 'Alex', 'messages': ['hello']}],
      );
      final store = await BrowserChatStore.fromBackend(backend);

      expect(store, isA<ChatStore>());
      expect(store.loadContacts(), ['peer-1']);
      expect(store.loadChats().single['messages'], ['hello']);
    });

    test('returns defensive copies instead of exposing cached state', () async {
      final backend = _MemoryEncryptedBackend(
        contacts: ['peer-1'],
        chats: [{'name': 'Alex', 'messages': ['hello']}],
      );
      final store = await BrowserChatStore.fromBackend(backend);

      store.loadContacts().clear();
      store.loadChats().single['messages'].clear();

      expect(store.loadContacts(), ['peer-1']);
      expect(store.loadChats().single['messages'], ['hello']);
    });

    test('persists snapshots and keeps the synchronous view current', () async {
      final backend = _MemoryEncryptedBackend();
      final store = await BrowserChatStore.fromBackend(backend);
      final contacts = ['peer-2'];
      final chats = [{'name': 'Sam', 'messages': ['first']}];

      final contactsWrite = store.saveContacts(contacts);
      final chatsWrite = store.saveChats(chats);
      contacts.add('mutated-after-call');
      chats.single['messages'] = ['mutated-after-call'];
      await Future.wait([contactsWrite, chatsWrite]);

      expect(store.loadContacts(), ['peer-2']);
      expect(store.loadChats().single['messages'], ['first']);
      expect(backend.contacts, ['peer-2']);
      expect(backend.chats.single['messages'], ['first']);
      expect(backend.writes, 2);
    });

    test('replaceAll updates both datasets atomically at the adapter boundary', () async {
      final backend = _MemoryEncryptedBackend(contacts: ['old'], chats: [{'name': 'Old'}]);
      final store = await BrowserChatStore.fromBackend(backend);

      await store.replaceAll(
        contacts: ['new'],
        chats: [{'name': 'New', 'messages': ['restored']}],
      );

      expect(store.loadContacts(), ['new']);
      expect(store.loadChats().single['name'], 'New');
      expect(backend.contacts, ['new']);
      expect(backend.chats.single['messages'], ['restored']);
      expect(backend.writes, 1);
    });

    test('clearAllData waits for queued writes and clears the view', () async {
      final backend = _MemoryEncryptedBackend(contacts: ['peer'], chats: [{'name': 'Chat'}]);
      final store = await BrowserChatStore.fromBackend(backend);
      final pending = store.saveContacts(['queued']);
      await store.clearAllData();
      await pending;

      expect(store.loadContacts(), isEmpty);
      expect(store.loadChats(), isEmpty);
      expect(backend.contacts, isEmpty);
      expect(backend.chats, isEmpty);
    });
  });
}
