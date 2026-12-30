import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'live_chat_session.dart';

/// Browser-safe peer-to-peer file transfer. File bytes travel over the
/// WebRTC data channel; Supabase is used only for offer/answer/ICE signalling.
class WebDirectFileTransfer {
  WebDirectFileTransfer({
    required this.session,
    required this.peerId,
    required this.onFileReceived,
    required this.onStatus,
    this.onFileStatus,
  });

  final LiveChatSession session;
  final String peerId;
  final Future<void> Function(Stream<List<int>> bytes, int size, String name, String? messageId, String? expiresAt) onFileReceived;
  final void Function(String status) onStatus;
  final void Function(String messageId, String status)? onFileStatus;

  static const int _chunkBytes = 16 * 1024;
  static const int maxFileBytes = 100 * 1024 * 1024;
  RTCPeerConnection? _pc;
  RTCDataChannel? _data;
  Completer<void>? _ready;
  final List<RTCIceCandidate> _pendingCandidates = [];
  StreamController<List<int>>? _incoming;
  Future<void>? _incomingSave;
  String? _incomingName;
  String? _incomingMessageId;
  String? _incomingExpiresAt;
  int _expectedBytes = 0;
  int _receivedBytes = 0;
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
        'type': 'ice', 'candidate': candidate.toMap(),
      }));
    };
    pc.onDataChannel = _bind;
    pc.onConnectionState = (state) => onStatus('Direct transfer: ${state.name}');
    return pc;
  }

  void _bind(RTCDataChannel channel) {
    _data = channel;
    _ready ??= Completer<void>();
    channel.onDataChannelState = (state) {
      if (state == RTCDataChannelState.RTCDataChannelOpen) {
        if (!(_ready?.isCompleted ?? true)) _ready!.complete();
        onStatus('Direct transfer connected');
      } else if (state == RTCDataChannelState.RTCDataChannelClosed) {
        onStatus('Direct transfer disconnected');
      }
    };
    channel.onMessage = (message) => unawaited(_handle(message));
  }

  Future<void> handleSignal(Map<String, dynamic> envelope) async {
    if (_closed || envelope['from'] != peerId || envelope['to'] == null) return;
    final raw = envelope['signal'];
    if (raw is! Map) return;
    final signal = Map<String, dynamic>.from(raw);
    final pc = await _ensurePeer();
    switch (signal['type']) {
      case 'offer':
        final description = Map<String, dynamic>.from(signal['description'] as Map);
        await pc.setRemoteDescription(RTCSessionDescription(
          description['sdp'] as String?, description['type'] as String?,
        ));
        await _flushCandidates();
        final answer = await pc.createAnswer();
        await pc.setLocalDescription(answer);
        await session.sendSignal(peerId: peerId, signal: {
          'type': 'answer', 'description': {'sdp': answer.sdp, 'type': answer.type},
        });
        break;
      case 'answer':
        final description = Map<String, dynamic>.from(signal['description'] as Map);
        await pc.setRemoteDescription(RTCSessionDescription(
          description['sdp'] as String?, description['type'] as String?,
        ));
        await _flushCandidates();
        break;
      case 'ice':
        final candidate = Map<String, dynamic>.from(signal['candidate'] as Map);
        final ice = RTCIceCandidate(
          candidate['candidate'] as String?,
          candidate['sdpMid'] as String?,
          candidate['sdpMLineIndex'] as int?,
        );
        if (await pc.getRemoteDescription() == null) {
          _pendingCandidates.add(ice);
        } else {
          await pc.addCandidate(ice);
        }
        break;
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
      _ready = Completer<void>();
      final channel = await pc.createDataChannel(
        'mickey-files', RTCDataChannelInit()..ordered = true,
      );
      _bind(channel);
    }
    final offer = await pc.createOffer();
    await pc.setLocalDescription(offer);
    await session.sendSignal(peerId: peerId, signal: {
      'type': 'offer', 'description': {'sdp': offer.sdp, 'type': offer.type},
    });
  }

  static Stream<Uint8List> chunkForTransport(Stream<List<int>> source, {int chunkBytes = _chunkBytes}) {
    if (chunkBytes < 1) throw ArgumentError.value(chunkBytes, 'chunkBytes');
    return _chunkStream(source, chunkBytes);
  }

  static Stream<Uint8List> _chunkStream(Stream<List<int>> source, int chunkBytes) async* {
    final pending = <int>[];
    await for (final block in source) {
      var offset = 0;
      while (offset < block.length) {
        final take = (block.length - offset).clamp(0, chunkBytes - pending.length).toInt();
        pending.addAll(block.skip(offset).take(take));
        offset += take;
        if (pending.length == chunkBytes) {
          yield Uint8List.fromList(pending);
          pending.clear();
        }
      }
    }
    if (pending.isNotEmpty) yield Uint8List.fromList(pending);
  }

  Future<void> sendBytes({required Uint8List bytes, required String name, String? messageId, String? expiresAt}) =>
      sendStream(bytes: Stream<List<int>>.value(bytes), size: bytes.length, name: name, messageId: messageId, expiresAt: expiresAt);

  Future<void> sendStream({required Stream<List<int>> bytes, required int size, required String name, String? messageId, String? expiresAt}) async {
    if (_closed) throw StateError('Direct transfer is closed.');
    await session.ensurePeerAllowed();
    if (size < 1 || size > maxFileBytes) throw StateError('Direct transfers must be between 1 byte and 100 MB.');
    final safeName = name.trim();
    if (safeName.isEmpty || safeName.length > 180) {
      throw StateError('The selected file name is invalid.');
    }
    if (_data == null || _data!.state != RTCDataChannelState.RTCDataChannelOpen) {
      await _createOffer();
    }
    await (_ready ??= Completer<void>()).future.timeout(
      const Duration(seconds: 45),
      onTimeout: () => throw TimeoutException(
        'The other person did not accept the file transfer. Keep both chats open and retry.',
      ),
    );
    final channel = _data!;
    await channel.send(RTCDataChannelMessage(jsonEncode({
      'type': 'file_start', 'name': safeName, 'size': size,
      if (messageId != null) 'message_id': messageId,
      if (expiresAt != null) 'expires_at': expiresAt,
    })));
    var sent = 0;
    await for (final chunk in chunkForTransport(bytes)) {
      if (channel.state != RTCDataChannelState.RTCDataChannelOpen) {
        throw StateError('Direct connection closed before the file finished.');
      }
      await channel.send(RTCDataChannelMessage.fromBinary(chunk));
      sent += chunk.length;
      if (sent % (256 * 1024) == 0) {
        while ((await channel.getBufferedAmount()) > 512 * 1024) {
          if (channel.state != RTCDataChannelState.RTCDataChannelOpen) throw StateError('Direct connection closed before the file finished.');
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      }
    }
    if (sent != size) throw StateError('File stream size changed during transfer ($sent of $size bytes).');
    await channel.send(RTCDataChannelMessage(jsonEncode({'type': 'file_end'})));
    onStatus('Sent $safeName · $sent bytes');
  }

  Future<void> _handle(RTCDataChannelMessage message) async {
    if (message.isBinary) {
      final incoming = _incoming;
      if (incoming == null) return;
      if (_receivedBytes + message.binary.length > _expectedBytes) {
        await _discardIncoming();
        onStatus('Incoming file rejected: received more data than declared.');
        await _data?.send(RTCDataChannelMessage(jsonEncode({'type': 'file_reject', 'reason': 'Received more data than declared.'})));
        return;
      }
      incoming.add(message.binary);
      _receivedBytes += message.binary.length;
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
    } else if (event['type'] == 'file_reject') {
      final messageId = event['message_id'];
      if (messageId is String) onFileStatus?.call(messageId, 'failed');
      onStatus('Recipient rejected the file: ${event['reason'] ?? 'unsupported size or format'}');
    } else if (event['type'] == 'file_start') {
      await _discardIncoming();
      final size = (event['size'] as num?)?.toInt() ?? -1;
      final name = event['name'] as String?;
      final incomingMessageId = event['message_id'];
      final incomingExpiresAt = event['expires_at'];
      final expiry = incomingExpiresAt is String ? DateTime.tryParse(incomingExpiresAt) : null;
      final invalidExpiry = incomingExpiresAt != null &&
          (incomingExpiresAt is! String || expiry == null || !expiry.isAfter(DateTime.now().toUtc()));
      if (size < 1 || size > maxFileBytes || name == null ||
          name.trim().isEmpty || name.length > 180 ||
          (incomingMessageId != null && (incomingMessageId is! String || incomingMessageId.length > 64)) || invalidExpiry) {
        onStatus('Incoming file rejected: invalid name or size.');
        await _data?.send(RTCDataChannelMessage(jsonEncode({'type': 'file_reject', 'message_id': event['message_id'], 'reason': 'Invalid file metadata or unsupported size (maximum 100 MB).'})));
        return;
      }
      _incoming = StreamController<List<int>>();
      _incomingName = name;
      _incomingMessageId = incomingMessageId as String?;
      _incomingExpiresAt = incomingExpiresAt as String?;
      _expectedBytes = size;
      _receivedBytes = 0;
      _incomingSave = onFileReceived(_incoming!.stream, size, name, _incomingMessageId, _incomingExpiresAt);
      onStatus('Receiving $name…');
    } else if (event['type'] == 'file_end') {
      final controller = _incoming;
      final save = _incomingSave;
      final name = _incomingName;
      final messageId = _incomingMessageId;
      final expiresAt = _incomingExpiresAt;
      final expected = _expectedBytes;
      final received = _receivedBytes;
      _resetIncoming();
      if (controller == null || save == null || name == null || received != expected) {
        await controller?.close();
        if (save != null) { try { await save; } catch (_) {} }
        onStatus('Transfer incomplete; file was not saved.');
        await _data?.send(RTCDataChannelMessage(jsonEncode({'type': 'file_reject', 'message_id': messageId, 'reason': 'Transfer was incomplete.'})));
        return;
      }
      if (expiresAt != null && !(DateTime.tryParse(expiresAt)?.isAfter(DateTime.now().toUtc()) ?? false)) {
        await controller.close();
        try { await save; } catch (_) {}
        onStatus('File expired before transfer completed.');
        await _data?.send(RTCDataChannelMessage(jsonEncode({'type': 'file_reject', 'message_id': messageId, 'reason': 'File expired before transfer completed.'})));
        return;
      }
      try {
        await controller.close();
        await save;
        onStatus('Received $name · $expected bytes');
        await _data?.send(RTCDataChannelMessage(jsonEncode({'type': 'file_received', 'message_id': messageId})));
      } catch (error) {
        onStatus('Could not save received file: $error');
        await _data?.send(RTCDataChannelMessage(jsonEncode({'type': 'file_reject', 'message_id': messageId, 'reason': 'The browser could not save the file.'})));
      }
    }
  }

  void _resetIncoming() {
    _incoming = null;
    _incomingSave = null;
    _incomingName = null;
    _incomingMessageId = null;
    _incomingExpiresAt = null;
    _expectedBytes = 0;
    _receivedBytes = 0;
  }

  Future<void> _discardIncoming() async {
    final controller = _incoming;
    final save = _incomingSave;
    _resetIncoming();
    await controller?.close();
    if (save != null) { try { await save; } catch (_) {} }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _discardIncoming();
    await _data?.close();
    await _pc?.close();
    await _pc?.dispose();
  }
}
