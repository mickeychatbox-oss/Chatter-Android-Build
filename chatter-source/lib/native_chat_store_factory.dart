import 'chat_store.dart';
import 'local_vault.dart';

Future<ChatStore> openPlatformChatStore({required String userId}) =>
    LocalVault.open(userId: userId);
