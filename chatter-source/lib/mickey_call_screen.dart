import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:cross_file/cross_file.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'file_export.dart';
import 'group_call_service.dart';

/// WebRTC mesh call surface for direct and small-group rooms.
/// TURN credentials are fetched per session and are never embedded in the APK.
class MickeyCallScreen extends StatefulWidget {
  const MickeyCallScreen({
    super.key,
    required this.roomId,
    required this.participantIds,
    required this.mediaType,
    required this.initiator,
  });
  final String roomId;
  final List<String> participantIds;
  final String mediaType;
  final bool initiator;

  @override
  State<MickeyCallScreen> createState() => _MickeyCallScreenState();
}

class _MickeyCallScreenState extends State<MickeyCallScreen> {
  final GroupCallService _service = GroupCallService();
  final RTCVideoRenderer _localRenderer = RTCVideoRenderer();
  final Map<String, RTCPeerConnection> _peers = {};
  final Map<String, Future<RTCPeerConnection>> _peerCreations = {};
  final Map<String, RTCVideoRenderer> _remoteRenderers = {};
  final Set<String> _processedSignals = {};
  final Set<String> _queuedSignals = {};
  final Map<String, Map<String, dynamic>> _retrySignals = {};
  final Map<String, int> _signalAttempts = {};
  final Map<String, List<RTCIceCandidate>> _pendingIce = {};
  Future<void> _signalQueue = Future<void>.value();
  Timer? _signalRetryTimer;
  StreamSubscription<List<Map<String, dynamic>>>? _signals;
  StreamSubscription<Map<String, dynamic>?>? _roomStatus;
  MediaStream? _localStream;
  bool _muted = false;
  bool _callerMuted = false;
  bool _speakerEnabled = false;
  bool _cameraOff = false;
  final Set<MediaStreamTrack> _remoteAudioTracks = {};
  MediaRecorder? _inputRecorder;
  MediaRecorder? _outputRecorder;
  String? _recordingInputPath;
  String? _recordingOutputPath;
  List<dynamic>? _webInputChunks;
  List<dynamic>? _webOutputChunks;
  String? _webRecordingMimeType;
  final Set<String> _recordingAccepted = {};
  bool _recordingConsentPending = false;
  bool _recording = false;
  bool _closed = false;
  bool _resourcesDisposed = false;
  bool _markedConnected = false;

  Map<String, dynamic> _ice = {
    'iceServers': [
      {'urls': 'stun:stun.l.google.com:19302'},
      {'urls': 'stun:stun1.l.google.com:19302'},
    ],
    'sdpSemantics': 'unified-plan',
  };
  Timer? _callTimer;
  Timer? _ringTimeoutTimer;
  DateTime? _connectedAt;
  bool _remoteRinging = false;
  bool _remoteAccepted = false;

  String get _callStatus {
    final connectedAt = _connectedAt;
    if (connectedAt == null) {
      if (_remoteAccepted || !widget.initiator) return 'Connecting…';
      return _remoteRinging ? 'Ringing' : 'Contacting…';
    }
    final elapsed = DateTime.now().difference(connectedAt);
    final minutes = elapsed.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = elapsed.inSeconds.remainder(60).toString().padLeft(2, '0');
    final hours = elapsed.inHours;
    return hours > 0
        ? '${hours.toString().padLeft(2, '0')}:$minutes:$seconds'
        : '$minutes:$seconds';
  }

