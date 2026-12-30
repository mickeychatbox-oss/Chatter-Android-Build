/// Platform-neutral contract for the private local conversation store.
abstract interface class ChatStore {
  List<String> loadContacts();
  List<Map<String, dynamic>> loadChats();
  Future<void> saveContacts(List<String> contacts);
  Future<void> saveChats(List<Map<String, dynamic>> chats);
  Future<void> replaceAll({required List<String> contacts, required List<Map<String, dynamic>> chats});
  Future<void> clearAllData();
}
