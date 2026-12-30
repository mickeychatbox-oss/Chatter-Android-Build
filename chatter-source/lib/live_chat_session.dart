import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'backend_retry.dart';
import 'message_transport_v2.dart';
import 'message_transport_v2_crypto.dart';

/// Legacy receipt broadcast helper retained only for pre-v2 message history.
Future<void> sessionReceipt(
  RealtimeChannel channel,
  String from,
  String to,
  String? messageId,
  String status,
) async {
  if (messageId == null || messageId.isEmpty) return;
  await BackendRetry.run(() => Supabase.instance.client.rpc(
    'record_message_receipt',
    params: {
      'target_sender_id': to,
      'target_message_id': messageId,
      'target_status': status,
    },
  ));
  try {
    await channel.sendBroadcastMessage(
      event: 'message_receipt',
      payload: {
        'from': from,
        'to': to,
        'message_id': messageId,
        'status': status,
      },
    );
  } catch (_) {}
}

/// Realtime signaling channel only. Direct-message payloads are no longer
/// sent or received here; MessageTransportV2 owns durable DM delivery.
class LiveChatSession {
  /// Optional owner-level handler for messages from peers other than the
  /// currently open conversation. Web uses this to persist the whole inbox.
  static Future<void> Function(Map<String, dynamic>)? globalIncomingHandler;

  LiveChatSession._(this._channel, this._peerId, this._onMessage);