  Future<void> _configureIceServers() async {
    try {
      final response = await Supabase.instance.client.functions.invoke('turn-credentials');
      final data = response.data;
      final servers = data is Map ? data['iceServers'] : null;
      if (servers is List && servers.isNotEmpty) {
        final normalized = servers
            .whereType<Map>()
            .map((server) => Map<String, dynamic>.from(server))
            .toList();
        if (normalized.isNotEmpty) {
          _ice = {'iceServers': normalized, 'sdpSemantics': 'unified-plan'};
          // TURN is an internal transport option; never expose its availability in UI.
        }
      }
    } catch (_) {
      // STUN remains available if the authenticated TURN service is temporarily unavailable.
      // STUN remains available when TURN credentials are unavailable.
    }
  }

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      await _configureIceServers();
      await _localRenderer.initialize();
      final audioOnly = widget.mediaType == 'audio';
      _localStream = await navigator.mediaDevices.getUserMedia({
        'audio': true,
        'video': audioOnly ? false : {'facingMode': 'user'},
      });
      _localRenderer.srcObject = _localStream;
      await _service.join(widget.roomId);
      if (!widget.initiator) await _service.activate(widget.roomId);
      _signals = _service.watchSignals(widget.roomId).listen(
        _handleSignals,
        onError: (Object error, StackTrace stack) {
          debugPrint('Call signalling poll failed: $error\\n$stack');
        },
      );
      if (!widget.initiator) {
        // The receiver is already accepting the invitation when this screen
        // opens. Never report this as "ringing" to the caller.
        _remoteAccepted = true;
        if (mounted) setState(() {});
        for (final peerId in widget.participantIds) {
          await _service.sendSignal(
            roomId: widget.roomId,
            recipientId: peerId,
            signal: {'type': 'accepted'},
          );
        }
      }
      _roomStatus = _service.watchRoom(widget.roomId).listen((room) {
        if (room?['status'] == 'ended' && mounted && !_closed) unawaited(_finishRemoteEnd());
      });
      if (widget.initiator) {
        for (final peerId in widget.participantIds) {
          await _makeOffer(peerId);
        }
      }
      if (!mounted) return;
      setState(() {
      });
    } catch (error, stack) {
      debugPrint('Call setup failed (${widget.mediaType}): $error\\n$stack');
      try {
        if (widget.initiator) {
          await _service.end(widget.roomId);
        } else {
          await _service.leave(widget.roomId);
        }
      } catch (_) {}
      await _disposeCallResources();
      if (!mounted) return;
      setState(() {});
    }
  }

  Future<RTCPeerConnection> _peer(String peerId) async {
    final existing = _peers[peerId];
    if (existing != null) return existing;
    final pending = _peerCreations[peerId];
    if (pending != null) return pending;

    // A batch of ICE rows can arrive alongside the offer. Share one in-flight
    // creation so every signal uses the same RTCPeerConnection.
    final creating = _createPeer(peerId);
    _peerCreations[peerId] = creating;
    try {
      final connection = await creating;
      _peers[peerId] = connection;
      return connection;
    } finally {
      if (identical(_peerCreations[peerId], creating)) {
        _peerCreations.remove(peerId);
      }
    }
  }

  Future<RTCPeerConnection> _createPeer(String peerId) async {
    final connection = await createPeerConnection(_ice);
    final stream = _localStream;
    if (stream != null) {
      for (final track in stream.getTracks()) {
        await connection.addTrack(track, stream);
      }
    }
    connection.onIceCandidate = (candidate) {
      if (candidate.candidate == null) return;
      unawaited(_service.sendSignal(roomId: widget.roomId, recipientId: peerId, signal: {
        'type': 'ice',
        'candidate': candidate.candidate,
        'sdp_mid': candidate.sdpMid,
        'sdp_mline_index': candidate.sdpMLineIndex,
      }).catchError((error) {
        debugPrint('Could not send ICE candidate to peer: $error');
      }));
    };
    connection.onTrack = (event) async {
      if (event.streams.isEmpty) return;
      final renderer = _remoteRenderers.putIfAbsent(peerId, () => RTCVideoRenderer());
      await renderer.initialize();
      renderer.srcObject = event.streams.first;
      for (final track in event.streams.first.getAudioTracks()) {
        _remoteAudioTracks.add(track);
        track.enabled = !_callerMuted;
      }
      if (mounted) setState(() {});
    };
    connection.onConnectionState = (state) {
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        _markCallConnected();
      }
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
          state == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
        debugPrint('Call peer connection state: $state');
      }
      if (mounted) setState(() {});
    };
    connection.onIceConnectionState = (state) {
      if (state == RTCIceConnectionState.RTCIceConnectionStateConnected ||
          state == RTCIceConnectionState.RTCIceConnectionStateCompleted) {
        _markCallConnected();
      }
      if (state == RTCIceConnectionState.RTCIceConnectionStateFailed ||
          state == RTCIceConnectionState.RTCIceConnectionStateDisconnected) {
        debugPrint('Call ICE connection state: $state');
      }
    };
    return connection;
  }

  void _markCallConnected() {
    if (_markedConnected || _closed) return;
    _markedConnected = true;
    _connectedAt = DateTime.now();
    _ringTimeoutTimer?.cancel();
    _ringTimeoutTimer = null;
    _callTimer ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
    unawaited(_service.markConnected(widget.roomId).catchError((_) {}));
    if (!kIsWeb) {
      unawaited(FlutterCallkitIncoming.setCallConnected(widget.roomId).catchError((_) {}));
    }
    if (mounted) setState(() {});
  }

  Future<void> _makeOffer(String peerId) async {
    final connection = await _peer(peerId);
    final offer = await connection.createOffer();
    await connection.setLocalDescription(offer);
    await _service.sendSignal(roomId: widget.roomId, recipientId: peerId, signal: {
      'type': 'offer', 'sdp': offer.sdp, 'sdp_type': offer.type,
    });
  }

  void _handleSignals(List<Map<String, dynamic>> rows) {
    for (final row in rows) {
      final id = row['id']?.toString();
      final sender = row['sender_id'];
      final signal = row['signal'];
      if (id == null || sender is! String || signal is! Map ||
          _processedSignals.contains(id) || !_queuedSignals.add(id)) {
        continue;
      }
      final normalized = Map<String, dynamic>.from(row);
      _signalQueue = _signalQueue.then((_) async {
        try {
          await _processSignalWithRetry(id, sender, Map<String, dynamic>.from(signal), normalized);
        } finally {
          _queuedSignals.remove(id);
        }
      });
    }
  }

  Future<void> _processSignalWithRetry(
    String id,
    String peerId,
    Map<String, dynamic> signal,
    Map<String, dynamic> row,
  ) async {
    Object? lastError;
    for (var attempt = 1; attempt <= 4; attempt++) {
      try {
        await _applySignal(peerId, signal);
        _processedSignals.add(id);
        _signalAttempts.remove(id);
        _retrySignals.remove(id);
        return;
      } catch (error, stack) {
        lastError = error;
        debugPrint('Call signal ${signal['type']} attempt $attempt failed: $error\\n$stack');
        if (attempt < 4) {
          await Future<void>.delayed(Duration(milliseconds: 250 * (1 << (attempt - 1))));
        }
      }
    }
    final attempts = (_signalAttempts[id] ?? 0) + 4;
    _signalAttempts[id] = attempts;
    if (attempts < 12 && !_closed) {
      _retrySignals[id] = row;
      _signalRetryTimer ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (_closed || _retrySignals.isEmpty) {
          _signalRetryTimer?.cancel();
          _signalRetryTimer = null;
          return;
        }
        final retryRows = _retrySignals.values.toList();
        _retrySignals.clear();
        _handleSignals(retryRows);
      });
    } else {
      debugPrint('Call signal ${signal['type']} was not applied after retries: $lastError');
    }
  }

  Future<void> _applySignal(String peerId, Map<String, dynamic> signal) async {
    final connection = await _peer(peerId);
    switch (signal['type']) {
      case 'ringing':
        // Compatibility with older clients. An accepted call must never
        // regress from Connecting back to Ringing.
        if (widget.initiator && !_remoteAccepted && mounted) {
          setState(() => _remoteRinging = true);
        }
        break;
      case 'accepted':
        if (widget.initiator && mounted) {
          setState(() {
            _remoteAccepted = true;
            _remoteRinging = false;
          });
        }
        break;
      case 'offer':
        if (await connection.getRemoteDescription() == null) {
          await connection.setRemoteDescription(
            RTCSessionDescription(signal['sdp'] as String?, signal['sdp_type'] as String?),
          );
        }
        for (final candidate in _pendingIce.remove(peerId) ?? const <RTCIceCandidate>[]) {
          await connection.addCandidate(candidate);
        }
        var answer = await connection.getLocalDescription();
        if (answer?.type != 'answer') {
          final createdAnswer = await connection.createAnswer();
          await connection.setLocalDescription(createdAnswer);
          answer = await connection.getLocalDescription() ?? createdAnswer;
        }
        final answerDescription = answer;
        if (answerDescription == null || answerDescription.sdp == null) {
          throw StateError('The call answer could not be created.');
        }
        await _service.sendSignal(roomId: widget.roomId, recipientId: peerId, signal: {
          'type': 'answer',
          'sdp': answerDescription.sdp,
          'sdp_type': answerDescription.type,
        });
        break;
      case 'answer':
        if (await connection.getRemoteDescription() == null) {
          await connection.setRemoteDescription(
            RTCSessionDescription(signal['sdp'] as String?, signal['sdp_type'] as String?),
          );
        }
        for (final candidate in _pendingIce.remove(peerId) ?? const <RTCIceCandidate>[]) {
          await connection.addCandidate(candidate);
        }
        break;
      case 'recording_request':
        await _askRecordingConsent(peerId);
        break;
      case 'recording_started':
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('This call is now being recorded by another participant.')),
        );
        break;
      case 'recording_stopped':
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Call recording has stopped.')),
        );
        break;
      case 'recording_response':
        final accepted = signal['accepted'] == true;
        if (!accepted) {
          if (mounted) {
            setState(() => _recordingConsentPending = false);
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Recording was not started because a participant declined.')),
            );
          }
        } else {
          _recordingAccepted.add(peerId);
          if (_recordingConsentPending && _recordingAccepted.length == widget.participantIds.toSet().length) {
            await _startRecording();
          }
        }
        break;
      case 'ice':
        final candidate = RTCIceCandidate(
          signal['candidate'] as String?,
          signal['sdp_mid'] as String?,
          signal['sdp_mline_index'] as int?,
        );
        if (await connection.getRemoteDescription() == null) {
          (_pendingIce[peerId] ??= []).add(candidate);
        } else {
          await connection.addCandidate(candidate);
        }
        break;
    }
  }

  Future<void> _requestRecording() async {
    if (_recording || _recordingConsentPending) return;
    if (!kIsWeb && defaultTargetPlatform != TargetPlatform.android) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Call recording is not supported on this platform.')),
      );
      return;
    }
    if (_connectedAt == null || widget.participantIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Recording is available after the call connects.')),
      );
      return;
    }
    _recordingAccepted.clear();
    setState(() => _recordingConsentPending = true);
    try {
      for (final peerId in widget.participantIds) {
        await _service.sendSignal(
          roomId: widget.roomId,
          recipientId: peerId,
          signal: {'type': 'recording_request'},
        );
      }
    } catch (_) {
      if (mounted) setState(() => _recordingConsentPending = false);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not request recording consent.')),
      );
    }
  }

  Future<void> _askRecordingConsent(String requesterId) async {
    if (!mounted) return;
    final consent = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Call recording request'),
        content: const Text('Another participant wants to record this call. The recording will be stored on their device. Do you consent?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Decline')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Allow recording')),
        ],
      ),
    );
    try {
      await _service.sendSignal(
        roomId: widget.roomId,
        recipientId: requesterId,
        signal: {'type': 'recording_response', 'accepted': consent == true},
      );
    } catch (_) {}
  }

  Future<void> _startRecording() async {
    if (!mounted || !_recordingConsentPending || _recording) return;
    try {
      if (kIsWeb) {
        final local = _localStream;
        if (local == null) throw StateError('The microphone stream is unavailable.');
        final localTracks = local.getAudioTracks();
        final remoteTracks = _remoteAudioTracks.toList();
        if (localTracks.isEmpty || remoteTracks.isEmpty) {
          throw StateError('Wait until microphone and participant audio are connected before recording.');
        }
        final mimeType = preferredWebAudioRecordingMimeType;
        if (mimeType == null) throw UnsupportedError('This browser does not support audio recording.');
        final inputStream = await createLocalMediaStream('mickey-call-recording-microphone');
        final outputStream = await createLocalMediaStream('mickey-call-recording-participants');
        for (final track in localTracks) {
          await inputStream.addTrack(track);
        }
        for (final track in remoteTracks) {
          await outputStream.addTrack(track);
        }
        final inputChunks = <dynamic>[];
        final outputChunks = <dynamic>[];
        final input = MediaRecorder();
        final output = MediaRecorder();
        try {
          input.startWeb(
            inputStream,
            onDataChunk: (blob, isLastOne) { if (blob != null) inputChunks.add(blob); },
            mimeType: mimeType,
          );
          output.startWeb(
            outputStream,
            onDataChunk: (blob, isLastOne) { if (blob != null) outputChunks.add(blob); },
            mimeType: mimeType,
          );
        } catch (_) {
          try { await input.stop(); } catch (_) {}
          try { await output.stop(); } catch (_) {}
          rethrow;
        }
        if (!mounted) {
          try { await input.stop(); } catch (_) {}
          try { await output.stop(); } catch (_) {}
          return;
        }
        setState(() {
          _inputRecorder = input;
          _outputRecorder = output;
          _webInputChunks = inputChunks;
          _webOutputChunks = outputChunks;
          _webRecordingMimeType = mimeType;
          _recording = true;
          _recordingConsentPending = false;
        });
        for (final peerId in widget.participantIds) {
          try {
            await _service.sendSignal(
              roomId: widget.roomId,
              recipientId: peerId,
              signal: {'type': 'recording_started'},
            );
          } catch (_) {}
        }
        return;
      }
      final directory = await getApplicationDocumentsDirectory();
      final stamp = DateTime.now().toUtc().toIso8601String().replaceAll(':', '-');
      final inputPath = '${directory.path}/mickey-call-${stamp}-microphone.m4a';
      final outputPath = '${directory.path}/mickey-call-${stamp}-participants.m4a';
      final input = MediaRecorder(albumName: 'Mickey Chatbox Calls');
      final output = MediaRecorder(albumName: 'Mickey Chatbox Calls');
      await input.start(inputPath, audioChannel: RecorderAudioChannel.INPUT);
      if (_muted) {
        try { await Helper.setMicrophoneMuted(true); } catch (_) {}
      }
      try {
        await output.start(outputPath, audioChannel: RecorderAudioChannel.OUTPUT);
      } catch (_) {
        try { await input.stop(); } catch (_) {}
        rethrow;
      }
      if (!mounted) {
        try { await input.stop(); } catch (_) {}
        try { await output.stop(); } catch (_) {}
        return;
      }
      setState(() {
        _inputRecorder = input;
        _outputRecorder = output;
        _recordingInputPath = inputPath;
        _recordingOutputPath = outputPath;
        _recording = true;
        _recordingConsentPending = false;
      });
      for (final peerId in widget.participantIds) {
        try {
          await _service.sendSignal(
            roomId: widget.roomId,
            recipientId: peerId,
            signal: {'type': 'recording_started'},
          );
        } catch (_) {}
      }
    } catch (_) {
      if (mounted) {
        setState(() => _recordingConsentPending = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not start call recording on this device.')),
        );
      }
    }
  }

  Future<void> _stopRecording({bool share = true}) async {
    final input = _inputRecorder;
    final output = _outputRecorder;
    if (input == null && output == null) {
      if (mounted) setState(() { _recording = false; _recordingConsentPending = false; });
      return;
    }
    _inputRecorder = null;
    _outputRecorder = null;
    if (share) {
      for (final peerId in widget.participantIds) {
        try {
          await _service.sendSignal(
            roomId: widget.roomId,
            recipientId: peerId,
            signal: {'type': 'recording_stopped'},
          );
        } catch (_) {}
      }
    }
    try { await input?.stop(); } catch (_) {}
    try { await output?.stop(); } catch (_) {}
    if (kIsWeb) {
      final inputChunks = _webInputChunks ?? const <dynamic>[];
      final outputChunks = _webOutputChunks ?? const <dynamic>[];
      final mimeType = _webRecordingMimeType ?? 'audio/webm';
      _webInputChunks = null;
      _webOutputChunks = null;
      _webRecordingMimeType = null;
      if (mounted) setState(() { _recording = false; _recordingConsentPending = false; });
      if (share) {
        final stamp = DateTime.now().toUtc().toIso8601String().replaceAll(':', '-');
        final extension = mimeType.contains('mp4') ? 'm4a' : 'webm';
        try {
          if (inputChunks.isEmpty || outputChunks.isEmpty) {
            throw StateError('Both microphone and participant audio tracks must contain recording data.');
          }
          if (inputChunks.isNotEmpty) {
            await exportWebRecording(
              name: 'mickey-call-${stamp}-microphone.$extension',
              mimeType: mimeType,
              chunks: inputChunks,
            );
          }
          if (outputChunks.isNotEmpty) {
            await exportWebRecording(
              name: 'mickey-call-${stamp}-participants.$extension',
              mimeType: mimeType,
              chunks: outputChunks,
            );
          }
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('Separate microphone and participant recordings downloaded.'),
            ));
          }
        } catch (error) {
          if (mounted) ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not download call recording: $error')),
          );
        }
      }
      _recordingInputPath = null;
      _recordingOutputPath = null;
      return;
    }
    final paths = [_recordingInputPath, _recordingOutputPath]
        .whereType<String>()
        .where((path) => path.isNotEmpty)
        .toList();
    _recordingInputPath = null;
    _recordingOutputPath = null;
    if (mounted) setState(() { _recording = false; _recordingConsentPending = false; });
    if (share && paths.isNotEmpty) {
      try {
        await SharePlus.instance.share(ShareParams(
          files: paths.map((path) => XFile(path)).toList(),
          text: 'Mickey Chatbox call recording. Microphone and other-participant audio are saved as separate tracks.',
        ));
      } catch (_) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Recording saved in the app documents folder.')),
        );
      }
    }
  }

  Future<void> _toggleMute() async {
    final stream = _localStream;
    if (stream == null) return;
    _muted = !_muted;
    for (final track in stream.getAudioTracks()) {
      track.enabled = !_muted;
    }
    if (!kIsWeb) {
      try { await Helper.setMicrophoneMuted(_muted); } catch (_) {}
    }
    if (mounted) setState(() {});
  }

  void _toggleCallerMute() {
    _callerMuted = !_callerMuted;
    for (final track in _remoteAudioTracks) {
      track.enabled = !_callerMuted;
    }
    if (mounted) setState(() {});
  }

  Future<void> _toggleSpeaker() async {
    final next = !_speakerEnabled;
    try {
      if (!kIsWeb) await Helper.setSpeakerphoneOn(next);
      if (!mounted) return;
      setState(() => _speakerEnabled = next);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Speaker mode is unavailable on this device.')),
        );
      }
    }
  }

  void _toggleCamera() {
    final stream = _localStream;
    if (stream == null) return;
    _cameraOff = !_cameraOff;
    for (final track in stream.getVideoTracks()) {
      track.enabled = !_cameraOff;
    }
    setState(() {});
  }

  Future<void> _disposeCallResources() async {
    if (_resourcesDisposed) return;
    _resourcesDisposed = true;
    await _stopRecording(share: false);
    _callTimer?.cancel();
    _callTimer = null;
    _signalRetryTimer?.cancel();
    _signalRetryTimer = null;
    _retrySignals.clear();
    _ringTimeoutTimer?.cancel();
    _ringTimeoutTimer = null;
    try { await _signals?.cancel(); } catch (_) {}
    try { await _roomStatus?.cancel(); } catch (_) {}
    for (final peer in _peers.values) {
      try { await peer.close(); } catch (_) {}
    }
    _peers.clear();
    for (final renderer in _remoteRenderers.values) {
      try { renderer.srcObject = null; await renderer.dispose(); } catch (_) {}
    }
    _remoteRenderers.clear();
    try { await _localStream?.dispose(); } catch (_) {}
    _localStream = null;
    try { _localRenderer.srcObject = null; await _localRenderer.dispose(); } catch (_) {}
  }

  Future<void> _finishRemoteEnd() async {
    if (_closed) return;
    _closed = true;
    await _stopRecording(share: true);
    try {
      await _service.leave(widget.roomId);
    } catch (_) {
      // Local media and peer connections must still be released if signalling is unavailable.
    } finally {
      if (!kIsWeb) {
        try { await FlutterCallkitIncoming.endCall(widget.roomId); } catch (_) {}
      }
      await _disposeCallResources();
      if (mounted) Navigator.of(context).pop();
    }
  }

  Future<void> _endCall() async {
    if (_closed) return;
    _closed = true;
    await _stopRecording(share: true);
    Object? endError;
    try {
      if (widget.initiator) {
        await _service.end(widget.roomId);
      } else {
        await _service.leave(widget.roomId);
      }
    } catch (error) {
      endError = error;
    } finally {
      if (!kIsWeb) {
        try { await FlutterCallkitIncoming.endCall(widget.roomId); } catch (_) {}
      }
      await _disposeCallResources();
      if (mounted) {
        if (endError != null) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Call ended locally; server cleanup will be retried automatically.')),
          );
        }
        Navigator.of(context).pop();
      }
    }
  }

  @override
  void dispose() {
    if (!_closed) {
      _closed = true;
      unawaited((widget.initiator
          ? _service.end(widget.roomId)
          : _service.leave(widget.roomId)).catchError((_) {}));
      unawaited(_disposeCallResources());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.mediaType == 'video' ? 'Video call' : 'Audio call')),
    body: SafeArea(child: Column(children: [
      Expanded(child: _remoteRenderers.isEmpty
        ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.account_circle, size: 88),
            const SizedBox(height: 12),
            Text(_callStatus, textAlign: TextAlign.center),
            if (widget.mediaType == 'video' && _localStream != null)
              SizedBox(height: 180, child: RTCVideoView(_localRenderer, mirror: true)),
          ]))
        : GridView.count(crossAxisCount: _remoteRenderers.length == 1 ? 1 : 2, children: [
            for (final entry in _remoteRenderers.entries)
              Card(clipBehavior: Clip.antiAlias, child: RTCVideoView(entry.value, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover)),
            if (widget.mediaType == 'video' && _localStream != null)
              Card(clipBehavior: Clip.antiAlias, child: RTCVideoView(_localRenderer, mirror: true)),
          ])),
      Padding(padding: const EdgeInsets.all(18), child: Text(_callStatus, textAlign: TextAlign.center)),
      Padding(padding: const EdgeInsets.fromLTRB(24, 8, 24, 28), child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          IconButton.filledTonal(onPressed: _toggleMute, tooltip: _muted ? 'Unmute microphone' : 'Mute microphone', icon: Icon(_muted ? Icons.mic_off : Icons.mic)),
          if (kIsWeb || defaultTargetPlatform == TargetPlatform.android)
            IconButton.filledTonal(
              onPressed: _recordingConsentPending ? null : (_recording ? () => _stopRecording() : _requestRecording),
              tooltip: _recording ? 'Stop and share recording' : (_recordingConsentPending ? 'Waiting for consent' : 'Request call recording'),
              icon: Icon(_recording ? Icons.stop_circle : (_recordingConsentPending ? Icons.hourglass_top : Icons.fiber_manual_record), color: _recording ? Theme.of(context).colorScheme.error : null),
            ),
          IconButton.filledTonal(onPressed: _toggleCallerMute, tooltip: _callerMuted ? 'Unmute caller' : 'Mute caller', icon: Icon(_callerMuted ? Icons.volume_off : Icons.volume_up)),
          IconButton.filledTonal(onPressed: _toggleSpeaker, tooltip: _speakerEnabled ? 'Use earpiece' : 'Speaker mode', icon: Icon(_speakerEnabled ? Icons.volume_up : Icons.speaker_phone)),
          if (widget.mediaType == 'video')
            IconButton.filledTonal(onPressed: _toggleCamera, tooltip: _cameraOff ? 'Turn camera on' : 'Turn camera off', icon: Icon(_cameraOff ? Icons.videocam_off : Icons.videocam)),
          IconButton.filled(onPressed: _endCall, style: IconButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error), tooltip: 'End call', icon: const Icon(Icons.call_end)),
        ],
      )),
    ])),
  );
}
