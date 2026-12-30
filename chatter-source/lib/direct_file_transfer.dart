import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'live_chat_session.dart';

/// Direct peer-to-peer file transfer over a WebRTC data channel.
/// Supabase carries only offer/answer/ICE signalling; file bytes never go to Supabase.
class DirectFileTransfer {
  DirectFileTransfer({
    required this.session,
    required this.peerId,
    required this.onFileReceived,
    required this.onStatus,
    this.onFileStatus,
  });

  final LiveChatSession session;
  final String peerId;
  final Future<void> Function(String path, String name, int size, String? messageId, String? expiresAt) onFileReceived;
  final void Function(String status) onStatus;
  final void Function(String messageId, String status)? onFileStatus;

  RTCPeerConnection? _pc;
  RTCDataChannel? _data;
  final List<RTCIceCandidate> _pendingCandidates = [];
  Completer<void>? _channelReady;
  IOSink? _incomingSink;
  File? _incomingFile;
  String? _incomingName;
  String? _incomingMessageId;
  String? _incomingExpiresAt;
  int _incomingSize = 0;
  int _receivedSize = 0;
  bool _closed = false;

  Future<RTCPeerConnection> _ensurePeer() async {
    if (_pc != null) return _pc!;
    final iceServers = <Map<String, dynamic>>[
      {'urls': 'stun:stun.l.google.com:19302'},
      {'urls': 'stun:stun1.l.google.com:19302'},
      {'urls': 'stun:stun.cloudflare.com:3478'},
    ];
    try {
      final response = await Supabase.instance.client.functions.invoke('turn-credentials');
      final data = response.data;
      final servers = data is Map ? data['iceServers'] : null;
      if (servers is List) {
        iceServers.addAll(servers.whereType<Map>().map((server) => Map<String, dynamic>.from(server)));
      }
    } catch (_) {
      // STUN-only fallback keeps direct transfer available when TURN is offline.
    }
    final pc = await createPeerConnection({
      'iceServers': iceServers,
      'sdpSemantics': 'unified-plan',
    });
    _pc = pc;
    pc.onIceCandidate = (candidate) {
      if (candidate.candidate == null) return;
      unawaited(session.sendSignal(peerId: peerId, signal: {
        'type': 'ice',
        'candidate': candidate.toMap(),
      }));
    };
    pc.onDataChannel = (channel) => _bindDataChannel(channel);
    pc.onConnectionState = (state) {
      onStatus('Peer connection: ${state.name}');
    };
    return pc;
  }

  void _bindDataChannel(RTCDataChannel channel) {
    _data = channel;
    _channelReady ??= Completer<void>();
    channel.onDataChannelState = (state) {
      if (state == RTCDataChannelState.RTCDataChannelOpen) {
        if (!(_channelReady?.isCompleted ?? true)) _channelReady!.complete();
        onStatus('Direct transfer connected');
      } else if (state == RTCDataChannelState.RTCDataChannelClosed) {
        onStatus('Direct transfer disconnected');
      }
    };
    channel.onMessage = (message) {
      unawaited(_handleData(message));
    };
  }

  Future<void> handleSignal(Map<String, dynamic> envelope) async {
    if (_closed) return;
    final signal = envelope['signal'];
    if (signal is! Map) return;
    final data = Map<String, dynamic>.from(signal);
    final type = data['type'];
    final pc = await _ensurePeer();
    if (type == 'offer') {
      final description = data['description'] as Map;
      await pc.setRemoteDescription(RTCSessionDescription(
        description['sdp'] as String?,
        description['type'] as String?,
      ));
      await _flushCandidates();
      final answer = await pc.createAnswer();
      await pc.setLocalDescription(answer);
      await session.sendSignal(peerId: peerId, signal: {
        'type': 'answer',
        'description': {'sdp': answer.sdp, 'type': answer.type},
      });
    } else if (type == 'answer') {
      final description = data['description'] as Map;
      await pc.setRemoteDescription(RTCSessionDescription(
        description['sdp'] as String?,
        description['type'] as String?,
      ));
      await _flushCandidates();
    } else if (type == 'ice') {
      final candidate = Map<String, dynamic>.from(data['candidate'] as Map);
      final ice = RTCIceCandidate(
        candidate['candidate'] as String?,
        candidate['sdpMid'] as String?,
        candidate['sdpMLineIndex'] as int?,
      );
      final remote = await pc.getRemoteDescription();
      if (remote == null) {
        _pendingCandidates.add(ice);
      } else {
        await pc.addCandidate(ice);
      }
    }
  }

