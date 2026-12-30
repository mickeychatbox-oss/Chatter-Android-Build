import 'chat_store.dart';
import 'web_chat_store_adapter.dart';

Future<ChatStore> openPlatformChatStore({required String userId}) =>
    BrowserChatStore.open(userId: userId);
