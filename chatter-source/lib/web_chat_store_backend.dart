/// Contract for encrypted browser-local persistence used by the shared shell.
abstract interface class EncryptedChatStoreBackend {
  Future<List<String>> loadContacts();
  Future<List<Map<String, dynamic>>> loadChats();
  Future<void> saveContacts(List<String> contacts);
  Future<void> saveChats(List<Map<String, dynamic>> chats);
  Future<void> replaceAll({
    required List<String> contacts,
    required List<Map<String, dynamic>> chats,
  });
  Future<void> clearAllData();
}
