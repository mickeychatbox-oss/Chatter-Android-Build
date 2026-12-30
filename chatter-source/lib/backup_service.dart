import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

class ChatterBackupAttachment {
  const ChatterBackupAttachment({required this.id, required this.name, required this.kind, required this.bytes});
  final String id;
  final String name;
  final String kind;
  final Uint8List bytes;
}

class ChatterBackupData {
  const ChatterBackupData({required this.contacts, required this.chats, this.attachments = const <ChatterBackupAttachment>[]});
  final List<String> contacts;
  final List<Map<String, dynamic>> chats;
  final List<ChatterBackupAttachment> attachments;
}

class EncryptedBackupService {
  static const int _version = 2;
  static const int _legacyVersion = 1;
  static const int _iterations = 2;
  static const int _memoryKiB = 19 * 1024;
  static const int _parallelism = 1;
  static const int maxAttachmentBytes = 18 * 1024 * 1024;
  static const int maxBackupBytes = 30 * 1024 * 1024;
  static const String _aadText = 'chatter-encrypted-backup-v';
  static final AesGcm _cipher = AesGcm.with256bits();
  static final Argon2id _kdf = Argon2id(memory: _memoryKiB, parallelism: _parallelism, iterations: _iterations, hashLength: 32);

  static Future<Uint8List> encrypt({
    required List<String> contacts,
    required List<Map<String, dynamic>> chats,
    required String passphrase,
    List<ChatterBackupAttachment> attachments = const <ChatterBackupAttachment>[],
  }) async {
    _validatePassphrase(passphrase);
    var attachmentBytes = 0;
    final attachmentPayload = <Map<String, dynamic>>[];
    for (final attachment in attachments) {
      attachmentBytes += attachment.bytes.length;
      if (attachmentBytes > maxAttachmentBytes) {
        throw const FormatException('Attachments exceed the 18 MB backup safety limit. Back up larger files separately.');
      }
      attachmentPayload.add(<String, dynamic>{
        'id': attachment.id, 'name': attachment.name, 'kind': attachment.kind,
        'size': attachment.bytes.length, 'data': base64Encode(attachment.bytes),
      });
    }
    final plain = utf8.encode(jsonEncode(<String, dynamic>{
      'contacts': contacts, 'chats': chats, 'attachments': attachmentPayload,
      'exported_at': DateTime.now().toUtc().toIso8601String(),
    }));
    if (plain.length > maxAttachmentBytes * 2) {
      throw const FormatException('Backup data is too large to export.');
    }
    final random = Random.secure();
    final salt = Uint8List.fromList(List<int>.generate(16, (_) => random.nextInt(256)));
    final key = await _kdf.deriveKeyFromPassword(password: passphrase, nonce: salt);
    final box = await _cipher.encrypt(plain, secretKey: key, aad: utf8.encode('$_aadText$_version'));
    final envelope = <String, dynamic>{
      'format': 'chatter-encrypted-backup', 'version': _version, 'kdf': 'Argon2id',
      'memory_kib': _memoryKiB, 'iterations': _iterations, 'parallelism': _parallelism,
      'cipher': 'AES-256-GCM', 'salt': base64Encode(salt), 'nonce': base64Encode(box.nonce),
      'ciphertext': base64Encode(box.cipherText), 'mac': base64Encode(box.mac.bytes),
    };
    final result = Uint8List.fromList(utf8.encode(jsonEncode(envelope)));
    if (result.length > maxBackupBytes) throw const FormatException('Encrypted backup exceeds the 30 MB safety limit.');
    return result;
  }

  static Future<ChatterBackupData> decrypt({required Uint8List bytes, required String passphrase}) async {
    _validatePassphrase(passphrase);
    if (bytes.isEmpty || bytes.length > maxBackupBytes) throw const FormatException('Backup file is empty or too large.');
    final dynamic decoded;
    try { decoded = jsonDecode(utf8.decode(bytes)); }
    on FormatException { throw const FormatException('This is not a valid Chatter backup file.'); }
    if (decoded is! Map<String, dynamic>) throw const FormatException('Unsupported Chatter backup format.');
    final version = decoded['version'];
    if ((version != _version && version != _legacyVersion) ||
        decoded['format'] != 'chatter-encrypted-backup' || decoded['kdf'] != 'Argon2id' ||
        decoded['memory_kib'] != _memoryKiB || decoded['iterations'] != _iterations ||
        decoded['parallelism'] != _parallelism || decoded['cipher'] != 'AES-256-GCM') {
      throw const FormatException('Unsupported Chatter backup format.');
    }
    try {
      final salt = base64Decode(decoded['salt'] as String);
      final nonce = base64Decode(decoded['nonce'] as String);
      final ciphertext = base64Decode(decoded['ciphertext'] as String);
      final mac = base64Decode(decoded['mac'] as String);
      if (salt.length != 16 || nonce.length != 12 || mac.length != 16) throw const FormatException('Backup encryption metadata is invalid.');
      final key = await _kdf.deriveKeyFromPassword(password: passphrase, nonce: salt);
      final plaintext = await _cipher.decrypt(
        SecretBox(ciphertext, nonce: nonce, mac: Mac(mac)),
        secretKey: key,
        aad: utf8.encode(version == _legacyVersion ? 'chatter-encrypted-backup-v1' : '$_aadText$_version'),
      );
      final payload = jsonDecode(utf8.decode(plaintext));
      if (payload is! Map<String, dynamic> || payload['contacts'] is! List || payload['chats'] is! List) {
        throw const FormatException('Backup content is invalid.');
      }
      final rawContacts = payload['contacts'] as List;
      final rawChats = payload['chats'] as List;
      if (rawContacts.any((v) => v is! String) || rawChats.any((v) => v is! Map)) throw const FormatException('Backup content has invalid entries.');
      final contacts = rawContacts.cast<String>().toList();
      final chats = rawChats.map((v) => Map<String, dynamic>.from(v as Map)).toList();
      if (chats.any((chat) => chat['name'] is! String || (chat['preview'] != null && chat['preview'] is! String) ||
          chat['messages'] is! List || (chat['messages'] as List).any((message) => message is! String))) {
        throw const FormatException('Backup conversation data is invalid.');
      }
      final attachments = <ChatterBackupAttachment>[];
      final rawAttachments = payload['attachments'] ?? const <dynamic>[];
      if (rawAttachments is! List) throw const FormatException('Backup attachment list is invalid.');
      var total = 0;
      for (final raw in rawAttachments) {
        if (raw is! Map || raw['id'] is! String || raw['name'] is! String || raw['kind'] is! String ||
            raw['size'] is! int || raw['data'] is! String) throw const FormatException('Backup attachment metadata is invalid.');
        final data = base64Decode(raw['data'] as String);
        if (data.length != raw['size']) throw const FormatException('A backup attachment is incomplete.');
        total += data.length;
        if (total > maxAttachmentBytes) throw const FormatException('Backup attachments exceed the safety limit.');
        attachments.add(ChatterBackupAttachment(
          id: raw['id'] as String, name: raw['name'] as String, kind: raw['kind'] as String,
          bytes: Uint8List.fromList(data),
        ));
      }
      return ChatterBackupData(contacts: contacts, chats: chats, attachments: attachments);
    } on SecretBoxAuthenticationError {
      throw const FormatException('The passphrase is incorrect or the backup file was modified.');
    } on FormatException { rethrow; }
    catch (_) { throw const FormatException('The passphrase is incorrect or the backup file is damaged.'); }
  }

  static void _validatePassphrase(String value) {
    if (value.trim().length < 12) throw const FormatException('Use a backup passphrase with at least 12 characters.');
  }
}
