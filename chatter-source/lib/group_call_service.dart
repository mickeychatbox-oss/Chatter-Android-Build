import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Authenticated group-call room and signalling persistence.
/// SDP/ICE payloads are routed only between participants; they are not chat content.
class GroupCallService {
  GroupCallService({SupabaseClient? client}) : _client = client ?? Supabase.instance.client;
  final SupabaseClient _client;
  String get _userId {
    final id = _client.auth.currentUser?.id;
    if (id == null) throw StateError('Sign in before starting a call.');
    return id;
  }

  Future<String> createGroupCall({
    required String groupId,
    required String mediaType,
    required List<String> memberIds,
  }) async {
    if (!const {'audio', 'video'}.contains(mediaType)) {
      throw ArgumentError.value(mediaType, 'mediaType');
    }
    final invitees = ({_userId, ...memberIds});
    if (invitees.length > 8) {
      throw ArgumentError('Group calls currently support up to 8 participants, including you.');
    }
    final room = await _client.from('call_rooms').insert({
      'group_id': groupId,
      'created_by': _userId,
      'media_type': mediaType,
      'status': 'ringing',
    }).select('id').single();
    final roomId = room['id'] as String;
    final participants = invitees
        .map((id) => {'room_id': roomId, 'user_id': id}).toList();
    try {
      await _client.from('call_participants').insert(participants);
    } catch (_) {
      await _client.from('call_rooms').delete().eq('id', roomId);
      rethrow;
    }
    await _notifyCallInvitees(roomId);
    return roomId;
  }

  Future<String> createDirectCall({
    required String peerId,
    required String mediaType,
  }) async {
    if (!const {'audio', 'video'}.contains(mediaType)) {
      throw ArgumentError.value(mediaType, 'mediaType');
    }
    final roomId = await _client.rpc('create_direct_call', params: {
      'p_peer_id': peerId,
      'p_media_type': mediaType,
    });
    final id = roomId as String;
    await _notifyCallInvitees(id);
    return id;
  }

  Future<void> _notifyCallInvitees(String roomId) async {
    try {
      final response = await _client.functions.invoke(
        'send-call-push',
        body: {'room_id': roomId},
      );
      final data = response.data;
      if (response.status < 200 || response.status >= 300) {
        debugPrint('Call push endpoint returned HTTP ${response.status}.');
        return;
      }
      if (data is Map) {
        final sent = data['sent'];
        final failed = data['failed'];
        if (sent is num && sent == 0) {
          debugPrint('Call push was not dispatched: ${data['reason'] ?? 'no eligible push devices'}');
        } else if (failed is num && failed > 0) {
          debugPrint('Call push dispatch partially failed: sent=$sent failed=$failed.');
        } else {
          debugPrint('Call push dispatch accepted by FCM: sent=$sent.');
        }
      } else {
        debugPrint('Call push endpoint returned an unexpected response.');
      }
    } catch (error) {
      // Keep the durable call room and foreground Realtime invitation alive.
      // The diagnostic makes a failed background notification visible in logs.
      debugPrint('Call push dispatch failed: $error');
    }
  }

  Future<void> join(String roomId) async {
    // Call creation pre-registers every invited participant. Update that row
    // instead of upserting: INSERT ... ON CONFLICT still runs the INSERT RLS
    // check, which correctly rejects a participant trying to invite themselves.
    final participant = await _client.from('call_participants').update({
      'joined_at': DateTime.now().toUtc().toIso8601String(),
      'left_at': null,
    }).eq('room_id', roomId).eq('user_id', _userId)
      .select('room_id').maybeSingle();
    if (participant == null) {
      throw StateError('You are not invited to this call.');
    }
  }

  Future<void> activate(String roomId) async {
    await _client.rpc('activate_call_room', params: {'p_room_id': roomId});
  }

  Future<void> markConnected(String roomId) async {
    await _client.rpc('mark_call_connected', params: {'p_room_id': roomId});
  }

  Future<void> decline(String roomId) async {
    await _client.rpc('decline_call_room', params: {'p_room_id': roomId});
  }

  Future<void> timeoutDirectCall(String roomId) async {
    await _client.rpc('timeout_direct_call_room', params: {'p_room_id': roomId});
  }

  Future<void> sendSignal({
    required String roomId,
    required String recipientId,
    required Map<String, dynamic> signal,
  }) async {
    await _client.from('call_signals').insert({
      'room_id': roomId,
      'sender_id': _userId,
      'recipient_id': recipientId,
      'signal': signal,
    });
  }

  /// Poll durable call signals while a call is active. Postgres Changes can
  /// silently stop delivering during mobile backgrounding or a websocket
  /// reconnect; polling the persisted rows ensures offers, answers and ICE
  /// candidates are still picked up after the connection returns.
  Stream<List<Map<String, dynamic>>> watchSignals(String roomId) {
    final recipientId = _userId;
    late final StreamController<List<Map<String, dynamic>>> controller;
    Timer? timer;
    var polling = false;
    var closed = false;
    var lastSeenId = 0;

    Future<void> poll() async {
      if (closed || polling) return;
      polling = true;
      try {
        final rows = await _client.from('call_signals')
            .select('id,room_id,sender_id,recipient_id,signal,created_at')
            .eq('room_id', roomId)
            .eq('recipient_id', recipientId)
            .gt('id', lastSeenId)
            .order('id', ascending: true)
            .limit(250);
        final pending = <Map<String, dynamic>>[];
        for (final row in rows) {
          final rawId = row['id'];
          final id = rawId is num ? rawId.toInt() : int.tryParse(rawId?.toString() ?? '');
          if (id != null && id > lastSeenId) {
            lastSeenId = id;
            pending.add(Map<String, dynamic>.from(row));
          }
        }
        if (!closed && pending.isNotEmpty) controller.add(pending);
      } catch (error, stack) {
        // Keep polling after transient network/RLS failures. The next tick
        // retries without terminating the call screen's signal subscription.
        if (!closed) controller.addError(error, stack);
      } finally {
        polling = false;
      }
    }

    controller = StreamController<List<Map<String, dynamic>>>(
      onListen: () {
        unawaited(poll());
        timer = Timer.periodic(const Duration(seconds: 1), (_) => unawaited(poll()));
      },
      onCancel: () {
        closed = true;
        timer?.cancel();
      },
    );
    return controller.stream;
  }

  Stream<Map<String, dynamic>?> watchRoom(String roomId) {
    return _client.from('call_rooms').stream(primaryKey: ['id'])
        .eq('id', roomId)
        .map((rows) => rows.isEmpty ? null : Map<String, dynamic>.from(rows.first));
  }

  Future<void> end(String roomId) async {
    await _client.rpc('leave_call_room', params: {
      'p_room_id': roomId,
      'p_end_for_all': true,
    });
  }

  Future<void> leave(String roomId) async {
    await _client.rpc('leave_call_room', params: {
      'p_room_id': roomId,
      'p_end_for_all': false,
    });
  }
}