  final RealtimeChannel _channel;
  final String _peerId;
  MessageTransportV2? _transport;
  Future<MessageTransportV2>? _transportReady;
  Future<void> Function(Map<String, dynamic>)? _onMessage;
  bool _closed = false;
  bool? _cachedPeerPermission;
  DateTime? _peerPermissionExpiresAt;
  DateTime _lastTypingSent = DateTime.fromMillisecondsSinceEpoch(0);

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
    required void Function(Map<String, dynamic>) onSignal,
    required void Function(String) onStatus,
    void Function(bool)? onTyping,
    void Function(String, String)? onReceipt,
    Future<void> Function(Map<String, dynamic>)? onMessage,
    bool autoSyncPending = false,
    bool waitForSubscription = false,
  }) async {
    final client = Supabase.instance.client;
    final selfId = client.auth.currentUser?.id;
    if (selfId == null) throw StateError('Sign in before opening a chat channel.');
    if (peerId == selfId) throw ArgumentError('A chat cannot target your own account.');
    final channel = client.channel(
      topicFor(selfId, peerId),
      opts: const RealtimeChannelConfig(private: true),
    );
    channel
      ..onBroadcast(event: 'typing', callback: (payload) {
        final raw = payload['payload'] is Map ? payload['payload'] : payload;
        if (raw is! Map) return;
        final typing = Map<String, dynamic>.from(raw);
        if (typing['to'] != selfId || typing['from'] != peerId) return;
        onTyping?.call(typing['active'] == true);
      })
      ..onBroadcast(event: 'message_receipt', callback: (payload) {
        final raw = payload['payload'] is Map ? payload['payload'] : payload;
        if (raw is! Map) return;
        final receipt = Map<String, dynamic>.from(raw);
        if (receipt['to'] != selfId || receipt['from'] != peerId) return;
        final id = receipt['message_id'];
        final status = receipt['status'];
        if (id is String && status is String &&
            const {'delivered', 'read'}.contains(status)) {
          onReceipt?.call(id, status);
        }
      })
      ..onBroadcast(event: 'rtc_signal', callback: (payload) {
        final raw = payload['payload'] is Map ? payload['payload'] : payload;
        if (raw is! Map) return;
        final signal = Map<String, dynamic>.from(raw);
        if (signal['to'] != selfId || signal['from'] != peerId) return;
        onSignal(signal);
      });

    final ready = waitForSubscription ? Completer<void>() : null;
    channel.subscribe((status, error) {
      final connectionState = status.name.toLowerCase();
      onStatus(connectionState == 'subscribed' ? 'Connected' :
          const {'channelerror', 'timedout', 'closed'}.contains(connectionState) ? 'Reconnecting…' : '');
      final completion = ready;
      if (completion == null) return;
      final state = status.name.toLowerCase();
      if (state == 'subscribed') {
        if (!completion.isCompleted) completion.complete();
      } else if (state == 'channelerror' || state == 'timedout' || state == 'closed') {
        if (!completion.isCompleted) {
          completion.completeError(error ?? StateError('Realtime signaling failed: ${status.name}'));
        }
      }
    });
    if (ready != null) {
      try {
        await ready.future.timeout(
          const Duration(seconds: 15),
          onTimeout: () => throw TimeoutException('Realtime signaling timed out after 15 seconds.'),
        );
      } catch (error) {
        onStatus('Reconnecting…');
      }
    }

    final session = LiveChatSession._(channel, peerId, onMessage);
    if (autoSyncPending) await session.syncPending();
    return session;
  }

  Future<MessageTransportV2> _ensureTransport() async {
    final ready = _transport;
    if (ready != null) return ready;
    final pending = _transportReady;
    if (pending != null) return pending;
    final created = () async {
      final client = Supabase.instance.client;
      final platform = kIsWeb
          ? 'web'
          : defaultTargetPlatform == TargetPlatform.android
              ? 'android'
              : defaultTargetPlatform == TargetPlatform.iOS
                  ? 'ios'
                  : 'other';
      final crypto = await MessageTransportV2Crypto.open(
        client: client,
        platform: platform,
      );
      final transport = MessageTransportV2(
        client: client,
        deviceId: crypto.deviceId,
        platform: crypto.platform,
        devicePublicKey: crypto.publicKey,
        encrypt: crypto.encryptEnvelope,
        decrypt: crypto.decryptEnvelope,
        persistIncoming: (message) async {
          if (message['from'] == _peerId) {
            final handler = _onMessage;
            if (handler == null) {
              throw StateError('No durable message persistence handler is attached.');
            }
            await handler(message);
            return;
          }
          final globalHandler = LiveChatSession.globalIncomingHandler;
          if (globalHandler == null) {
            throw StateError('No inbox-level persistence handler is attached for another contact.');
          }
          await globalHandler(message);
        },
      );
      await transport.registerDevice();
      return transport;
    }();
    _transportReady = created;
    try {
      final transport = await created;
      _transport = transport;
      return transport;
    } catch (_) {
      if (identical(_transportReady, created)) _transportReady = null;
      rethrow;
    }
  }

  Future<bool> _peerAllowed() async {
    if (_closed) return false;
    final now = DateTime.now();
    final expiresAt = _peerPermissionExpiresAt;
    final cached = _cachedPeerPermission;
    if (cached != null && expiresAt != null && now.isBefore(expiresAt)) {
      return cached;
    }
    final result = await BackendRetry.run(() => Supabase.instance.client.rpc(
      'can_message_user',
      params: {'target_user_id': _peerId},
    ));
    final allowed = result == true;
    _cachedPeerPermission = allowed;
    _peerPermissionExpiresAt = now.add(Duration(seconds: allowed ? 8 : 2));
    return allowed;
  }

  Future<void> sendReceipt({required String messageId, required String status}) async {
    if (_closed || !const {'delivered', 'read'}.contains(status) || messageId.isEmpty) return;
    if (status == 'read') {
      try {
        final transport = await _ensureTransport();
        await transport.markRead(senderId: _peerId, messageId: messageId);
        return;
      } catch (_) {
        // Compatibility for messages received before transport v2.
      }
    }
    final selfId = Supabase.instance.client.auth.currentUser?.id;
    if (selfId == null) return;
    await BackendRetry.run(() => Supabase.instance.client.rpc(
      'record_message_receipt',
      params: {
        'target_sender_id': _peerId,
        'target_message_id': messageId,
        'target_status': status,
      },
    ));
    try {
      await _channel.sendBroadcastMessage(
        event: 'message_receipt',
        payload: {
          'from': selfId,
          'to': _peerId,
          'message_id': messageId,
          'status': status,
        },
      );
    } catch (_) {}
  }

  Future<void> send({
    required String peerId,
    required String messageId,
    required String text,
    required DateTime sentAt,
    Map<String, dynamic>? metadata,
  }) async {
    if (_closed) throw StateError('This chat session is closed.');
    if (peerId != _peerId) {
      throw StateError('The message recipient does not match this private conversation.');
    }
    await ensurePeerAllowed();
    final transport = await _ensureTransport();
    await transport.send(
      recipientId: peerId,
      messageId: messageId,
      plaintext: text,
      metadata: metadata,
    );
  }

  Future<int> syncPending({
    Future<void> Function(Map<String, dynamic>)? onMessage,
    void Function(String)? onStatus,
  }) async {
    if (_closed) return 0;
    if (onMessage != null) _onMessage = onMessage;
    final transport = await _ensureTransport();
    final count = await transport.drainInbox();
    onStatus?.call('Synchronized $count durable messages.');
    return count;
  }

  Future<List<Map<String, dynamic>>> fetchSentReceipts() async =>
      (await _ensureTransport()).fetchSentReceipts();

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
    await _channel.unsubscribe();
  }
}
