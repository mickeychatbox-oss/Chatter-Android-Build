import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Independent v2 transport. The caller supplies E2EE; this class owns
/// durable retries, server enqueue, inbox leasing and acknowledgement order.
class MessageTransportV2 {
  MessageTransportV2({
    SupabaseClient? client,
    required String deviceId,
    required String platform,
    required String devicePublicKey,
    required Future<Map<String, dynamic>> Function({
      required String messageId,
      required String recipientId,
      required String recipientDeviceId,
      required String recipientPublicKey,
      required String plaintext,
      Map<String, dynamic>? metadata,
    }) encrypt,
    required Future<Map<String, dynamic>> Function(
      Map<String, dynamic> encryptedEnvelope,
    ) decrypt,
    required Future<void> Function(Map<String, dynamic> plaintextMessage)
        persistIncoming,
    void Function(String stage, Object error)? onFailure,
  })  : _client = client ?? Supabase.instance.client,
        _deviceId = deviceId,
        _platform = platform,
        _devicePublicKey = devicePublicKey,
        _encrypt = encrypt,
        _decrypt = decrypt,
        _persistIncoming = persistIncoming,
        _onFailure = onFailure;

  final SupabaseClient _client;
  final String _deviceId;
  final String _platform;
  final String _devicePublicKey;
  final Future<Map<String, dynamic>> Function({
    required String messageId,
    required String recipientId,
    required String recipientDeviceId,
    required String recipientPublicKey,
    required String plaintext,
    Map<String, dynamic>? metadata,
  }) _encrypt;
  final Future<Map<String, dynamic>> Function(Map<String, dynamic>)
      _decrypt;
  final Future<void> Function(Map<String, dynamic>) _persistIncoming;
  final void Function(String stage, Object error)? _onFailure;

  static const _outboxPrefix = 'chatter.transport.v2.outbox.';
  Future<void>? _registration;
  Future<int>? _drain;
  final Map<String, Future<String>> _sendRuns = <String, Future<String>>{};

  String get _userId {
    final id = _client.auth.currentUser?.id;
    if (id == null) throw StateError('Sign in before using message transport.');
    return id;
  }

  Future<void> registerDevice() async {
    final existing = _registration;
    if (existing != null) { await existing; return; }
    final pending = _client.rpc('v2_register_transport_device', params: {
      'target_device_id': _deviceId,
      'target_platform': _platform,
      'target_public_key': _devicePublicKey,
    }).then((_) {});
    _registration = pending;
    try {
      await pending;
    } catch (_) {
      if (identical(_registration, pending)) _registration = null;
      rethrow;
    }
  }

  /// Encrypt per recipient device, persist every exact ciphertext, then enqueue.
  /// Retries never regenerate ciphertext or the message ID.
  Future<String> send({
    required String recipientId,
    required String messageId,
    required String plaintext,
    Map<String, dynamic>? metadata,
  }) {
    final key = '$_userId:$messageId';
    final active = _sendRuns[key];
    if (active != null) return active;
    final pending = _sendUnlocked(
      recipientId: recipientId,
      messageId: messageId,
      plaintext: plaintext,
      metadata: metadata,
    ).whenComplete(() { _sendRuns.remove(key); });
    _sendRuns[key] = pending;
    return pending;
  }

  Future<String> _sendUnlocked({
    required String recipientId,
    required String messageId,
    required String plaintext,
    Map<String, dynamic>? metadata,
  }) async {
    if (recipientId == _userId) {
      throw ArgumentError('Cannot send a message to the same account.');
    }
    if (messageId.isEmpty) throw ArgumentError.value(messageId, 'messageId');
    final devices = await _client.from('message_transport_devices')
        .select('device_id,public_key')
        .eq('user_id', recipientId)
        .eq('active', true);
    if (devices.isEmpty) {
      throw StateError('The recipient has no registered secure device.');
    }
    final prefs = await SharedPreferences.getInstance();
    final pending = <Map<String, dynamic>>[];
    for (final row in devices) {
      final targetDeviceId = row['device_id'] as String?;
      final targetPublicKey = row['public_key'] as String?;
      if (targetDeviceId == null || targetPublicKey == null) continue;
      final key = '$_outboxPrefix$_userId.$messageId.$targetDeviceId';
      final saved = prefs.getString(key);
      if (saved != null) {
        // Reuse the exact previous ciphertext after an ambiguous send result.
        pending.add(Map<String, dynamic>.from(jsonDecode(saved) as Map));
        continue;
      }
      final encrypted = await _encrypt(
        messageId: messageId,
        recipientId: recipientId,
        recipientDeviceId: targetDeviceId,
        recipientPublicKey: targetPublicKey,
        plaintext: plaintext,
        metadata: metadata,
      );
      final ciphertext = jsonEncode(encrypted);
      final nonce = encrypted['nonce'];
      if (nonce is! String || nonce.length < 16) {
        throw const FormatException('The v2 encryptor returned an invalid nonce.');
      }
      final item = <String, dynamic>{
        'message_id': messageId,
        'recipient_id': recipientId,
        'recipient_device_id': targetDeviceId,
        'ciphertext': ciphertext,
        'nonce': nonce,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      };
      if (!await prefs.setString(key, jsonEncode(item))) {
        throw StateError('Could not persist the encrypted message in the local outbox.');
      }
      pending.add(item);
    }
    if (pending.isEmpty) throw StateError('No usable recipient encryption devices were found.');
    // All device-specific ciphertexts are persisted before any network request.
    await registerDevice();
    for (final item in pending) {
      await _enqueue(item);
    }
    // V2 uses a separate encrypted inbox table from the legacy message queue.
    // Dispatch one generic push per logical message (not per recipient device).
    // Push is best-effort and must never turn a successfully queued message
    // into a failed send or expose its plaintext.
    try {
      final response = await _client.functions.invoke(
        'send-message-push',
        body: {
          'client_message_id': messageId,
          'recipient_id': recipientId,
        },
      );
      if (response.status < 200 || response.status >= 300) {
        debugPrint('V2 message push returned HTTP ${response.status}.');
      }
    } catch (error) {
      debugPrint('V2 message push dispatch failed: $error');
    }
    return messageId;
  }

