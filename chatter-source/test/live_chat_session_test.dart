import 'package:flutter_test/flutter_test.dart';
import 'package:chatter/live_chat_session.dart';

void main() {
  group('LiveChatSession identifiers', () {
    test('direct-message topic is stable regardless of participant order', () {
      expect(
        LiveChatSession.topicFor('user-b', 'user-a'),
        LiveChatSession.topicFor('user-a', 'user-b'),
      );
    });

    test('direct-message topic keeps distinct account pairs separate', () {
      expect(
        LiveChatSession.topicFor('user-a', 'user-b'),
        isNot(LiveChatSession.topicFor('user-a', 'user-c')),
      );
    });

    test('message identifiers are UUID v4 values and unique', () {
      final ids = List.generate(1000, (_) => LiveChatSession.newMessageId());
      expect(ids.toSet(), hasLength(ids.length));
      for (final id in ids) {
        expect(
          id,
          matches(RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
          )),
        );
      }
    });
  });
}
