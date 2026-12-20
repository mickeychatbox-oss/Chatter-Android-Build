import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'message_crypto.dart';
import 'offline_delivery_service.dart';
import 'single_flight_future_cache.dart';

Future<void> sessionReceipt(RealtimeChannel channel, String from, String to, String? messageId, String status) async {
  if (messageId == null || messageId.isEmpty) return;
  // Persist delivery/read state as well as broadcasting it. A broadcast alone
  // is lost when the sender is offline and cannot populate receipt history later.
  try {
    await Supabase.instance.client.rpc('record_message_receipt', params: {
      'target_sender_id': to,
      'target_message_id': messageId,
      'target_status': status,
    });
  } catch (_) {
    // Keep the live receipt best-effort if durable receipt storage is unavailable.
  }
  await channel.sendBroadcastMessage(event: 'message_receipt', payload: {
    'from': from, 'to': to, 'message_id': messageId, 'status': status,
  });
}

/// Realtime provides immediate delivery; encrypted envelopes are also queued
/// server-side so recipients can retrieve them when they reconnect.
class LiveChatSession {
  // Realtime delivery and durable inbox polling can surface the same envelope
  // concurrently. Serialize the local persistence callback by message ID.
  static final SingleFlightFutureCache<String, void> _messageProcessing =
      SingleFlightFutureCache<String, void>();
  LiveChatSession._(
    this._channel,
    this._crypto,
    this._peerId,
    this._onMessage,
    this._onStatus, {
    required bool pollPending,
  }) {
    _pollTimer = pollPending
        ? Timer.periodic(const Duration(seconds: 5), (_) {
            unawaited(_pollPending());
          })
        : null;
  }

  final RealtimeChannel _channel;
  final MessageCrypto _crypto;
  final String _peerId;
  final OfflineDeliveryService _offline = OfflineDeliveryService();
  final Future<void> Function(Map<String, dynamic>) _onMessage;
  final void Function(String) _onStatus;
  late final Timer? _pollTimer;
  bool _closed = false;
  bool _syncInProgress = false;
  bool _syncRequested = false;
  DateTime _lastTypingSent = DateTime.fromMillisecondsSinceEpoch(0);

  /// Keep checking the durable inbox while this conversation is open.
  /// Realtime is only a wake-up/low-latency path and can silently miss events.
  Future<void> _pollPending() async {
    if (_closed) return;
    await syncPending(onMessage: _onMessage, onStatus: _onStatus);
  }

  static String newMessageId() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  static String topicFor(String firstUserId, String secondUserId) {
    final ids = [firstUserId, secondUserId]..sort();
    return 'dm:${ids[0]}:${ids[1]}';
  }

