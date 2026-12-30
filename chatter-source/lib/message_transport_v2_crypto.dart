import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Device-scoped X25519 identity and v2 envelope encryption.
/// Each recipient installation gets a separately wrapped ciphertext.
class MessageTransportV2Crypto {
  MessageTransportV2Crypto._({
    required this.userId,
    required this.deviceId,
    required this.platform,
    required this.publicKey,
    required SimpleKeyPair keyPair,
  }) : _keyPair = keyPair;

  static const FlutterSecureStorage _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: false),
  );
  static final X25519 _x25519 = X25519();
  static final AesGcm _aes = AesGcm.with256bits();
  static final Hkdf _hkdf = Hkdf(
    hmac: Hmac.sha256(),
    outputLength: 32,
  );

  final String userId;
  final String deviceId;
  final String platform;
  final String publicKey;
  final SimpleKeyPair _keyPair;

  static String _encode(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');
  static List<int> _decode(String value) =>
      base64Url.decode(base64Url.normalize(value));

  static String _newId() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  static Future<MessageTransportV2Crypto> open({
    required SupabaseClient client,
    required String platform,
  }) async {
    final userId = client.auth.currentUser?.id;
    if (userId == null) throw StateError('Sign in before creating a device key.');
    if (!const {'android', 'ios', 'web', 'other'}.contains(platform)) {
      throw ArgumentError.value(platform, 'platform');
    }
    final deviceStorageKey = 'chatter.transport.v2.device_id.$userId';
    final privateStorageKey = 'chatter.transport.v2.private.$userId';
    final publicStorageKey = 'chatter.transport.v2.public.$userId';
    var deviceId = await _storage.read(key: deviceStorageKey);
    final privateStored = await _storage.read(key: privateStorageKey);
    final publicStored = await _storage.read(key: publicStorageKey);

    if (deviceId == null) {
      deviceId = _newId();
      await _storage.write(key: deviceStorageKey, value: deviceId);
    }

    late final SimpleKeyPair keyPair;
    late final String publicEncoded;
    if (privateStored == null && publicStored == null) {
      keyPair = await _x25519.newKeyPair();
      final privateBytes = await keyPair.extractPrivateKeyBytes();
      publicEncoded = _encode((await keyPair.extractPublicKey()).bytes);
      await _storage.write(key: privateStorageKey, value: _encode(privateBytes));
      await _storage.write(key: publicStorageKey, value: publicEncoded);
    } else if (privateStored != null && publicStored != null) {
      keyPair = await _x25519.newKeyPairFromSeed(_decode(privateStored));
      publicEncoded = _encode((await keyPair.extractPublicKey()).bytes);
      if (publicEncoded != publicStored) {
        throw StateError('The saved v2 device key is inconsistent; it was not replaced.');
      }
    } else {
      throw StateError('The saved v2 device identity is incomplete; key replacement was refused.');
    }

    return MessageTransportV2Crypto._(
      userId: userId,
      deviceId: deviceId,
      platform: platform,
      publicKey: publicEncoded,
      keyPair: keyPair,
    );
  }

  Future<void> _pinRecipientKey(String recipientId, String recipientDeviceId,
      String encodedPublicKey) async {
    final key = 'chatter.transport.v2.peer.$userId.$recipientId.$recipientDeviceId';
    final existing = await _storage.read(key: key);
    if (existing != null && existing != encodedPublicKey) {
      throw StateError('Recipient device key changed. Verify the contact before continuing.');
    }
    if (existing == null) {
      await _storage.write(key: key, value: encodedPublicKey);
    }
  }

  List<int> _context({
    required String messageId,
    required String senderId,
    required String recipientId,
    required String recipientDeviceId,
  }) => utf8.encode(
      'MickeyChatbox transport v2|$senderId|$recipientId|$messageId|$recipientDeviceId');

  Future<SecretKey> _derive({
    required SecretKey shared,
    required String messageId,
    required String senderId,
    required String recipientId,
    required String recipientDeviceId,
  }) {
    final context = _context(
      messageId: messageId,
      senderId: senderId,
      recipientId: recipientId,
      recipientDeviceId: recipientDeviceId,
    );
    return _hkdf.deriveKey(
      secretKey: shared,
      nonce: context,
      info: utf8.encode('Chatter E2EE envelope key v2'),
    );
  }

  Future<Map<String, dynamic>> encryptEnvelope({
    required String messageId,
    required String recipientId,
    required String recipientDeviceId,
    required String recipientPublicKey,
    required String plaintext,
    Map<String, dynamic>? metadata,
  }) async {
    await _pinRecipientKey(recipientId, recipientDeviceId, recipientPublicKey);
    final ephemeral = await _x25519.newKeyPair();
    final remote = SimplePublicKey(
      _decode(recipientPublicKey),
      type: KeyPairType.x25519,
    );
    final shared = await _x25519.sharedSecretKey(
      keyPair: ephemeral,
      remotePublicKey: remote,
    );
    final key = await _derive(
      shared: shared,
      messageId: messageId,
      senderId: userId,
      recipientId: recipientId,
      recipientDeviceId: recipientDeviceId,
    );
    final aad = _context(
      messageId: messageId,
      senderId: userId,
      recipientId: recipientId,
      recipientDeviceId: recipientDeviceId,
    );
    final payload = <String, dynamic>{
      'id': messageId,
      'from': userId,
      'to': recipientId,
      'sent_at': DateTime.now().toUtc().toIso8601String(),
      'text': plaintext,
      if (metadata != null && metadata.isNotEmpty) 'metadata': metadata,
    };
    final box = await _aes.encrypt(
      utf8.encode(jsonEncode(payload)),
      secretKey: key,
      aad: aad,
    );
    final ephemeralPublic = await ephemeral.extractPublicKey();
    return {
      'v': 2,
      'id': messageId,
      'from': userId,
      'to': recipientId,
      'to_device': recipientDeviceId,
      'epk': _encode(ephemeralPublic.bytes),
      'nonce': _encode(box.nonce),
      'mac': _encode(box.mac.bytes),
      'ciphertext': _encode(box.cipherText),
    };
  }

  Future<Map<String, dynamic>> decryptEnvelope(
      Map<String, dynamic> envelope) async {
    if (envelope['v'] != 2 ||
        envelope['to'] != userId ||
        envelope['to_device'] != deviceId) {
      throw const FormatException('Message is not addressed to this v2 device.');
    }
    final messageId = envelope['id'];
    final senderId = envelope['from'];
    final ephemeralEncoded = envelope['epk'];
    final nonce = envelope['nonce'];
    final mac = envelope['mac'];
    final ciphertext = envelope['ciphertext'];
    if (messageId is! String || senderId is! String ||
        ephemeralEncoded is! String || nonce is! String ||
        mac is! String || ciphertext is! String) {
      throw const FormatException('Incomplete v2 encrypted envelope.');
    }
    final ephemeral = SimplePublicKey(
      _decode(ephemeralEncoded),
      type: KeyPairType.x25519,
    );
    final shared = await _x25519.sharedSecretKey(
      keyPair: _keyPair,
      remotePublicKey: ephemeral,
    );
    final key = await _derive(
      shared: shared,
      messageId: messageId,
      senderId: senderId,
      recipientId: userId,
      recipientDeviceId: deviceId,
    );
    final aad = _context(
      messageId: messageId,
      senderId: senderId,
      recipientId: userId,
      recipientDeviceId: deviceId,
    );
    final clear = await _aes.decrypt(
      SecretBox(
        _decode(ciphertext),
        nonce: _decode(nonce),
        mac: Mac(_decode(mac)),
      ),
      secretKey: key,
      aad: aad,
    );
    final value = jsonDecode(utf8.decode(clear));
    if (value is! Map) throw const FormatException('Decrypted v2 payload is not an object.');
    final message = Map<String, dynamic>.from(value);
    if (message['id'] != messageId ||
        message['from'] != senderId ||
        message['to'] != userId) {
      throw const FormatException('Decrypted v2 payload identity mismatch.');
    }
    return message;
  }
}
