import 'chat_store.dart';
import 'native_chat_store_factory.dart'
    if (dart.library.html) 'web_chat_store_factory.dart' as platform;

Future<ChatStore> openPlatformChatStore({required String userId}) =>
    platform.openPlatformChatStore(userId: userId);
