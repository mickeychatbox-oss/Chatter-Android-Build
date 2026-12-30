import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:chatter/backup_service.dart';

void main() {
  test('encrypted backup restores contacts and conversations', () async {
    final bytes = await EncryptedBackupService.encrypt(
      contacts: <String>['Mina'],
      chats: <Map<String, dynamic>>[
        <String, dynamic>{
          'name': 'Mina',
          'preview': 'private text',
          'messages': <String>['private text'],
        },
      ],
      passphrase: 'correct horse battery staple',
    );

    expect(utf8.decode(bytes), isNot(contains('private text')));

    final restored = await EncryptedBackupService.decrypt(
      bytes: bytes,
      passphrase: 'correct horse battery staple',
    );
    expect(restored.contacts, <String>['Mina']);
    expect(restored.chats.single['name'], 'Mina');
    expect(restored.chats.single['messages'], <String>['private text']);
  });

  test('wrong passphrase is rejected', () async {
    final bytes = await EncryptedBackupService.encrypt(
      contacts: <String>['Nina'],
      chats: <Map<String, dynamic>>[],
      passphrase: 'correct horse battery staple',
    );

    await expectLater(
      EncryptedBackupService.decrypt(
        bytes: bytes,
        passphrase: 'incorrect horse battery staple',
      ),
      throwsA(isA<FormatException>()),
    );
  });

  test('modified backup ciphertext is rejected', () async {
    final original = await EncryptedBackupService.encrypt(
      contacts: <String>['Ari'],
      chats: <Map<String, dynamic>>[],
      passphrase: 'correct horse battery staple',
    );
    final envelope = jsonDecode(utf8.decode(original)) as Map<String, dynamic>;
    final ciphertext = base64Decode(envelope['ciphertext'] as String);
    ciphertext[0] ^= 1;
    envelope['ciphertext'] = base64Encode(ciphertext);
    final modified = Uint8List.fromList(utf8.encode(jsonEncode(envelope)));
    await expectLater(
      EncryptedBackupService.decrypt(
        bytes: modified,
        passphrase: 'correct horse battery staple',
      ),
      throwsA(isA<FormatException>()),
    );
  });
  test('weak passphrases are rejected', () async {
    await expectLater(
      EncryptedBackupService.encrypt(
        contacts: <String>[],
        chats: <Map<String, dynamic>>[],
        passphrase: 'short',
      ),
      throwsA(isA<FormatException>()),
    );
  });
  test('encrypted backup round-trips attachment bytes and metadata', () async {
    final original = Uint8List.fromList(List<int>.generate(4096, (index) => index % 251));
    final bytes = await EncryptedBackupService.encrypt(
      contacts: <String>['Mina'],
      chats: <Map<String, dynamic>>[
        <String, dynamic>{
          'name': 'Mina',
          'preview': '📎 photo.jpg',
          'messages': <String>[
            '@mickey-attachment:{"id":"attachment-1","name":"photo.jpg","size":4096,"kind":"photo","path":"/private/source/photo.mcbx"}',
          ],
        },
      ],
      attachments: <ChatterBackupAttachment>[
        ChatterBackupAttachment(
          id: 'attachment-1',
          name: 'photo.jpg',
          kind: 'photo',
          bytes: original,
        ),
      ],
      passphrase: 'correct horse battery staple',
    );

    expect(utf8.decode(bytes), isNot(contains('photo.jpg')));
    final restored = await EncryptedBackupService.decrypt(
      bytes: bytes,
      passphrase: 'correct horse battery staple',
    );
    expect(restored.attachments, hasLength(1));
    expect(restored.attachments.single.name, 'photo.jpg');
    expect(restored.attachments.single.kind, 'photo');
    expect(restored.attachments.single.bytes, original);
    expect(restored.chats.single['messages'], hasLength(1));
  });

  test('attachment size cap is enforced before encryption', () async {
    final tooLarge = Uint8List(EncryptedBackupService.maxAttachmentBytes + 1);
    await expectLater(
      EncryptedBackupService.encrypt(
        contacts: <String>[],
        chats: <Map<String, dynamic>>[],
        attachments: <ChatterBackupAttachment>[
          ChatterBackupAttachment(id: 'large', name: 'large.bin', kind: 'file', bytes: tooLarge),
        ],
        passphrase: 'correct horse battery staple',
      ),
      throwsA(isA<FormatException>()),
    );
  });

}