  static Future<LiveChatSession> connect({
    required String peerId,
    required Future<void> Function(Map<String, dynamic>) onMessage,
    required void Function(Map<String, dynamic>) onSignal,
    required void Function(String) onStatus,
    void Function(bool)? onTyping,
    void Function(String, String)? onReceipt,
    bool autoSyncPending = true,
    bool waitForSubscription = true,
  }) async {
    final client = Supabase.instance.client;
    final selfId = client.auth.currentUser?.id;
    if (selfId == null) throw StateError('Sign in before opening a live chat.');
    if (peerId == selfId) throw ArgumentError('A chat cannot target your own account.');

    onStatus('Preparing account-specific encryption keys…');
    late final MessageCrypto crypto;
    try {
      crypto = await MessageCrypto.open(client: client, peerId: peerId);
    } catch (error) {
      throw StateError('Encryption setup failed: $error');
    }
    onStatus('Encryption ready. Connecting to private chat…');
    final channel = client.channel(
      topicFor(selfId, peerId),
      opts: const RealtimeChannelConfig(private: true),
    );
    channel.onBroadcast(event: 'dm_message', callback: (payload) {
      final raw = payload['payload'] is Map ? payload['payload'] : payload;
      if (raw is! Map) return;
      final message = Map<String, dynamic>.from(raw);
      if (message['to'] != selfId || message['from'] != peerId) return;
      unawaited(() async {
        try {
          message['text'] = await crypto.decryptMessage(message);
          final metadata = await crypto.decryptMetadata(message);
          if (metadata != null) message['metadata'] = metadata;
          if (_metadataExpired(metadata)) {
            final envelopeId = message['_offline_envelope_id'];
            if (envelopeId is String && envelopeId.isNotEmpty) {
              await OfflineDeliveryService().acknowledge(envelopeId);
            }
            return;
          }
          final messageId = message['id']?.toString();
          if (messageId == null || messageId.isEmpty) {
            await onMessage(message);
          } else {
            await _messageProcessing.run(
              '$selfId:$peerId:$messageId',
              () => onMessage(message),
            );
          }
          if ((message['metadata'] as Map?)?['kind'] != 'reaction') {
            try {
              // Receipt means the recipient device has received and saved the message.
              // "read" is sent separately by the conversation UI only after it is viewed.
              await sessionReceipt(channel, selfId, peerId, message['id'] as String?, 'delivered');
            } catch (_) {
              // Receipt broadcasts are best-effort and must never block message acknowledgement.
            }
          }
          final envelopeId = message['_offline_envelope_id'];
          if (envelopeId is String && envelopeId.isNotEmpty) {
            await OfflineDeliveryService().acknowledge(envelopeId);
          }
        } catch (error) {
          onStatus('Encrypted message could not be opened or saved: $error');
        }
      }());
    }).onBroadcast(event: 'typing', callback: (payload) {
      final raw = payload['payload'] is Map ? payload['payload'] : payload;
      if (raw is! Map) return;
      final typing = Map<String, dynamic>.from(raw);
      if (typing['to'] != selfId || typing['from'] != peerId) return;
      onTyping?.call(typing['active'] == true);
    }).onBroadcast(event: 'message_receipt', callback: (payload) {
      final raw = payload['payload'] is Map ? payload['payload'] : payload;
      if (raw is! Map) return;
      final receipt = Map<String, dynamic>.from(raw);
      if (receipt['to'] != selfId || receipt['from'] != peerId) return;
      final id = receipt['message_id'];
      final status = receipt['status'];
      if (id is String && status is String && const {'delivered', 'read'}.contains(status)) {
        onReceipt?.call(id, status);
      }
    }).onBroadcast(event: 'rtc_signal', callback: (payload) {
      final raw = payload['payload'] is Map ? payload['payload'] : payload;
      if (raw is! Map) return;
      final signal = Map<String, dynamic>.from(raw);
      if (signal['to'] != selfId || signal['from'] != peerId) return;
      onSignal(signal);
    });
    final ready = waitForSubscription ? Completer<void>() : null;
    channel.subscribe((status, error) {
      onStatus(error == null ? status.name : '${status.name}: $error');
      final completion = ready;
      if (completion == null) return;
      final state = status.name.toLowerCase();
      if (state == 'subscribed') {
        if (!completion.isCompleted) completion.complete();
      } else if (state == 'channelerror' || state == 'timedout' || state == 'closed') {
        if (!completion.isCompleted) {
          completion.completeError(error ?? StateError('Secure chat subscription failed: ${status.name}'));
        }
      }
    });
    if (ready != null) {
      try {
        await ready.future.timeout(
          const Duration(seconds: 15),
          onTimeout: () => throw TimeoutException('Realtime subscription timed out after 15 seconds.'),
        );
      } catch (error) {
        // Realtime is an acceleration layer, not the durable delivery path.
        // Keep the encrypted session alive so the recipient can still fetch,
        // decrypt, persist, and acknowledge queued envelopes over HTTPS.
        onStatus('Realtime unavailable; encrypted offline delivery remains active. Details: $error');
      }
    }
    final session = LiveChatSession._(
      channel, crypto, peerId, onMessage, onStatus,
      pollPending: autoSyncPending,
    );
    try {
      final receipts = await client
          .from('message_delivery_receipts')
          .select('message_id,status')
          .eq('sender_id', selfId)
          .eq('recipient_id', peerId);
      for (final row in receipts) {
        final id = row['message_id'];
        final receiptStatus = row['status'];
        if (id is String && receiptStatus is String) onReceipt?.call(id, receiptStatus);
      }
    } catch (_) {
      // Realtime receipts still work if durable receipt history is temporarily unavailable.
    }
    if (autoSyncPending) unawaited(session.syncPending(onMessage: onMessage, onStatus: onStatus));
    return session;
  }

