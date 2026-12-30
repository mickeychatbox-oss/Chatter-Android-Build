import 'dart:convert';
import 'dart:math' as math;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Client-side group encryption with versioned keys. Membership changes put
/// the group into a rekey-required state; the owner rotates before sending.
class GroupMessageCrypto {
  GroupMessageCrypto._(this.groupId, this.version, this._keys);
  final String groupId;
  final int version;
  final Map<int, SecretKey> _keys;

  static const _storage = FlutterSecureStorage(aOptions: AndroidOptions(resetOnError: false));
  static final _x25519 = X25519();
  static final _aes = AesGcm.with256bits();
  static final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  static String _b64(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');
  static List<int> _decode(String value) => base64Url.decode(base64Url.normalize(value));

  static Future<SimpleKeyPair> _identity(String userId) async {
    final privateKey = await _storage.read(key: 'chatter.e2ee.x25519.private.v1.$userId');
    final publicKey = await _storage.read(key: 'chatter.e2ee.x25519.public.v1.$userId');
    if (privateKey == null && publicKey == null) {
      final pair = await _x25519.newKeyPair();
      await _storage.write(key: 'chatter.e2ee.x25519.private.v1.$userId', value: _b64(await pair.extractPrivateKeyBytes()));
      await _storage.write(key: 'chatter.e2ee.x25519.public.v1.$userId', value: _b64((await pair.extractPublicKey()).bytes));
      return pair;
    }
    if (privateKey == null || publicKey == null) throw StateError('Your encryption identity is incomplete.');
    final pair = await _x25519.newKeyPairFromSeed(_decode(privateKey));
    if (_b64((await pair.extractPublicKey()).bytes) != publicKey) throw StateError('Your encryption identity failed verification.');
    return pair;
  }

  static Future<String> _pinnedPeerKey(SupabaseClient client, String selfId, String peerId) async {
    final encoded = await client.rpc('get_contact_encryption_public_key', params: {'target_user_id': peerId}) as String?;
    if (encoded == null || encoded.isEmpty) throw StateError('A group member has not registered an encryption key: $peerId');
    final pinName = 'chatter.e2ee.peer.v1.$selfId.$peerId';
    final pinned = await _storage.read(key: pinName);
    if (pinned != null && pinned != encoded) throw StateError('A group member encryption key changed. Group key access is paused for safety.');
    if (pinned == null) await _storage.write(key: pinName, value: encoded);
    return encoded;
  }

  static Future<void> ensureIdentity(SupabaseClient client) async {
    final userId = client.auth.currentUser?.id;
    if (userId == null) throw StateError('Sign in before creating a group.');
    final pair = await _identity(userId);
    final publicKey = _b64((await pair.extractPublicKey()).bytes);
    await client.rpc('set_my_encryption_public_key', params: {'target_public_key': publicKey});
  }

  /// Silently repairs owner-held groups whenever the app is online. This is
  /// safe to run repeatedly: groups that already have the current envelope
  /// are opened without rotating, while groups needing recovery are rotated.
  static Future<void> recoverOwnedGroupsInBackground(SupabaseClient client) async {
    final userId = client.auth.currentUser?.id;
    if (userId == null) return;
    final groups = await client.from('chat_groups')
        .select('id')
        .eq('created_by', userId)
        .limit(200);
    for (final row in groups) {
      final groupId = row['id']?.toString();
      if (groupId == null) continue;
      try {
        await open(client: client, groupId: groupId, initializeIfOwner: true);
      } catch (_) {
        // A single unavailable member/key must not interrupt other recoveries.
      }
    }
  }

  static Future<void> verifyMemberKeys(SupabaseClient client, List<String> memberIds) async {
    final selfId = client.auth.currentUser?.id;
    if (selfId == null) throw StateError('Sign in before verifying group members.');
    for (final memberId in memberIds.toSet()) {
      if (memberId != selfId) await _pinnedPeerKey(client, selfId, memberId);
    }
  }

  static Future<GroupMessageCrypto> open({
    required SupabaseClient client,
    required String groupId,
    required bool initializeIfOwner,
  }) async {
    final userId = client.auth.currentUser?.id;
    if (userId == null) throw StateError('Sign in to open this group.');
    final pair = await _identity(userId);
    final ownPublic = _b64((await pair.extractPublicKey()).bytes);
    await client.rpc('set_my_encryption_public_key', params: {'target_public_key': ownPublic});

    final group = await client.from('chat_groups')
        .select('created_by,key_version,rekey_required')
        .eq('id', groupId).single();
    final isOwner = group['created_by'] == userId;
    final currentVersion = (group['key_version'] as num?)?.toInt() ?? 0;
    // A restored/reinstalled device may have lost its local envelope even
    // though the group is not marked for rotation. Detect that before opening.
    final ownCurrentEnvelope = currentVersion < 1 ? <dynamic>[] : await client
        .from('chat_group_key_envelopes')
        .select('key_version')
        .eq('group_id', groupId)
        .eq('recipient_id', userId)
        .eq('key_version', currentVersion)
        .limit(1);
    final needsRotation = group['rekey_required'] == true || ownCurrentEnvelope.isEmpty;
    var activeKeyVersion = currentVersion;

    if (needsRotation) {
      if (!isOwner || !initializeIfOwner) {
        throw StateError('Group membership changed. The owner must reopen the group to rotate its encryption key before messaging can resume.');
      }
      final ownRows = await client.from('chat_group_key_envelopes')
          .select('key_version')
          .eq('group_id', groupId)
          .eq('recipient_id', userId)
          .order('key_version', ascending: false)
          .limit(1);
      final previousVersion = ownRows.isEmpty ? 0 : (ownRows.first['key_version'] as num).toInt();
      // Advance beyond the database version too, avoiding collisions when
      // the owner envelope is missing but other members already have it.
      final keyVersion = math.max(previousVersion, currentVersion) + 1;
      final members = await client.from('chat_group_members')
          .select('user_id')
          .eq('group_id', groupId)
          .isFilter('left_at', null);
      if (members.isEmpty) throw StateError('The group has no active members.');

      final keyBytes = _randomBytes(32);
      final envelopes = <Map<String, dynamic>>[];
      for (final member in members) {
        final recipientId = member['user_id'] as String;
        final recipientPublic = recipientId == userId
            ? ownPublic
            : await _pinnedPeerKey(client, userId, recipientId);
        final shared = await _x25519.sharedSecretKey(
          keyPair: pair,
          remotePublicKey: SimplePublicKey(_decode(recipientPublic), type: KeyPairType.x25519),
        );
        final ids = [userId, recipientId]..sort();
        final wrappingKey = await _hkdf.deriveKey(
          secretKey: shared,
          nonce: utf8.encode('chatter-group-wrap-v1:$groupId:$keyVersion:${ids[0]}:${ids[1]}'),
          info: utf8.encode('Mickey Chatbox group key wrapping v1'),
        );
        final box = await _aes.encrypt(
          keyBytes,
          secretKey: wrappingKey,
          aad: utf8.encode('chatter-group-key-v1:$groupId:$keyVersion:$recipientId'),
        );
        envelopes.add({
          'group_id': groupId,
          'key_version': keyVersion,
          'sender_id': userId,
          'recipient_id': recipientId,
          'nonce': _b64(box.nonce),
          'mac': _b64(box.mac.bytes),
          'ciphertext': _b64(box.cipherText),
        });
      }
      await client.from('chat_group_key_envelopes').insert(envelopes);
      await client.rpc('complete_group_key_rotation', params: {
        'p_group_id': groupId,
        'p_key_version': keyVersion,
      });
      activeKeyVersion = keyVersion;
    } else if (group['key_version'] == null || (group['key_version'] as num).toInt() < 1) {
      throw StateError('The group encryption key is not initialized.');
    }

    final rows = await client.from('chat_group_key_envelopes')
        .select('key_version,nonce,mac,ciphertext,sender_id')
        .eq('group_id', groupId)
        .eq('recipient_id', userId)
        .order('key_version');
    final keys = <int, SecretKey>{};
    for (final raw in rows) {
      final row = Map<String, dynamic>.from(raw);
      final keyVersion = (row['key_version'] as num).toInt();
      final senderId = row['sender_id'] as String;
      final senderPublic = senderId == userId
          ? ownPublic
          : await _pinnedPeerKey(client, userId, senderId);
      final shared = await _x25519.sharedSecretKey(
        keyPair: pair,
        remotePublicKey: SimplePublicKey(_decode(senderPublic), type: KeyPairType.x25519),
      );
      final ids = [userId, senderId]..sort();
      final wrappingKey = await _hkdf.deriveKey(
        secretKey: shared,
        nonce: utf8.encode('chatter-group-wrap-v1:$groupId:$keyVersion:${ids[0]}:${ids[1]}'),
        info: utf8.encode('Mickey Chatbox group key wrapping v1'),
      );
      final clear = await _aes.decrypt(
        SecretBox(
          _decode(row['ciphertext'] as String),
          nonce: _decode(row['nonce'] as String),
          mac: Mac(_decode(row['mac'] as String)),
        ),
        secretKey: wrappingKey,
        aad: utf8.encode('chatter-group-key-v1:$groupId:$keyVersion:$userId'),
      );
      keys[keyVersion] = SecretKey(clear);
    }
    if (!keys.containsKey(activeKeyVersion)) {
      throw StateError('The current group key could not be restored. Ask the group owner to reopen this group.');
    }
    return GroupMessageCrypto._(groupId, activeKeyVersion, keys);
  }

  static List<int> _randomBytes(int length) {
    final random = math.Random.secure();
    return List<int>.generate(length, (_) => random.nextInt(256));
  }

  Future<Map<String, dynamic>> encrypt(String messageId, String text) async {
    final key = _keys[version];
    if (key == null) throw StateError('The current group key is unavailable.');
    final box = await _aes.encrypt(
      utf8.encode(text),
      secretKey: key,
      aad: utf8.encode('chatter-group-msg-v1:$groupId:$version:$messageId'),
    );
    return {
      'v': 1, 'group_id': groupId, 'key_version': version, 'id': messageId,
      'nonce': _b64(box.nonce), 'mac': _b64(box.mac.bytes), 'ciphertext': _b64(box.cipherText),
    };
  }

  Future<String> decrypt(Map<String, dynamic> envelope) async {
    final keyVersion = (envelope['key_version'] as num?)?.toInt();
    final key = keyVersion == null ? null : _keys[keyVersion];
    if (envelope['group_id'] != groupId || envelope['v'] != 1 || key == null) {
      throw const FormatException('Group message key or protocol version mismatch.');
    }
    final clear = await _aes.decrypt(
      SecretBox(
        _decode(envelope['ciphertext'] as String),
        nonce: _decode(envelope['nonce'] as String),
        mac: Mac(_decode(envelope['mac'] as String)),
      ),
      secretKey: key,
      aad: utf8.encode('chatter-group-msg-v1:$groupId:$keyVersion:${envelope['id']}'),
    );
    return utf8.decode(clear);
  }
}
