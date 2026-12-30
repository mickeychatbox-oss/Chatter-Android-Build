import 'package:flutter_test/flutter_test.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:chatter/local_vault.dart';
import 'package:chatter/main.dart';

void main() {
  testWidgets('primary screens remain usable on narrow displays with enlarged text', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = MemoryChatStore();
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(
          size: const Size(320, 640),
          textScaler: const TextScaler.linear(1.8),
        ),
        child: ChatterApp(store: store),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Contacts'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Privacy'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('Mickey Chatbox opens with its primary navigation', (tester) async {
    await tester.pumpWidget(ChatterApp(store: MemoryChatStore()));
    await tester.pumpAndSettle();

    expect(find.text('Mickey Chatbox'), findsOneWidget);
    expect(find.text('Chats'), findsOneWidget);
    expect(find.text('Contacts'), findsOneWidget);
    expect(find.text('Privacy'), findsOneWidget);
    expect(find.text('Your space to talk.'), findsOneWidget);
  });

  testWidgets('navigation switches between empty sections', (tester) async {
    await tester.pumpWidget(ChatterApp(store: MemoryChatStore()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Contacts'));
    await tester.pumpAndSettle();
    expect(find.text('Your people, your choice.'), findsOneWidget);

    await tester.tap(find.text('Privacy'));
    await tester.pumpAndSettle();
    expect(find.text('Privacy comes first'), findsOneWidget);
  });

  testWidgets('contacts and messages survive an app restart', (tester) async {
    final store = MemoryChatStore();
    await store.saveContacts(<String>['Mina']);
    await tester.pumpWidget(ChatterApp(store: store));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Contacts'));
    await tester.pumpAndSettle();
    await tester.tap(find.byWidgetPredicate((widget) => widget is Text && widget.data == 'Mina' && widget.style == null));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'hello from Chatter');
    await tester.tap(find.byKey(const ValueKey('send-message')));
    await tester.pumpAndSettle();

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.pumpWidget(ChatterApp(store: store));
    await tester.pumpAndSettle();

    expect(find.text('Mina'), findsNWidgets(2)); // Contact shortcut and chat-list entry are both expected.
    expect(find.text('hello from Chatter'), findsOneWidget);
    expect(store.loadContacts(), contains('Mina'));
    expect(store.loadChats().single['messages'], contains('hello from Chatter'));
  });
  testWidgets('chat search finds saved contacts even when no conversations exist', (tester) async {
    final store = MemoryChatStore();
    await store.saveContacts(<String>['Mina']);
    await tester.pumpWidget(ChatterApp(store: store));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('chat-search-top')), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsNothing);
    await tester.enterText(find.byKey(const ValueKey('chat-search-top')), 'Min');
    await tester.pumpAndSettle();

    expect(find.text('CONTACTS'), findsOneWidget);
    expect(find.text('Mina'), findsOneWidget);
    await tester.tap(find.text('Mina').last);
    await tester.pumpAndSettle();
    expect(find.text('Mina'), findsOneWidget);
    expect(store.loadChats().single['name'], 'Mina');
  });

  testWidgets('permissions are available from the app menu', (tester) async {
    await tester.pumpWidget(ChatterApp(store: MemoryChatStore()));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Open navigation menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Permissions').first);
    // The permissions page contains an indeterminate loading bar while Android
    // permission futures resolve; pump the route transition without waiting
    // for that animation to become idle.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.textContaining('Choose which device features Chatter can use.'), findsOneWidget);
    expect(find.text('Photos'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Microphone'),
      240,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('Microphone'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Files and device storage'),
      240,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('Files and device storage'), findsOneWidget);
  });

  testWidgets('finding Chatter users requires an authenticated account', (tester) async {
    await tester.pumpWidget(ChatterApp(store: MemoryChatStore()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('New chat'));
    await tester.pumpAndSettle();

    expect(find.text('Sign in to search Chatter users.'), findsOneWidget);
    expect(find.text('Add a Chatter user'), findsNothing);
  });

  testWidgets('chat search filters by contact name and message preview', (tester) async {
    final store = MemoryChatStore();
    await store.saveChats(<Map<String, dynamic>>[
      <String, dynamic>{'name': 'Nina', 'preview': 'See you soon', 'messages': <String>['old message from last week', 'See you soon']},
      <String, dynamic>{'name': 'Mina', 'preview': 'Lunch tomorrow', 'messages': <String>['Lunch tomorrow']},
    ]);
    await tester.pumpWidget(ChatterApp(store: store));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const ValueKey('chat-search-top')), 'old message from last week');
    await tester.pumpAndSettle();
    expect(find.text('Nina'), findsOneWidget);
    expect(find.text('Mina'), findsNothing);
  });



  testWidgets('long-press editing updates a message and chat preview', (tester) async {
    final store = MemoryChatStore();
    await store.saveChats(<Map<String, dynamic>>[
      <String, dynamic>{'name': 'Nina', 'preview': 'before edit', 'messages': <String>['before edit']},
    ]);
    await tester.pumpWidget(ChatterApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Nina'));
    await tester.pumpAndSettle();

    await tester.longPress(find.text('before edit'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit on this device'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'after edit');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(store.loadChats().single['messages'], <String>['after edit']);
    expect(store.loadChats().single['preview'], 'after edit');
  });

  testWidgets('swiping a message deletes it and undo restores it', (tester) async {
    final store = MemoryChatStore();
    await store.saveChats(<Map<String, dynamic>>[
      <String, dynamic>{'name': 'Nina', 'preview': 'second message', 'messages': <String>['first message', 'second message']},
    ]);
    await tester.pumpWidget(ChatterApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Nina'));
    await tester.pumpAndSettle();

    await tester.drag(find.text('second message'), const Offset(-750, 0));
    await tester.pumpAndSettle();
    expect(find.text('Delete this message?'), findsOneWidget);
    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();
    expect(store.loadChats().single['messages'], <String>['first message']);
    expect(store.loadChats().single['preview'], 'first message');

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(store.loadChats().single['messages'], <String>['first message', 'second message']);
    expect(store.loadChats().single['preview'], 'second message');
  });


  testWidgets('deleting the final message resets the chat preview and can be undone', (tester) async {
    final store = MemoryChatStore();
    await store.saveChats(<Map<String, dynamic>>[
      <String, dynamic>{'name': 'Nina', 'preview': 'only message', 'messages': <String>['only message']},
    ]);
    await tester.pumpWidget(ChatterApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Nina'));
    await tester.pumpAndSettle();

    await tester.drag(find.text('only message'), const Offset(-750, 0));
    await tester.pumpAndSettle();
    expect(find.text('Delete this message?'), findsOneWidget);
    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();
    expect(store.loadChats().single['messages'], isEmpty);
    expect(store.loadChats().single['preview'], 'Start a conversation');

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(store.loadChats().single['messages'], <String>['only message']);
    expect(store.loadChats().single['preview'], 'only message');
  });

  testWidgets('user can delete an individual conversation', (tester) async {
    final store = MemoryChatStore();
    await store.saveChats(<Map<String, dynamic>>[
      <String, dynamic>{'name': 'Nina', 'preview': 'old message', 'messages': <String>['old message']},
    ]);
    await tester.pumpWidget(ChatterApp(store: store));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Conversation options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete conversation'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();

    expect(store.loadChats(), isEmpty);
    expect(find.text('Your space to talk.'), findsOneWidget);
  });


  testWidgets('renaming a contact updates its existing conversation', (tester) async {
    final store = MemoryChatStore();
    await store.saveContacts(<String>['Nina']);
    await store.saveChats(<Map<String, dynamic>>[
      <String, dynamic>{'name': 'Nina', 'preview': 'keep this chat', 'messages': <String>['keep this chat']},
    ]);
    await tester.pumpWidget(ChatterApp(store: store));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Contacts'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Contact options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename contact'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Nina Park');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(store.loadContacts(), <String>['Nina Park']);
    expect(store.loadChats().single['name'], 'Nina Park');
    expect(store.loadChats().single['messages'], <String>['keep this chat']);
  });

  testWidgets('renaming a contact rejects duplicate names', (tester) async {
    final store = MemoryChatStore();
    await store.saveContacts(<String>['Nina', 'Mina']);
    await tester.pumpWidget(ChatterApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Contacts'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Contact options').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename contact'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Mina');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(store.loadContacts(), <String>['Nina', 'Mina']);
  });

  testWidgets('removing a contact preserves its conversation', (tester) async {
    final store = MemoryChatStore();
    await store.saveContacts(<String>['Nina']);
    await store.saveChats(<Map<String, dynamic>>[
      <String, dynamic>{'name': 'Nina', 'preview': 'keep this chat', 'messages': <String>['keep this chat']},
    ]);
    await tester.pumpWidget(ChatterApp(store: store));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Contacts'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Contact options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove contact'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove').last);
    await tester.pumpAndSettle();

    expect(store.loadContacts(), isEmpty);
    expect(store.loadChats().single['name'], 'Nina');
  });


  testWidgets('unfinished message drafts survive an app restart', (tester) async {
    final store = MemoryChatStore();
    await store.saveChats(<Map<String, dynamic>>[
      <String, dynamic>{'name': 'Nina', 'preview': 'Hello', 'messages': <String>['Hello']},
    ]);
    await tester.pumpWidget(ChatterApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Nina'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).last, 'finish this later');
    await tester.pumpAndSettle();
    expect(store.loadChats().single['draft'], 'finish this later');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.pumpWidget(ChatterApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Nina'));
    await tester.pumpAndSettle();

    final composer = tester.widget<TextField>(find.byType(TextField).last);
    expect(composer.controller!.text, 'finish this later');
  });


  testWidgets('chat nickname is saved and shown after reopening', (tester) async {
    final store = MemoryChatStore();
    await store.saveChats(<Map<String, dynamic>>[
      <String, dynamic>{'name': 'Nina', 'preview': 'hello', 'messages': <String>['hello']},
    ]);
    await tester.pumpWidget(ChatterApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Nina'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Chat options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Set nickname'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Bestie');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.text('Bestie'), findsOneWidget);
    expect(store.loadChats().single['nickname'], 'Bestie');

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Bestie'), findsOneWidget);
  });

  testWidgets('fenced code messages keep formatting and show a copy action below each block', (tester) async {
    final store = MemoryChatStore();
    const code = 'void main() {\n  print("hello");\n}';
    await store.saveChats(<Map<String, dynamic>>[
      <String, dynamic>{'name': 'Nina', 'preview': 'Example', 'messages': <String>['Here is code:\n```dart\n$code\n```']},
    ]);
    await tester.pumpWidget(ChatterApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Nina'));
    await tester.pumpAndSettle();
    expect(find.text('dart'), findsOneWidget);
    expect(find.text('Copy code'), findsOneWidget);
    final codeText = tester.widget<SelectableText>(find.byWidgetPredicate((widget) => widget is SelectableText && widget.data == code));
    expect(codeText.style?.fontFamily, 'monospace');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') return null;
      return null;
    });
    await tester.tap(find.text('Copy code'));
    await tester.pumpAndSettle();
    expect(find.text('Code copied.'), findsOneWidget);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });
  testWidgets('long messages have no application character cap and persist', (tester) async {
    final store = MemoryChatStore();
    await store.saveChats(<Map<String, dynamic>>[
      <String, dynamic>{'name': 'Nina', 'preview': 'Start a conversation', 'messages': <String>[]},
    ]);
    await tester.pumpWidget(ChatterApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Nina'));
    await tester.pumpAndSettle();

    final longMessage = List<String>.filled(1200, 'long message segment').join(' ');
    await tester.enterText(find.byType(TextField).last, longMessage);
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pumpAndSettle();

    expect(store.loadChats().single['messages'], <String>[longMessage]);
    expect(store.loadChats().single['preview'], longMessage);
  });

  testWidgets('user can delete all local contacts and chat history', (tester) async {
    final store = MemoryChatStore();
    await store.saveContacts(<String>['Nina']);
    await store.saveChats(<Map<String, dynamic>>[
      <String, dynamic>{'name': 'Nina', 'preview': 'old message', 'messages': <String>['old message']},
    ]);
    await tester.pumpWidget(ChatterApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Privacy'));
    await tester.pumpAndSettle();
    expect(find.text('Privacy comes first'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Delete local data'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, 'Delete local data'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete data'));
    await tester.pumpAndSettle();
    expect(store.loadContacts(), isEmpty);
    expect(store.loadChats(), isEmpty);
    expect(find.text('Find a friend'), findsOneWidget);
    expect(find.text('Your space to talk.'), findsOneWidget);
  });
}