  Future<void> send({
    required String peerId,
    required String messageId,
    required String text,
    required DateTime sentAt,
    Map<String, dynamic>? metadata,
  }) async {
    if (_closed) throw StateError('This live chat is closed.');
    final selfId = Supabase.instance.client.auth.currentUser?.id;
    if (selfId == null) throw StateError('Your session has expired. Sign in again.');
    if (peerId != _peerId) {
      throw StateError('The selected contact does not match this encrypted session.');
    }
    final encrypted = await _crypto.encryptMessage(
      messageId: messageId,
      text: text,
      sentAt: sentAt,
      metadata: metadata,
    );
    // Persist the encrypted envelope before attempting live delivery. This is
    // the durable path when the recipient is offline or Realtime disconnects.
    final envelopeId = await _offline.enqueue(
      recipientId: peerId,
      clientMessageId: messageId,
      ciphertext: jsonEncode(encrypted),
      nonce: encrypted['nonce'] as String,
      protocolVersion: 1,
    );
    try {
      await _channel.sendBroadcastMessage(
        event: 'dm_message',
        payload: {...encrypted, '_offline_envelope_id': envelopeId},
      );
    } catch (_) {
      // The queued ciphertext remains available for the recipient's next sync.
    }
  }

  Future<void> syncPending({
    required Future<void> Function(Map<String, dynamic>) onMessage,
    required void Function(String) onStatus,
  }) async {
    if (_closed) return;
    if (_syncInProgress) {
      _syncRequested = true;
      return;
    }
    _syncInProgress = true;
    try {
      await _offline.deliverPending(
        senderId: _peerId,
        decryptAndPersistLocally: (envelope) async {
          final envelopeId = envelope['id']?.toString() ?? 'unknown';
          final clientMessageId = envelope['client_message_id']?.toString() ?? 'unknown';
          var stage = 'decode encrypted envelope';
          try {
            final encoded = envelope['ciphertext'];
            if (encoded is! String) {
              throw const FormatException('Encrypted envelope is missing.');
            }
            final message = Map<String, dynamic>.from(jsonDecode(encoded) as Map);
            if (message['id'] != clientMessageId) {
              throw const FormatException('Envelope ID does not match its encrypted message ID.');
            }
            final selfId = Supabase.instance.client.auth.currentUser?.id;
            if (message['from'] != _peerId || message['to'] != selfId) {
              throw const FormatException('Envelope sender or recipient does not match the signed-in conversation.');
            }
            message['_offline_envelope_id'] = envelopeId;
            stage = 'decrypt message body';
            message['text'] = await _crypto.decryptMessage(message);
            stage = 'decrypt message metadata';
            final metadata = await _crypto.decryptMetadata(message);
            if (metadata != null) message['metadata'] = metadata;
            stage = 'check message expiry';
            if (_metadataExpired(metadata)) return;
            stage = 'save message to local conversation';
            await _messageProcessing.run(
              '${selfId ?? 'unknown'}:$_peerId:$clientMessageId',
              () => onMessage(message),
            );
            if ((message['metadata'] as Map?)?['kind'] != 'reaction') {
              try {
                // A receipt is independent of message persistence. Never undo a
                // successfully saved message just because receipt storage failed.
                await sendReceipt(messageId: message['id'] as String? ?? '', status: 'delivered');
              } catch (error) {
                onStatus('Message $clientMessageId was saved, but its delivery receipt failed: $error');
              }
            }
          } catch (error) {
            throw StateError('Offline delivery failed at "$stage" (envelope $envelopeId, message $clientMessageId): $error');
          }
        },
        onError: (error, envelope) {
          onStatus('Offline message ${envelope['client_message_id'] ?? envelope['id']} remains queued: $error');
        },
      );
    } catch (error) {
      onStatus('Offline message sync will retry: $error');
    } finally {
      _syncInProgress = false;
      if (_syncRequested && !_closed) {
        _syncRequested = false;
        unawaited(syncPending(onMessage: _onMessage, onStatus: _onStatus));
      }
    }
  }

