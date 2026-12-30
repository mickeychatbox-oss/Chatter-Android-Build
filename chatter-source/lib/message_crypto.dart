import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'backend_retry.dart';
import 'single_flight_future_cache.dart';

/// A single account identity shared by every conversation session.
class _LocalEncryptionIdentity {
  const _LocalEncryptionIdentity(this.keyPair, this.publicEncoded);

  final SimpleKeyPair keyPair;
  final String publicEncoded;
}

/// X25519 + HKDF + AES-256-GCM direct-message encryption.
/// Peer keys are pinned on first use (TOFU); compare fingerprints out-of-band
/// before treating a contact identity as verified.
class MessageCrypto {
  MessageCrypto._(this._selfId, this._peerId, this._key);

  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: false),
  );
  static final _x25519 = X25519();
  static final _aes = AesGcm.with256bits();
  static final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

  // MessageCrypto.open is called once per conversation. Without this
  // single-flight cache, concurrent first opens for different contacts can
  // generate and register different keypairs for the same account. The
  // database then points at one public key while another live session keeps
  // encrypting with a different private key.
  static final SingleFlightFutureCache<String, _LocalEncryptionIdentity>
      _localIdentities = SingleFlightFutureCache<String, _LocalEncryptionIdentity>();

  final String _selfId;
  final String _peerId;
  final SecretKey _key;

  static String _b64(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');
  static List<int> _decode(String value) =>
      base64Url.decode(base64Url.normalize(value));

  // Publish this installation's public key as soon as an account opens
  // Chatter, not only when that account opens a particular conversation.
  // Otherwise an active/offline contact can have no public key in profiles,
  // making every first message to that contact fail during session setup.
  static Future<void> ensureLocalIdentityRegistered({
    required SupabaseClient client,
  }) async {
    final selfId = client.auth.currentUser?.id;
    if (selfId == null) {
      throw StateError('Sign in before preparing secure messaging.');
    }
    final identity = await _localIdentities.get(
      selfId,
      () => _loadLocalIdentity(selfId),
    );
    await BackendRetry.run(() => client.rpc('set_my_encryption_public_key', params: {
      'target_public_key': identity.publicEncoded,
    }));
  }

  static Future<MessageCrypto> open({
    required SupabaseClient client,
    required String peerId,
  }) async {
    final selfId = client.auth.currentUser?.id;
    if (selfId == null || peerId == selfId) {
      throw StateError('A signed-in account and a different contact are required.');
    }

    var stage = 'loading this device encryption identity';
    try {
      // All conversation sessions for this account await the same identity,
      // including concurrent first opens for different peers.
      final identity = await _localIdentities.get(
        selfId,
        () => _loadLocalIdentity(selfId),
      );
      final keyPair = identity.keyPair;
      final publicEncoded = identity.publicEncoded;

      stage = 'registering this device public key';
      await BackendRetry.run(() => client.rpc('set_my_encryption_public_key', params: {
        'target_public_key': publicEncoded,
      }));

      stage = 'retrieving the contact public key';
      final peerEncoded = await BackendRetry.run(() => client.rpc(
        'get_contact_encryption_public_key',
        params: {'target_user_id': peerId},
      )) as String?;
      if (peerEncoded == null || peerEncoded.isEmpty) {
        throw StateError('The contact has not registered an encryption key on a supported device.');
      }

      stage = 'checking the saved contact key';
      final pinName = 'chatter.e2ee.peer.v1.$selfId.$peerId';
      final pinned = await _storage.read(key: pinName);
      if (pinned != null && pinned != peerEncoded) {
        throw StateError('The contact encryption key changed. Messaging is paused to protect this conversation.');
      }
      if (pinned == null) {
        await _storage.write(key: pinName, value: peerEncoded);
      }

      stage = 'decoding the contact public key';
      final remoteKey = SimplePublicKey(_decode(peerEncoded), type: KeyPairType.x25519);
      stage = 'deriving the shared encryption key';
      final shared = await _x25519.sharedSecretKey(
        keyPair: keyPair,
        remotePublicKey: remoteKey,
      );
      final ids = [selfId, peerId]..sort();
      stage = 'deriving the conversation key';
      final derived = await _hkdf.deriveKey(
        secretKey: shared,
        nonce: utf8.encode('chatter-dm-v1:${ids[0]}:${ids[1]}'),
        info: utf8.encode('Chatter direct-message key v1'),
      );
      return MessageCrypto._(selfId, peerId, derived);
    } catch (error) {
      throw StateError('Encryption setup failed while $stage. ${error.runtimeType}: $error');
    }
  }

  static Future<_LocalEncryptionIdentity> _loadLocalIdentity(
    String selfId,
  ) async {
    final privateName = 'chatter.e2ee.x25519.private.v1.$selfId';
    final publicName = 'chatter.e2ee.x25519.public.v1.$selfId';
    final privateStored = await _storage.read(key: privateName);
    final publicStored = await _storage.read(key: publicName);
    late final SimpleKeyPair keyPair;
    late final String publicEncoded;

    if (privateStored == null && publicStored == null) {
      keyPair = await _x25519.newKeyPair();
      final privateBytes = await keyPair.extractPrivateKeyBytes();
      publicEncoded = _b64((await keyPair.extractPublicKey()).bytes);
      // Write the private and public halves only from this one shared future.
      await _storage.write(key: privateName, value: _b64(privateBytes));
      await _storage.write(key: publicName, value: publicEncoded);
    } else if (privateStored != null && publicStored != null) {
      keyPair = await _x25519.newKeyPairFromSeed(_decode(privateStored));
      publicEncoded = _b64((await keyPair.extractPublicKey()).bytes);
      if (publicEncoded != publicStored) {
        throw StateError('The local encryption identity is inconsistent. Existing keys were not replaced.');
      }
    } else {
      throw StateError('The local encryption identity is incomplete. Chatter refused to replace it.');
    }

    return _LocalEncryptionIdentity(keyPair, publicEncoded);
  }

  Future<Map<String, dynamic>> encryptMessage({
    required String messageId,
    required String text,
    required DateTime sentAt,
    Map<String, dynamic>? metadata,
  }) async {
    final aad = utf8.encode('chatter-dm-v1:$_selfId:$_peerId:$messageId');
    final box = await _aes.encrypt(utf8.encode(text), secretKey: _key, aad: aad);
    final envelope = <String, dynamic>{
      'id': messageId,
      'from': _selfId,
      'to': _peerId,
      'sent_at': sentAt.toUtc().toIso8601String(),
      'v': 1,
      'nonce': _b64(box.nonce),
      'mac': _b64(box.mac.bytes),
      'ciphertext': _b64(box.cipherText),
    };
    // Keep the v1 text ciphertext unchanged. New clients decrypt this optional
    // second AEAD box; older clients safely ignore the additional envelope fields.
    if (metadata != null && metadata.isNotEmpty) {
      final metadataJson = jsonEncode(metadata);
      if (utf8.encode(metadataJson).length > 4096) {
        throw ArgumentError.value(metadataJson.length, 'metadata', 'Encrypted message metadata exceeds 4 KB.');
      }
      final metadataAad = utf8.encode('chatter-dm-meta-v1:$_selfId:$_peerId:$messageId');
      final metadataBox = await _aes.encrypt(
        utf8.encode(metadataJson),
        secretKey: _key,
        aad: metadataAad,
      );
      envelope.addAll({
        'meta_nonce': _b64(metadataBox.nonce),
        'meta_mac': _b64(metadataBox.mac.bytes),
        'meta_ciphertext': _b64(metadataBox.cipherText),
      });
    }
    return envelope;
  }

  Future<Map<String, dynamic>?> decryptMetadata(Map<String, dynamic> envelope) async {
    final nonce = envelope['meta_nonce'];
    final mac = envelope['meta_mac'];
    final ciphertext = envelope['meta_ciphertext'];
    if (nonce == null && mac == null && ciphertext == null) return null;
    if (nonce is! String || mac is! String || ciphertext is! String) {
      throw const FormatException('Encrypted message metadata is incomplete.');
    }
    if (ciphertext.length > 8192) {
      throw const FormatException('Encrypted message metadata exceeds the allowed size.');
    }
    if (envelope['from'] != _peerId || envelope['to'] != _selfId) {
      throw const FormatException('Message metadata recipient is invalid.');
    }
    final id = envelope['id'] as String?;
    if (id == null || id.isEmpty) {
      throw const FormatException('Message metadata identifier is missing.');
    }
    final aad = utf8.encode('chatter-dm-meta-v1:$_peerId:$_selfId:$id');
    final clear = await _aes.decrypt(
      SecretBox(
        _decode(ciphertext),
        nonce: _decode(nonce),
        mac: Mac(_decode(mac)),
      ),
      secretKey: _key,
      aad: aad,
    );
    final value = jsonDecode(utf8.decode(clear));
    if (value is! Map) throw const FormatException('Message metadata is invalid.');
    return Map<String, dynamic>.from(value);
  }

  Future<String> decryptMessage(Map<String, dynamic> envelope) async {
    if (envelope['v'] != 1 || envelope['from'] != _peerId || envelope['to'] != _selfId) {
      throw const FormatException('Message recipient or protocol version is invalid.');
    }
    final id = envelope['id'] as String?;
    if (id == null || id.isEmpty) throw const FormatException('Message identifier is missing.');
    final aad = utf8.encode('chatter-dm-v1:$_peerId:$_selfId:$id');
    final plain = await _aes.decrypt(
      SecretBox(
        _decode(envelope['ciphertext'] as String),
        nonce: _decode(envelope['nonce'] as String),
        mac: Mac(_decode(envelope['mac'] as String)),
      ),
      secretKey: _key,
      aad: aad,
    );
    return utf8.decode(plain);
  }
}