  Future<void> _flushCandidates() async {
    final pc = _pc;
    if (pc == null) return;
    for (final candidate in _pendingCandidates) {
      await pc.addCandidate(candidate);
    }
    _pendingCandidates.clear();
  }

  Future<void> _createOffer() async {
    final pc = await _ensurePeer();
    if (_data == null) {
      _channelReady = Completer<void>();
      final channel = await pc.createDataChannel(
        'mickey-files',
        RTCDataChannelInit()..ordered = true,
      );
      _bindDataChannel(channel);
    }
    final offer = await pc.createOffer();
    await pc.setLocalDescription(offer);
    await session.sendSignal(peerId: peerId, signal: {
      'type': 'offer',
      'description': {'sdp': offer.sdp, 'type': offer.type},
    });
  }

  Future<void> sendFile({
    required String path,
    required String name,
    required int size,
    String? messageId,
    String? expiresAt,
  }) async {
    if (_closed) throw StateError('Direct transfer is closed.');
    await session.ensurePeerAllowed();
    final file = File(path);
    if (size < 1) {
      throw StateError('The selected file is empty.');
    }
    if (!await file.exists() || await file.length() != size) {
      throw StateError('The original file changed before transfer.');
    }
    if (_data == null || _data!.state != RTCDataChannelState.RTCDataChannelOpen) {
      await _createOffer();
    }
    final ready = _channelReady ??= Completer<void>();
    await ready.future.timeout(const Duration(seconds: 45), onTimeout: () {
      throw TimeoutException('The other device did not accept the direct transfer. Keep both chat screens open and try again.');
    });

    final channel = _data!;
    await channel.send(RTCDataChannelMessage(jsonEncode({
      'type': 'file_start',
      'name': name,
      'size': size,
      if (messageId != null) 'message_id': messageId,
      if (expiresAt != null) 'expires_at': expiresAt,
    })));
    var sent = 0;
    await for (final block in file.openRead()) {
      var offset = 0;
      while (offset < block.length) {
        final end = (offset + 16 * 1024).clamp(0, block.length).toInt();
        final chunk = Uint8List.fromList(block.sublist(offset, end));
        await channel.send(RTCDataChannelMessage.fromBinary(chunk));
        offset = end;
        sent += chunk.length;
        // Keep the native WebRTC send queue bounded on slower mobile links.
        if (sent % (256 * 1024) < chunk.length) {
          while ((await channel.getBufferedAmount()) > 512 * 1024) {
            if (channel.state != RTCDataChannelState.RTCDataChannelOpen) throw StateError('Direct connection closed before the file finished.');
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        }
      }
      if (channel.state != RTCDataChannelState.RTCDataChannelOpen) {
        throw StateError('Direct connection closed before the file finished.');
      }
    }
    await channel.send(RTCDataChannelMessage(jsonEncode({'type': 'file_end'})));
    if (sent != size) throw StateError('Transfer size did not match the original file.');
    onStatus('Sent $name · $sent bytes');
  }

  Future<void> _handleData(RTCDataChannelMessage message) async {
    if (message.isBinary) {
      final sink = _incomingSink;
      if (sink == null) return;
      sink.add(message.binary);
      _receivedSize += message.binary.length;
      return;
    }
    Map<String, dynamic> event;
    try {
      event = Map<String, dynamic>.from(jsonDecode(message.text) as Map);
    } catch (_) {
      return;
    }
    if (event['type'] == 'file_received') {
      final messageId = event['message_id'];
      if (messageId is String) onFileStatus?.call(messageId, 'delivered');
      onStatus('Recipient saved the file');
      return;
    }
    if (event['type'] == 'file_reject') {
      final messageId = event['message_id'];
      if (messageId is String) onFileStatus?.call(messageId, 'failed');
      onStatus('Recipient rejected the file: ${event['reason'] ?? 'unsupported size or format'}');
      return;
    }
    if (event['type'] == 'file_start') {
      await _discardPartial();
      final declaredSize = (event['size'] as num?)?.toInt() ?? -1;
      final incomingName = event['name'] as String?;
      final incomingMessageId = event['message_id'];
      final incomingExpiresAt = event['expires_at'];
      final expiry = incomingExpiresAt is String ? DateTime.tryParse(incomingExpiresAt) : null;
      final invalidExpiry = incomingExpiresAt != null &&
          (incomingExpiresAt is! String || expiry == null || !expiry.isAfter(DateTime.now().toUtc()));
      if (declaredSize < 1 || incomingName == null ||
          incomingName.isEmpty || incomingName.length > 180 ||
          (incomingMessageId != null && (incomingMessageId is! String || incomingMessageId.length > 64)) || invalidExpiry) {
        onStatus('Incoming file rejected: invalid name or size.');
        await _data?.send(RTCDataChannelMessage(jsonEncode({'type': 'file_reject', 'message_id': event['message_id'], 'reason': 'Android file size or name limit.'})));
        return;
      }
      final temp = Directory.systemTemp;
      final name = incomingName.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
      _incomingFile = File('${temp.path}/mickey-in-${DateTime.now().microsecondsSinceEpoch}-$name');
      _incomingSink = _incomingFile!.openWrite();
      _incomingName = incomingName;
      _incomingMessageId = incomingMessageId as String?;
      _incomingExpiresAt = incomingExpiresAt as String?;
      _incomingSize = declaredSize;
      _receivedSize = 0;
      onStatus('Receiving $_incomingName…');
    } else if (event['type'] == 'file_end') {
      final sink = _incomingSink;
      final file = _incomingFile;
      final name = _incomingName;
      final messageId = _incomingMessageId;
      final expiresAt = _incomingExpiresAt;
      final expected = _incomingSize;
      final received = _receivedSize;
      _incomingSink = null;
      _incomingFile = null;
      _incomingName = null;
      _incomingMessageId = null;
      _incomingExpiresAt = null;
      if (sink != null) await sink.close();
      if (file == null || name == null || received != expected || await file.length() != expected) {
        if (file != null && await file.exists()) await file.delete();
        onStatus('Transfer incomplete; original file was not saved.');
        await _data?.send(RTCDataChannelMessage(jsonEncode({'type': 'file_reject', 'message_id': messageId, 'reason': 'Transfer was incomplete.'})));
        return;
      }
      if (expiresAt != null && !(DateTime.tryParse(expiresAt)?.isAfter(DateTime.now().toUtc()) ?? false)) {
        if (await file.exists()) await file.delete();
        onStatus('File expired before transfer completed.');
        await _data?.send(RTCDataChannelMessage(jsonEncode({'type': 'file_reject', 'message_id': messageId, 'reason': 'File expired before transfer completed.'})));
        return;
      }
      try {
        await onFileReceived(file.path, name, expected, messageId, expiresAt);
        onStatus('Received $name · $expected bytes');
        await _data?.send(RTCDataChannelMessage(jsonEncode({'type': 'file_received', 'message_id': messageId})));
      } catch (error) {
        onStatus('Could not save received file: $error');
        await _data?.send(RTCDataChannelMessage(jsonEncode({'type': 'file_reject', 'message_id': messageId, 'reason': 'The receiving device could not save the file.'})));
      } finally {
        if (await file.exists()) await file.delete();
      }
    }
  }

  Future<void> _discardPartial() async {
    final sink = _incomingSink;
    final file = _incomingFile;
    _incomingSink = null;
    _incomingFile = null;
    if (sink != null) await sink.close();
    if (file != null && await file.exists()) await file.delete();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _discardPartial();
    await _data?.close();
    await _pc?.close();
    await _pc?.dispose();
  }
}