  static bool _metadataExpired(Map<String, dynamic>? metadata) {
    final raw = metadata?['expires_at'];
    if (raw == null) return false;
    if (raw is! String) throw const FormatException('Message expiry metadata is invalid.');
    final expiresAt = DateTime.tryParse(raw);
    if (expiresAt == null) throw const FormatException('Message expiry timestamp is invalid.');
    return !expiresAt.isAfter(DateTime.now().toUtc());
  }

  Future<bool> _peerAllowed() async {
    if (_closed) return false;
    final result = await Supabase.instance.client.rpc(
      'can_message_user',
      params: {'target_user_id': _peerId},
    );
    return result == true;
  }

  Future<void> sendReceipt({required String messageId, required String status}) async {
    if (_closed || !const {'delivered', 'read'}.contains(status)) return;
    final selfId = Supabase.instance.client.auth.currentUser?.id;
    if (selfId == null || messageId.isEmpty) return;
    try { if (!await _peerAllowed()) return; } catch (_) { return; }
    try {
      await Supabase.instance.client.rpc('record_message_receipt', params: {
        'target_sender_id': _peerId,
        'target_message_id': messageId,
        'target_status': status,
      });
    } catch (_) {
      // The realtime acknowledgement remains best-effort during a temporary
      // database outage; the next successful receipt can still be persisted.
    }
    await _channel.sendBroadcastMessage(event: 'message_receipt', payload: {
      'from': selfId, 'to': _peerId, 'message_id': messageId, 'status': status,
    });
  }

  Future<void> sendTyping({required bool active}) async {
    if (_closed) return;
    final preferences = await SharedPreferences.getInstance();
    if (!(preferences.getBool('pref_typing_indicators') ?? true)) return;
    final selfId = Supabase.instance.client.auth.currentUser?.id;
    if (selfId == null) return;
    final now = DateTime.now();
    if (active && now.difference(_lastTypingSent) < const Duration(seconds: 2)) return;
    if (active) {
      _lastTypingSent = now;
      try { if (!await _peerAllowed()) return; } catch (_) { return; }
    } else {
      _lastTypingSent = now;
    }
    await _channel.sendBroadcastMessage(
      event: 'typing',
      payload: {'from': selfId, 'to': _peerId, 'active': active},
    );
  }

  Future<void> ensurePeerAllowed() async {
    if (!await _peerAllowed()) {
      throw StateError('This conversation is blocked or no longer approved.');
    }
  }

  Future<void> sendSignal({
    required String peerId,
    required Map<String, dynamic> signal,
  }) async {
    if (_closed) throw StateError('This live chat is closed.');
    final selfId = Supabase.instance.client.auth.currentUser?.id;
    if (selfId == null) throw StateError('Your session has expired. Sign in again.');
    if (peerId != _peerId) {
      throw StateError('The signalling recipient does not match this private conversation.');
    }
    await ensurePeerAllowed();
    await _channel.sendBroadcastMessage(
      event: 'rtc_signal',
      payload: {'from': selfId, 'to': peerId, 'signal': signal},
    );
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _pollTimer?.cancel();
    await _channel.unsubscribe();
  }
}