  Future<void> _enqueue(Map<String, dynamic> item) async {
    await _client.rpc('v2_enqueue_message', params: {
      'target_recipient_id': item['recipient_id'],
      'target_client_message_id': item['message_id'],
      'target_ciphertext': item['ciphertext'],
      'target_nonce': item['nonce'],
      'target_recipient_device_id': item['recipient_device_id'],
    });
  }

  /// Retry every locally durable pending send. Enqueue is idempotent.
  Future<int> retryOutbox() async {
    await registerDevice();
    final prefs = await SharedPreferences.getInstance();
    final prefix = '$_outboxPrefix$_userId.';
    final keys = prefs.getKeys().where((key) => key.startsWith(prefix)).toList()
      ..sort();
    var sent = 0;
    for (final key in keys) {
      final raw = prefs.getString(key);
      if (raw == null) continue;
      try {
        final item = Map<String, dynamic>.from(jsonDecode(raw) as Map);
        await _enqueue(item);
        // The originating UI persists the sender-side message/reaction before
        // creating this outbox record. Once the server confirms the idempotent
        // enqueue, local ciphertext is no longer needed for retry.
        await prefs.remove(key);
        sent++;
      } catch (error) {
        _onFailure?.call('outbox enqueue for ${key.split('.').last}', error);
        // Keep the record intact for the next retry cycle.
      }
    }
    return sent;
  }

  Future<void> completeDeviceMessage(String messageId, String recipientDeviceId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('$_outboxPrefix$_userId.$messageId.$recipientDeviceId');
  }

  /// Remove ciphertext only after the caller has persisted the sender-side
  /// message state. Until then, retries reuse the exact original envelope.
  Future<void> completeMessage(String messageId) async {
    final prefs = await SharedPreferences.getInstance();
    final prefix = '$_outboxPrefix$_userId.$messageId.';
    final keys = prefs.getKeys().where((key) => key.startsWith(prefix)).toList();
    for (final key in keys) {
      await prefs.remove(key);
    }
  }

  Future<void> markRead({
    required String senderId,
    required String messageId,
  }) async {
    await _client.rpc('v2_mark_message_read', params: {
      'target_sender_id': senderId,
      'target_client_message_id': messageId,
      'target_device_id': _deviceId,
    });
  }

  Future<List<Map<String, dynamic>>> fetchSentReceipts() async {
    final rows = await _client
        .from('message_transport_v2_receipts')
        .select('message_id,recipient_id,recipient_device_id,status')
        .eq('sender_id', _userId);
    return List<Map<String, dynamic>>.from(rows);
  }

  /// Persist incoming content before writing its durable receipt and ack.
  Future<int> drainInbox() {
    return _drain ??= _drainInbox().whenComplete(() { _drain = null; });
  }

  Future<int> _drainInbox() async {
    await registerDevice();
    await retryOutbox();
    var saved = 0;
    var claimed = 0;
    // Claim one envelope at a time. A 100 MB attachment can take much longer
    // to persist than a text message; claiming a large batch up front would
    // let later envelopes' leases expire while earlier files are downloading.
    while (claimed < 100) {
      final rows = await _client.rpc('v2_claim_inbox', params: {
        'target_device_id': _deviceId,
        'target_after': null,
        'target_limit': 1,
      }) as List<dynamic>;
      if (rows.isEmpty) break;
      for (final raw in rows) {
        claimed++;
        final envelope = Map<String, dynamic>.from(raw as Map);
        final envelopeId = envelope['id'] as String?;
        final senderId = envelope['sender_id'] as String?;
        final messageId = envelope['client_message_id'] as String?;
        final encoded = envelope['ciphertext'] as String?;
        if (envelopeId == null || senderId == null || messageId == null ||
            encoded == null) {
          continue;
        }
        var stage = 'decode envelope';
        try {
          final encrypted = Map<String, dynamic>.from(jsonDecode(encoded) as Map);
          if (encrypted['id'] != messageId ||
              encrypted['from'] != senderId ||
              encrypted['to'] != _userId) {
            throw const FormatException('Envelope identity mismatch.');
          }
          stage = 'decrypt envelope';
          final message = await _decrypt(encrypted);
          if (message['id'] != messageId ||
              message['from'] != senderId ||
              message['to'] != _userId) {
            throw const FormatException('Decrypted message identity mismatch.');
          }
          stage = 'persist locally';
          await _persistIncoming(message);
          stage = 'record durable receipt and acknowledge';
          await _client.rpc('v2_acknowledge_message', params: {
            'target_envelope_id': envelopeId,
            'target_sender_id': senderId,
            'target_client_message_id': messageId,
            'target_device_id': _deviceId,
            'target_status': 'delivered',
          });
          saved++;
        } catch (error) {
          _onFailure?.call(stage, error);
          // No ack on decrypt/save/receipt failure; lease expiry permits retry.
        }
      }
    }
    return saved;
  }
}
