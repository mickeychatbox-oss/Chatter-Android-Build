import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:media_store_plus/media_store_plus.dart';
import 'package:gal/gal.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:video_player/video_player.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:flutter_callkit_incoming/entities/entities.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:url_launcher/url_launcher.dart';

import 'attachment_vault.dart';
import 'attachment_delivery_policy.dart';
import 'attachment_delivery_coordinator.dart';
import 'android_attachment_sender.dart';
import 'attachment_preview_cache.dart';
import 'web_attachment_vault.dart';
import 'web_cloud_attachment_service.dart';
import 'web_notification_service.dart';
import 'web_direct_file_transfer.dart';
import 'file_export.dart';
import 'cloud_attachment_service.dart';
import 'direct_file_transfer.dart';
import 'backup_service.dart';
import 'live_chat_session.dart';
import 'secure_chat_retry_policy.dart';
import 'group_call_service.dart';
import 'group_message_crypto.dart';
import 'call_history_view.dart';
import 'mickey_call_screen.dart';
import 'group_chats_page.dart';
import 'safety_service.dart';
import 'chat_store.dart';
import 'push_notification_service.dart';
import 'message_transport_v2.dart';
import 'message_transport_v2_crypto.dart';
import 'backend_retry.dart';
import 'settings_view.dart';
import 'message_translation_service.dart';
import 'video_compression_service.dart';
import 'permissions_view.dart';
import 'terms_view.dart';

const String _incomingPrefix = '@mickey-in:';
const String _attachmentPrefix = '@mickey-attachment:';

Future<void> _disposeDialogControllers(List<TextEditingController> controllers) async {
  // showDialog completes as the reverse route animation starts. Keep controllers
  // alive until the outgoing dialog subtree has finished leaving the overlay.
  await Future<void>.delayed(const Duration(milliseconds: 300));
  for (final controller in controllers) {
    controller.dispose();
  }
}

SupabaseClient? get _availableSupabaseClient {
  try {
    return Supabase.instance.client;
  } catch (_) {
    return null;
  }
}


class ChatterShell extends StatefulWidget {
  const ChatterShell({super.key, required this.store, this.themeMode = ThemeMode.system, this.onThemeModeChanged});

  final ChatStore store;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode>? onThemeModeChanged;

  @override
  State<ChatterShell> createState() => _ChatterShellState();
}

class _Chat {
  _Chat(this.name, {
    this.peerId,
    this.preview = 'Start a conversation',
    this.nickname = '',
    this.draft = '',
    List<String>? messages,
    List<String>? messageIds,
    Map<String, String>? deliveryStatuses,
    Map<String, Map<String, dynamic>>? messageMetadata,
    List<Map<String, dynamic>>? pendingAttachments,
    this.disappearingAfterSeconds = 0,
    this.unreadCount = 0,
  })  : messages = messages ?? <String>[],
        messageIds = messageIds != null && messageIds.length == (messages ?? <String>[]).length
            ? messageIds
            : List<String>.generate((messages ?? <String>[]).length, (_) => LiveChatSession.newMessageId()),
        deliveryStatuses = deliveryStatuses ?? <String, String>{},
        messageMetadata = messageMetadata ?? <String, Map<String, dynamic>>{},
        pendingAttachments = pendingAttachments ?? <Map<String, dynamic>>[];

  factory _Chat.fromMap(Map<String, dynamic> value) {
    // Older/local browser records can contain missing or malformed fields.
    // Never let one incomplete saved conversation crash the entire chat list.
    final rawMessages = value['messages'];
    final messages = rawMessages is List
        ? rawMessages.whereType<String>().toList()
        : <String>[];
    final rawIds = value['message_ids'];
    final storedIds = rawIds is List
        ? rawIds.whereType<String>().toList()
        : <String>[];
    final rawStatuses = value['delivery_statuses'];
    final storedStatuses = <String, String>{};
    if (rawStatuses is Map) {
      for (final entry in rawStatuses.entries) {
        if (entry.value != null) {
          storedStatuses[entry.key.toString()] = entry.value.toString();
        }
      }
    }
    final rawMetadata = value['message_metadata'];
    final storedMetadata = <String, Map<String, dynamic>>{};
    if (rawMetadata is Map) {
      for (final entry in rawMetadata.entries) {
        if (entry.value is Map) {
          storedMetadata[entry.key.toString()] =
              Map<String, dynamic>.from(entry.value as Map);
        }
      }
    }
    final rawPendingAttachments = value['pending_attachments'];
    final storedPendingAttachments = rawPendingAttachments is List
        ? rawPendingAttachments.whereType<Map>().map((entry) => Map<String, dynamic>.from(entry)).toList()
        : <Map<String, dynamic>>[];
    final rawName = value['name'];
    final name = rawName is String && rawName.trim().isNotEmpty
        ? rawName
        : 'Unknown contact';
    final rawPreview = value['preview'];
    final rawNickname = value['nickname'];
    final rawDraft = value['draft'];
    final rawPeerId = value['peer_id'];
    final rawDisappearing = value['disappearing_after_seconds'];
    return _Chat(
      name,
      preview: rawPreview is String ? rawPreview : 'Start a conversation',
      nickname: rawNickname is String ? rawNickname : '',
      draft: rawDraft is String ? rawDraft : '',
      messages: messages,
      messageIds: storedIds.length == messages.length ? storedIds : null,
      deliveryStatuses: storedStatuses,
      messageMetadata: storedMetadata,
      pendingAttachments: storedPendingAttachments,
      disappearingAfterSeconds:
          rawDisappearing is num ? rawDisappearing.toInt() : 0,
      peerId: rawPeerId is String ? rawPeerId : null,
      unreadCount: (value['unread_count'] as num?)?.toInt() ?? 0,
    );
  }

  String name;
  String? peerId;
  String nickname;
  String get displayName => nickname.trim().isEmpty ? name : nickname.trim();
  String preview;
  String draft;
  final List<String> messages;
  final List<String> messageIds;
  final Map<String, String> deliveryStatuses;
  final Map<String, Map<String, dynamic>> messageMetadata;
  final List<Map<String, dynamic>> pendingAttachments;
  int disappearingAfterSeconds;
  int unreadCount;

  Map<String, dynamic> toMap() => <String, dynamic>{
    'name': name,
    'nickname': nickname,
    'preview': preview,
    'draft': draft,
    'messages': messages,
    'message_ids': messageIds,
    'delivery_statuses': deliveryStatuses,
    'message_metadata': messageMetadata,
    'pending_attachments': pendingAttachments,
    'disappearing_after_seconds': disappearingAfterSeconds,
    'peer_id': peerId,
    'unread_count': unreadCount,
  };
}

Future<Map<String, dynamic>> _saveIncomingCloudAttachment(Map<String, dynamic> metadata) async {
  final name = metadata['name'] as String? ?? 'Attachment';
  final kind = metadata['media_kind'] as String? ?? 'file';
  if (kIsWeb) {
    final userId = Supabase.instance.client.auth.currentUser?.id;
    if (userId == null) throw StateError('Sign in before receiving attachments.');
    final id = metadata['attachment_id'] as String? ?? LiveChatSession.newMessageId();
    final bytes = await CloudAttachmentService().downloadBytes(metadata);
    await (await WebAttachmentVault.open(userId: userId)).saveBytes(id: id, bytes: bytes);
    return {'id': id, 'web_id': id, 'name': name, 'size': bytes.length, 'kind': kind};
  }
  // Android receives authenticated cloud chunks directly into its encrypted
  // local vault. No whole-file Uint8List or plaintext temporary file is created.
  final expectedSize = (metadata['size'] as num?)?.toInt();
  if (expectedSize == null || expectedSize < 1) {
    throw const FormatException('Incoming attachment size metadata is invalid.');
  }
  final local = await AttachmentVault.saveStream(
    sourceStream: CloudAttachmentService().downloadDecryptedStream(metadata),
    fileName: name,
    originalSize: expectedSize,
    kind: kind,
  );
  // Keep the remote locator with the durable local reference for recovery.
  local['cloud_metadata'] = Map<String, dynamic>.from(metadata);
  return local;
}

class _ChatterShellState extends State<ChatterShell> with WidgetsBindingObserver {
  int _tab = 0;
  static const _translationSettingsStorage = FlutterSecureStorage();
  String _preferredLanguage = 'en';
  bool _autoTranslate = false;
  final List<_Chat> _chats = [];
  final List<String> _contacts = [];
  final Map<String, String> _contactIdsByName = {};
  final TextEditingController _search = TextEditingController();
  final TextEditingController _chatSearch = TextEditingController();
  Timer? _offlineSyncTimer;
  bool _offlineSyncInProgress = false;
  String? _lastOfflineSyncError;
  DateTime? _lastOfflineSyncErrorAt;
  Future<MessageTransportV2>? _messageTransportV2Ready;

  Future<MessageTransportV2> _ensureMessageTransportV2() async {
    final existing = _messageTransportV2Ready;
    if (existing != null) return existing;
    final pending = () async {
      final client = _availableSupabaseClient;
      if (client == null || client.auth.currentUser == null) {
        throw StateError('Sign in before opening the v2 message transport.');
      }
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
      return MessageTransportV2(
        client: client,
        deviceId: crypto.deviceId,
        platform: crypto.platform,
        devicePublicKey: crypto.publicKey,
        encrypt: crypto.encryptEnvelope,
        decrypt: crypto.decryptEnvelope,
        onFailure: (stage, error) => _reportOfflineSyncError('Message transport v2 $stage failed: $error'),
        persistIncoming: (message) async {
          final senderId = message['from']?.toString();
          if (senderId == null || senderId.isEmpty) {
            throw const FormatException('Incoming v2 message has no sender.');
          }
          _Chat? chat;
          for (final candidate in _chats) {
            if (candidate.peerId == senderId) { chat = candidate; break; }
          }
          if (chat == null) {
            var displayName = 'Mickey Chatbox contact';
            try {
              final profile = await BackendRetry.run(() => client.rpc(
                'get_contact_profile',
                params: {'p_user_id': senderId},
              ));
              if (profile is List && profile.isNotEmpty) {
                final candidate = (profile.first as Map)['display_name']?.toString().trim();
                if (candidate != null && candidate.isNotEmpty) displayName = candidate;
              }
            } catch (_) {}
            chat = _Chat(displayName, peerId: senderId);
            _chats.add(chat);
          }
          await _persistSyncedEnvelope(chat, message, () {});
          _chats.remove(chat);
          _chats.insert(0, chat);
          await _saveChats();
          if (mounted) setState(() {});
        },
      );
    }();
    _messageTransportV2Ready = pending;
    try {
      return await pending;
    } catch (_) {
      if (identical(_messageTransportV2Ready, pending)) _messageTransportV2Ready = null;
      rethrow;
    }
  }

  void _reportOfflineSyncError(String message) {
    final detail = message.trim();
    if (detail.isEmpty) return;
    final now = DateTime.now();
    if (detail == _lastOfflineSyncError &&
        _lastOfflineSyncErrorAt != null &&
        now.difference(_lastOfflineSyncErrorAt!) < const Duration(seconds: 20)) {
      return;
    }
    _lastOfflineSyncError = detail;
    _lastOfflineSyncErrorAt = now;
    debugPrint(detail);
    // Background queue failures are recoverable and retried automatically.
    // Keep technical noise in diagnostics; don't interrupt the conversation.
  }
  bool _attachmentRecoveryInProgress = false;
  final Set<String> _attachmentsNeedingRecovery = <String>{};
  bool _groupKeyRecoveryInProgress = false;
  StreamSubscription<CallEvent?>? _callKitEvents;
  StreamSubscription<List<Map<String, dynamic>>>? _incomingCallRooms;
  Timer? _incomingCallPollTimer;
  bool _incomingCallPollInProgress = false;
  int _pendingContactRequestCount = 0;
  int _pendingContactRequestTotal = 0;
  final Set<String> _handledIncomingCallRooms = {};
  final Set<String> _openingCallRooms = {};
  String? _activeChatPeerId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (!kIsWeb) {
      _callKitEvents = FlutterCallkitIncoming.onEvent.listen(_handleCallKitEvent);
      unawaited(_resumeAcceptedCall());
    }
    chatterOnMessageNotification = () => _syncOfflineQueues();
    chatterIsConversationVisible = (senderId) =>
        mounted && _activeChatPeerId != null && senderId == _activeChatPeerId;
    _contacts.addAll(widget.store.loadContacts());
    _chats.addAll(widget.store.loadChats().map(_Chat.fromMap));

    // A process may stop after persisting an attachment as "sending". On
    // restart there is no active sender, so make that durable queue retryable.
    var staleAttachmentSend = false;
    for (final chat in _chats) {
      final pendingIds = chat.pendingAttachments
          .map((pending) => pending['_pending_message_id']?.toString())
          .whereType<String>()
          .toSet();
      for (final id in pendingIds) {
        if (chat.deliveryStatuses[id] == 'sending') {
          chat.deliveryStatuses[id] = 'queued';
          staleAttachmentSend = true;
        }
      }
      // Manual retries and forwarded attachments may not be in the selection
      // queue. Recover their interrupted visible bubbles as explicit failures
      // so the user can retry them rather than leaving them stuck on Sending.
      for (var index = 0; index < chat.messages.length; index++) {
        final raw = chat.messages[index];
        if (raw.startsWith(_incomingPrefix) ||
            !raw.startsWith(_attachmentPrefix) ||
            index >= chat.messageIds.length) continue;
        final id = chat.messageIds[index];
        if (!pendingIds.contains(id) && chat.deliveryStatuses[id] == 'sending') {
          chat.deliveryStatuses[id] = 'failed';
          staleAttachmentSend = true;
        }
      }
    }
    if (staleAttachmentSend) unawaited(_saveChats());
    if (!kIsWeb) unawaited(_recoverStoredAttachments());
    _loadDirectoryContacts();
    unawaited(_refreshContactRequestCount());
    _watchIncomingCallsGlobally();
    _loadTranslationSettings();
    unawaited(_syncOfflineQueues());
    _offlineSyncTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      unawaited(_syncOfflineQueues());
      unawaited(_recoverStoredAttachments(retryOnly: true));
      unawaited(_recoverOwnedGroupKeys());
      unawaited(_refreshContactRequestCount());
    });
    unawaited(_recoverOwnedGroupKeys());
  }

  void _watchIncomingCallsGlobally() {
    final client = _availableSupabaseClient;
    final selfId = client?.auth.currentUser?.id;
    if (client == null || selfId == null) return;
    _incomingCallRooms = client.from('call_rooms')
        .stream(primaryKey: ['id'])
        .eq('direct_peer_id', selfId)
        .listen(
      (rows) => _handleIncomingCallRows(rows, selfId),
      onError: (Object error) {
        debugPrint('Incoming-call subscription error: $error');
      },
    );
    // Realtime is the fast path. Poll the durable call-room record as a
    // recovery path when a websocket event is missed or the app resumes.
    unawaited(_pollIncomingCallRooms());
    _incomingCallPollTimer?.cancel();
    _incomingCallPollTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => unawaited(_pollIncomingCallRooms()),
    );
  }

  void _handleIncomingCallRows(
    List<Map<String, dynamic>> rows,
    String selfId,
  ) {
    if (!mounted || _availableSupabaseClient?.auth.currentUser?.id != selfId) return;
    for (final row in rows) {
      final roomId = row['id']?.toString();
      if (roomId == null ||
          row['created_by'] == selfId ||
          row['status'] != 'ringing' ||
          !_handledIncomingCallRooms.add(roomId)) continue;
      unawaited(_presentIncomingCall(row));
    }
  }

  Future<void> _pollIncomingCallRooms() async {
    final client = _availableSupabaseClient;
    final selfId = client?.auth.currentUser?.id;
    if (!mounted || client == null || selfId == null ||
        _incomingCallPollInProgress) return;
    _incomingCallPollInProgress = true;
    try {
      final rows = await client
          .from('call_rooms')
          .select('id,created_by,direct_peer_id,media_type,status,created_at')
          .eq('direct_peer_id', selfId)
          .eq('status', 'ringing')
          .order('created_at')
          .limit(20);
      _handleIncomingCallRows(
        List<Map<String, dynamic>>.from(rows),
        selfId,
      );
    } catch (error) {
      debugPrint('Incoming-call recovery poll failed: $error');
    } finally {
      _incomingCallPollInProgress = false;
    }
  }

  Future<void> _presentIncomingCall(Map<String, dynamic> call) async {
    if (!mounted) return;
    final roomId = call['id']?.toString() ?? '';
    final callerId = call['created_by']?.toString() ?? '';
    final mediaType = call['media_type']?.toString() == 'video' ? 'video' : 'audio';
    if (roomId.isEmpty || callerId.isEmpty) return;

    var callerName = 'Mickey Chatbox contact';
    try {
      final rows = await _availableSupabaseClient?.rpc(
        'get_contact_profile',
        params: {'p_user_id': callerId},
      );
      if (rows is List && rows.isNotEmpty) {
        final name = (rows.first as Map)['display_name']?.toString().trim();
        if (name != null && name.isNotEmpty) callerName = name;
      }
    } catch (_) {}

    if (!mounted) return;
    if (!kIsWeb) {
      await showChatterIncomingCall({
        'room_id': roomId,
        'caller_id': callerId,
        'caller_name': callerName,
        'media_type': mediaType,
      });
      return;
    }
    final accepted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: Text('${mediaType == 'video' ? 'Video' : 'Audio'} call from $callerName'),
        content: Text(mediaType == 'video'
            ? 'Accept the video call? Your browser will request camera and microphone access.'
            : 'Accept the audio call? Your browser will request microphone access.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Decline'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(dialogContext, true),
            icon: const Icon(Icons.call),
            label: const Text('Accept'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (accepted == true) {
      await _openAcceptedCall(roomId);
    } else {
      try {
        await GroupCallService().decline(roomId);
      } catch (_) {}
    }
  }

  void _handleCallKitEvent(CallEvent? event) {
    if (event is CallEventActionCallAccept) {
      final params = event.callKitParams;
      final roomId = params.extra?['room_id']?.toString() ?? params.id;
      unawaited(_openAcceptedCall(roomId));
    } else if (event is CallEventActionCallDecline) {
      unawaited(_declineIncomingCall(event.callKitParams.id));
    } else if (event is CallEventActionCallTimeout) {
      unawaited(_timeoutIncomingCall(event.id));
    }
  }

  Future<void> _timeoutIncomingCall(String roomId) async {
    try {
      final room = await _availableSupabaseClient?.from('call_rooms')
          .select('group_id')
          .eq('id', roomId)
          .maybeSingle();
      if (room?['group_id'] == null) {
        await GroupCallService().timeoutDirectCall(roomId);
      } else {
        await GroupCallService().leave(roomId);
      }
    } catch (_) {}
  }

  Future<void> _declineIncomingCall(String roomId) async {
    try {
      final room = await _availableSupabaseClient?.from('call_rooms')
          .select('group_id')
          .eq('id', roomId)
          .maybeSingle();
      if (room?['group_id'] == null) {
        await GroupCallService().decline(roomId);
      } else {
        await GroupCallService().leave(roomId);
      }
    } catch (_) {}
  }

  Future<void> _resumeAcceptedCall() async {
    try {
      final calls = await FlutterCallkitIncoming.activeCalls();
      for (final call in calls) {
        if (call.isAccepted) {
          final roomId = call.extra?['room_id']?.toString() ?? call.id;
          if (roomId.isNotEmpty) {
            await _openAcceptedCall(roomId);
            return;
          }
        }
      }
    } catch (_) {
      // No active system call; normal app startup continues.
    }
  }

  Future<void> _openAcceptedCall(String roomId) async {
    if (!mounted || !_openingCallRooms.add(roomId)) return;
    try {
      final client = _availableSupabaseClient;
      final userId = client?.auth.currentUser?.id;
      if (client == null || userId == null) return;
      final room = await client.from('call_rooms')
          .select('id,media_type,status')
          .eq('id', roomId)
          .maybeSingle();
      if (room == null || !['ringing', 'active'].contains(room['status'])) return;
      final rows = await client.from('call_participants')
          .select('user_id')
          .eq('room_id', roomId)
          .isFilter('left_at', null);
      final peers = (rows as List)
          .map((row) => (row as Map)['user_id']?.toString() ?? '')
          .where((id) => id.isNotEmpty && id != userId)
          .toSet()
          .toList();
      if (!mounted || peers.isEmpty) return;
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => MickeyCallScreen(
          roomId: roomId,
          participantIds: peers,
          mediaType: room['media_type'] == 'video' ? 'video' : 'audio',
          initiator: false,
        ),
      ));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not join this call. Reopen the app and try again.')),
        );
      }
    } finally {
      _openingCallRooms.remove(roomId);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (!kIsWeb) unawaited(_resumeAcceptedCall());
      _offlineSyncTimer ??= Timer.periodic(
        const Duration(seconds: 4),
        (_) { unawaited(_syncOfflineQueues()); unawaited(_recoverOwnedGroupKeys()); },
      );
      unawaited(_syncOfflineQueues());
      unawaited(_recoverOwnedGroupKeys());
    } else {
      // Avoid waking network, crypto and storage work while the app is hidden.
      _offlineSyncTimer?.cancel();
      _offlineSyncTimer = null;
    }
  }

  Future<void> _recoverOwnedGroupKeys() async {
    final client = _availableSupabaseClient;
    if (_groupKeyRecoveryInProgress || !mounted || client?.auth.currentUser == null) return;
    _groupKeyRecoveryInProgress = true;
    try {
      await GroupMessageCrypto.recoverOwnedGroupsInBackground(client!);
    } catch (_) {
      // Recovery is best-effort and retries on the next foreground sync.
    } finally {
      _groupKeyRecoveryInProgress = false;
    }
  }

  Future<void> _syncOfflineQueues() async {
    if (_offlineSyncInProgress || !mounted ||
        _availableSupabaseClient?.auth.currentUser == null) return;
    _offlineSyncInProgress = true;
    var changed = false;
    try {
      final transport = await _ensureMessageTransportV2();
      final received = await transport.drainInbox();
      if (received > 0) changed = true;
      final retriedAttachments = await _retryPendingAttachmentMessages(transport);
      if (retriedAttachments > 0) changed = true;
      try {
        final receipts = await transport.fetchSentReceipts();
        for (final receipt in receipts) {
          final messageId = receipt['message_id']?.toString();
          final recipientId = receipt['recipient_id']?.toString();
          final recipientDeviceId = receipt['recipient_device_id']?.toString();
          final status = receipt['status']?.toString();
          if (messageId == null || recipientId == null || recipientDeviceId == null || status == null) continue;
          _Chat? chat;
          for (final candidate in _chats) {
            if (candidate.peerId == recipientId) { chat = candidate; break; }
          }
          if (chat != null) {
            var localStateChanged = false;
            final messageIndex = chat.messageIds.indexOf(messageId);
            final isAttachmentMessage = messageIndex >= 0 &&
                messageIndex < chat.messages.length &&
                chat.messages[messageIndex].startsWith(_attachmentPrefix);
            if (isAttachmentMessage) {
              chat.pendingAttachments.removeWhere(
                (pending) => pending['_pending_message_id']?.toString() == messageId,
              );
              localStateChanged = true;
            }
            if (const {'delivered', 'read'}.contains(status)) {
              final current = chat.deliveryStatuses[messageId];
              final effective = current == 'read' || status == 'read'
                  ? 'read'
                  : 'delivered';
              if (current != effective) {
                chat.deliveryStatuses[messageId] = effective;
                localStateChanged = true;
              }
            }
            if (localStateChanged) {
              await _saveChats();
              changed = true;
            }
            // Clear this device's exact ciphertext only after its sender-side
            // state is durably recorded. Other device outboxes remain intact.
            await transport.completeDeviceMessage(messageId, recipientDeviceId);
          }
        }
      } catch (error) {
        _reportOfflineSyncError('Could not refresh v2 delivery receipts: $error');
      }
      // If the app stopped after persisting the sender's accepted state but
      // before clearing the local outbox, finish that cleanup safely.
      for (final chat in _chats) {
        for (var index = 0; index < chat.messageIds.length; index++) {
          final id = chat.messageIds[index];
          final status = chat.deliveryStatuses[id];
          final isAttachmentMessage = index < chat.messages.length &&
              chat.messages[index].startsWith(_attachmentPrefix);
          if (!isAttachmentMessage &&
              status == 'sent') {
            await transport.completeMessage(id);
          }
        }
      }
      // Recover text messages saved locally before a process interruption or
      // before a recipient device key became available. The stable message ID
      // and v2 outbox make this safe to retry without creating duplicates.
      for (final chat in List<_Chat>.from(_chats)) {
        final peerId = chat.peerId;
        if (peerId == null) continue;
        for (var index = 0; index < chat.messages.length; index++) {
          if (index >= chat.messageIds.length) continue;
          final messageId = chat.messageIds[index];
          final status = chat.deliveryStatuses[messageId];
          if (status != 'queued' && status != 'sending') continue;
          final raw = chat.messages[index];
          if (raw.startsWith(_incomingPrefix) || raw.startsWith(_attachmentPrefix)) continue;
          try {
            final metadata = chat.messageMetadata[messageId];
            await transport.send(
              recipientId: peerId,
              messageId: messageId,
              plaintext: raw,
              metadata: metadata,
            );
            chat.deliveryStatuses[messageId] = 'sent';
            await _saveChats();
            await transport.completeMessage(messageId);
            changed = true;
          } catch (error) {
            _reportOfflineSyncError('Queued message $messageId to ${chat.displayName} remains pending: $error');
          }
        }
      }
      if (changed && mounted) {
        await _saveChats();
        if (mounted) setState(() {});
      }
    } catch (error) {
      _reportOfflineSyncError('Message transport v2 sync failed: $error');
    } finally {
      _offlineSyncInProgress = false;
    }
  }

  /// Retries attachments that were already submitted by the user but whose
  /// upload or encrypted envelope delivery failed. Merely selected attachments
  /// have no message ID/status and are never sent automatically.
  Future<void> _discardCompressedUploadCopy(Map<String, dynamic> pending) async {
    final copy = pending['_upload_copy'];
    if (copy is! Map) return;
    final id = copy['web_id']?.toString() ?? copy['id']?.toString();
    if (kIsWeb) {
      final userId = _availableSupabaseClient?.auth.currentUser?.id;
      if (userId != null && id != null && id.isNotEmpty) {
        try { await (await WebAttachmentVault.open(userId: userId)).delete(id); } catch (_) {}
      }
      return;
    }
    final path = copy['path']?.toString();
    if (path != null && path.isNotEmpty) {
      try {
        final file = File(path);
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
  }

  Future<int> _retryPendingAttachmentMessages(MessageTransportV2 transport) async {
    var recovered = 0;
    for (final chat in List<_Chat>.from(_chats)) {
      final peerId = chat.peerId;
      if (peerId == null || peerId.isEmpty || chat.pendingAttachments.isEmpty) continue;
      for (final pending in List<Map<String, dynamic>>.from(chat.pendingAttachments)) {
        final messageId = pending['_pending_message_id']?.toString();
        if (messageId == null || messageId.isEmpty) continue;
        final status = chat.deliveryStatuses[messageId];
        // Failed items remain user-controlled, but a stale "sending" state
        // means the previous process stopped before completing this attempt.
        if (!shouldRetryAndroidAttachmentInBackground(status)) continue;
        if (!AttachmentDeliveryCoordinator.tryAcquire(messageId)) continue;
        final index = chat.messageIds.indexOf(messageId);
        if (index < 0 || index >= chat.messages.length) {
          AttachmentDeliveryCoordinator.release(messageId);
          continue;
        }
        try {
          chat.deliveryStatuses[messageId] = 'sending';
          await _saveChats();
          final name = pending['name']?.toString() ?? 'Attachment';
          final kind = pending['kind']?.toString() ?? 'file';
          Map<String, dynamic>? cloudMetadata =
              pending['_pending_cloud_metadata'] is Map
                  ? Map<String, dynamic>.from(pending['_pending_cloud_metadata'] as Map)
                  : null;
          final uploadCopy = pending['_upload_copy'] is Map
              ? Map<String, dynamic>.from(pending['_upload_copy'] as Map)
              : pending;
          if (cloudMetadata == null) {
            if (kIsWeb) {
              final userId = _availableSupabaseClient?.auth.currentUser?.id;
              if (userId == null) throw StateError('Sign in before retrying attachments.');
              final localId = uploadCopy['web_id']?.toString() ?? uploadCopy['id']?.toString();
              if (localId == null || localId.isEmpty) {
                throw StateError('The saved browser attachment is missing its local ID.');
              }
              final bytes = await (await WebAttachmentVault.open(userId: userId)).readBytes(localId);
              cloudMetadata = await CloudAttachmentService().uploadBytes(
                bytes: bytes,
                recipientId: peerId,
                attachmentId: messageId,
                name: name,
                kind: kind,
              );
            } else if (defaultTargetPlatform == TargetPlatform.android) {
              final uploadKey = pending['_upload_key']?.toString() ??
                  WebCloudAttachmentService.createUploadKey();
              pending['_upload_key'] = uploadKey;
              await _saveChats();
              cloudMetadata = await AndroidAttachmentSender.upload(
                attachment: uploadCopy,
                recipientId: peerId,
                messageId: messageId,
                name: name,
                kind: kind,
                encryptionKey: uploadKey,
              );
            } else {
              final temporary = await AttachmentVault.decryptToTemporary(uploadCopy);
              try {
                cloudMetadata = await CloudAttachmentService().upload(
                  sourcePath: temporary.path,
                  recipientId: peerId,
                  attachmentId: messageId,
                  name: name,
                  kind: kind,
                );
              } finally {
                if (await temporary.exists()) await temporary.delete();
              }
            }
            final expiry = chat.messageMetadata[messageId]?['expires_at'];
            if (expiry is String) cloudMetadata['expires_at'] = expiry;
            pending.remove('_upload_key');
            pending['_pending_cloud_metadata'] = Map<String, dynamic>.from(cloudMetadata);
            await _saveChats();
          }

          final expiry = chat.messageMetadata[messageId]?['expires_at'];
          if (expiry is String) cloudMetadata['expires_at'] = expiry;
          final localMetadata = Map<String, dynamic>.from(pending)
            ..remove('_pending_message_id')
            ..remove('_pending_cloud_metadata')
            ..remove('_upload_copy');
          localMetadata['cloud_metadata'] = Map<String, dynamic>.from(cloudMetadata);
          chat.messages[index] = '$_attachmentPrefix${jsonEncode(localMetadata)}';
          chat.deliveryStatuses[messageId] = 'sending';
          await _saveChats();

          await transport.send(
            recipientId: peerId,
            messageId: messageId,
            plaintext: '📎 $name',
            metadata: cloudMetadata,
          );
          chat.deliveryStatuses[messageId] = 'sent';
          await _saveChats();
          await transport.completeMessage(messageId);
          chat.pendingAttachments.remove(pending);
          await _saveChats();
          await _discardCompressedUploadCopy(pending);

          recovered++;
        } catch (error) {
          chat.deliveryStatuses[messageId] = 'failed';
          await _saveChats();
          _reportOfflineSyncError(
            'Attachment $messageId to ${chat.displayName} remains queued for retry: $error',
          );
        } finally {
          AttachmentDeliveryCoordinator.release(messageId);
        }
      }
    }
    return recovered;
  }

  Future<void> _recoverStoredAttachments({bool retryOnly = false}) async {
    if (_attachmentRecoveryInProgress || !mounted) return;
    _attachmentRecoveryInProgress = true;
    var changed = false;
    try {
    for (final chat in _chats) {
      for (var index = 0; index < chat.messages.length; index++) {
        final raw = chat.messages[index];
        final incoming = raw.startsWith(_incomingPrefix);
        final content = incoming ? raw.substring(_incomingPrefix.length) : raw;
        if (!content.startsWith(_attachmentPrefix)) continue;
        Map<String, dynamic> local;
        try {
          local = Map<String, dynamic>.from(
            jsonDecode(content.substring(_attachmentPrefix.length)) as Map,
          );
        } catch (_) {
          continue;
        }
        // Respect disappearing-message expiry before attempting recovery.
        final messageId = index < chat.messageIds.length ? chat.messageIds[index] : null;
        if (retryOnly && (messageId == null || !_attachmentsNeedingRecovery.contains(messageId))) continue;
        final expiryRaw = messageId == null
            ? null
            : chat.messageMetadata[messageId]?['expires_at'];
        final expiry = expiryRaw is String ? DateTime.tryParse(expiryRaw) : null;
        if (expiry != null && !expiry.isAfter(DateTime.now().toUtc())) continue;

        // A path can exist while containing a truncated or undecryptable file.
        // Validate the encrypted vault contents, not just the filesystem entry.
        if (await AttachmentVault.isReadable(local)) {
          if (messageId != null) _attachmentsNeedingRecovery.remove(messageId);
          continue;
        }
        if (messageId != null) _attachmentsNeedingRecovery.add(messageId);
        final cloud = local['cloud_metadata'] ??
            (messageId == null ? null : chat.messageMetadata[messageId]);
        if (cloud is! Map || cloud['storage_path'] is! String) {
          if (messageId != null) _attachmentsNeedingRecovery.remove(messageId);
          continue;
        }
        final cloudMetadata = Map<String, dynamic>.from(cloud);
        final cloudExpiryRaw = cloudMetadata['expires_at'];
        final cloudExpiry = cloudExpiryRaw is String
            ? DateTime.tryParse(cloudExpiryRaw)
            : null;
        if (cloudExpiry != null && !cloudExpiry.isAfter(DateTime.now().toUtc())) {
          if (messageId != null) _attachmentsNeedingRecovery.remove(messageId);
          continue;
        }
        try {
          final restored = await _saveIncomingCloudAttachment(cloudMetadata);
          chat.messages[index] =
              '${incoming ? _incomingPrefix : ''}$_attachmentPrefix${jsonEncode(restored)}';
          chat.preview = '📎 ${restored['name']}';
          if (messageId != null) _attachmentsNeedingRecovery.remove(messageId);
          changed = true;
        } catch (error) {
          if (messageId != null) _attachmentsNeedingRecovery.add(messageId);
          debugPrint('Stored attachment recovery failed: $error');
        }
      }
    }
    if (changed) {
      await _saveChats();
      if (mounted) setState(() {});
    }
    } finally {
      _attachmentRecoveryInProgress = false;
    }
  }

  Future<void> _restoreMissingIncomingAttachment(
    _Chat chat,
    String messageId,
    Map<String, dynamic> cloudMetadata,
  ) async {
    if (kIsWeb) return;
    final index = chat.messageIds.indexOf(messageId);
    if (index < 0 || index >= chat.messages.length) return;
    final raw = chat.messages[index];
    final incoming = raw.startsWith(_incomingPrefix);
    final content = incoming ? raw.substring(_incomingPrefix.length) : raw;
    if (!content.startsWith(_attachmentPrefix)) return;
    Map<String, dynamic> local;
    try {
      local = Map<String, dynamic>.from(
        jsonDecode(content.substring(_attachmentPrefix.length)) as Map,
      );
    } catch (_) {
      return;
    }
    final expiryRaw = cloudMetadata['expires_at'];
    final expiry = expiryRaw is String ? DateTime.tryParse(expiryRaw) : null;
    if (expiry != null && !expiry.isAfter(DateTime.now().toUtc())) return;
    if (await AttachmentVault.isReadable(local)) return;

    try {
      final restored = await _saveIncomingCloudAttachment(cloudMetadata);
      chat.messages[index] =
          '${incoming ? _incomingPrefix : ''}$_attachmentPrefix${jsonEncode(restored)}';
      chat.preview = '📎 ${restored['name']}';
    } catch (error) {
      // Keep the already-visible placeholder. The envelope remains unacked,
      // so the next inbox lease retry will re-enter this recovery path.
      local['download_state'] = 'failed';
      local['download_error'] = 'Attachment download failed.';
      chat.messages[index] =
          '${incoming ? _incomingPrefix : ''}$_attachmentPrefix${jsonEncode(local)}';
      await _saveChats();
      rethrow;
    }
  }


  Future<void> _downloadIncomingAttachmentInBackground(
    _Chat chat,
    String messageId,
    Map<String, dynamic> cloudMetadata,
  ) async {
    try {
      final local = await _saveIncomingCloudAttachment(cloudMetadata);
      if (!mounted) return;
      final index = chat.messageIds.indexOf(messageId);
      if (index < 0 || index >= chat.messages.length) return;
      final raw = chat.messages[index];
      final incoming = raw.startsWith(_incomingPrefix);
      final content = incoming ? raw.substring(_incomingPrefix.length) : raw;
      if (!content.startsWith(_attachmentPrefix)) return;
      chat.messages[index] =
          '${incoming ? _incomingPrefix : ''}$_attachmentPrefix${jsonEncode(local)}';
      chat.preview = '📎 ${local['name']}';
      await _saveChats();
      if (mounted) setState(() {});
    } catch (error, stackTrace) {
      debugPrint('Background incoming attachment download failed: $error\n$stackTrace');
      if (!mounted) return;
      final index = chat.messageIds.indexOf(messageId);
      if (index < 0 || index >= chat.messages.length) return;
      final raw = chat.messages[index];
      final incoming = raw.startsWith(_incomingPrefix);
      final content = incoming ? raw.substring(_incomingPrefix.length) : raw;
      if (!content.startsWith(_attachmentPrefix)) return;
      try {
        final local = Map<String, dynamic>.from(
          jsonDecode(content.substring(_attachmentPrefix.length)) as Map,
        );
        local['download_state'] = 'failed';
        local['download_error'] = 'Attachment download failed.';
        chat.messages[index] =
            '${incoming ? _incomingPrefix : ''}$_attachmentPrefix${jsonEncode(local)}';
        await _saveChats();
        if (mounted) setState(() {});
      } catch (saveError) {
        debugPrint('Could not persist incoming attachment failure state: $saveError');
      }
    }
  }

  Future<void> _persistSyncedEnvelope(_Chat chat, Map<String, dynamic> message, VoidCallback markChanged) async {
    final id = message['id'] as String?;
    final metadata = message['metadata'] is Map
        ? Map<String, dynamic>.from(message['metadata'] as Map)
        : <String, dynamic>{};
    final effectiveMessageId = id ?? LiveChatSession.newMessageId();
    if (id != null && chat.messageIds.contains(id)) {
      metadata['transport_version'] = 2;
      chat.messageMetadata[id] = {
        ...?chat.messageMetadata[id],
        ...metadata,
      };
      if (metadata['kind'] == 'attachment') {
        await _restoreMissingIncomingAttachment(chat, id, metadata);
        markChanged();
      }
      // Only acknowledge after the attachment reference has been repaired.
      await _saveChats();
      return;
    }
    if (metadata['kind'] == 'reaction') {
      final targetId = metadata['target_id'];
      final emoji = metadata['emoji'];
      final senderId = message['from']?.toString() ?? '';
      if (targetId is! String || targetId.isEmpty || senderId.isEmpty || emoji is! String) {
        throw const FormatException('Incoming reaction is missing its target, sender, or emoji.');
      }
      if (!chat.messageIds.contains(targetId)) {
        // Keep the server envelope queued. It can be applied after the target
        // message is recovered; never acknowledge an unapplied reaction.
        throw StateError('Reaction target $targetId is not saved on this device yet.');
      }
      final extras = chat.messageMetadata[targetId] ?? <String, dynamic>{};
      final reactions = (extras['reactions'] as List? ?? const [])
          .map((item) => Map<String, dynamic>.from(item as Map))
          .toList();
      reactions.removeWhere((item) => item['user_id'] == senderId);
      if (emoji.isNotEmpty) reactions.add({'user_id': senderId, 'emoji': emoji});
      extras['reactions'] = reactions;
      chat.messageMetadata[targetId] = extras;
      markChanged();
      await _saveChats();
      return;
    }
    metadata['transport_version'] = 2;
    if (metadata['kind'] == 'attachment') {
      if (kIsWeb) {
        // Keep the existing web receive flow unchanged.
        final local = await _saveIncomingCloudAttachment(metadata);
        chat.messages.add('$_incomingPrefix$_attachmentPrefix${jsonEncode(local)}');
        chat.preview = '📎 ${local['name']}';
        if (_activeChatPeerId != chat.peerId) chat.unreadCount++;
        chat.messageMetadata[effectiveMessageId] = metadata;
      } else {
        final messageId = effectiveMessageId;
        final placeholder = incomingAttachmentPlaceholder(metadata, messageId);
        // Persist the incoming bubble before downloading/decrypting. If storage
        // fails, the recipient still sees the message and the inbox lease is
        // deliberately left unacknowledged for retry.
        chat.messages.add(
          '$_incomingPrefix$_attachmentPrefix${jsonEncode(placeholder)}',
        );
        if (!chat.messageIds.contains(messageId)) chat.messageIds.add(messageId);
        chat.preview = '📎 ${placeholder['name']}';
        if (_activeChatPeerId != chat.peerId) chat.unreadCount++;
        chat.messageMetadata[messageId] = metadata;
        markChanged();
        await _saveChats();
        // Persist the placeholder to acknowledge the inbox envelope. Download
        // continues independently and can recover from its saved cloud locator.
        unawaited(_downloadIncomingAttachmentInBackground(
          chat,
          messageId,
          Map<String, dynamic>.from(metadata),
        ));
      }
    } else {
      final text = message['text'] as String?;
      if (text == null || text.isEmpty) {
        throw const FormatException('Incoming message body is missing or empty.');
      }
      chat.messages.add('$_incomingPrefix$text');
      chat.preview = text;
      if (_activeChatPeerId != chat.peerId) chat.unreadCount++;
      if (id != null) chat.messageMetadata[id] = metadata;
    }
    if (!chat.messageIds.contains(effectiveMessageId)) {
      chat.messageIds.add(effectiveMessageId);
    }
    markChanged();
    // deliverPending acknowledges only after this durable write succeeds.
    await _saveChats();
  }

  Future<void> _loadTranslationSettings() async {
    try {
      final language = await _translationSettingsStorage.read(key: 'mickey_preferred_language');
      final enabled = await _translationSettingsStorage.read(key: 'mickey_auto_translate');
      if (!mounted) return;
      setState(() {
        if (language != null && supportedChatLanguages.containsKey(language)) _preferredLanguage = language;
        _autoTranslate = enabled == 'true';
      });
    } catch (_) {}
  }

  Future<void> _setPreferredLanguage(String language) async {
    setState(() => _preferredLanguage = language);
    try { await _translationSettingsStorage.write(key: 'mickey_preferred_language', value: language); } catch (_) {}
  }

  Future<void> _showSupport() async {
    const email = 'mickeychatbox@gmail.com';
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Mickey Chatbox Support'),
        content: const Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Need help or found a problem? Email our support team.'),
            SizedBox(height: 12),
            SelectableText(email),
            SizedBox(height: 8),
            Text('Please include a description of the issue, what you were doing, and your app version. Do not send passwords or verification codes.'),
          ],
        ),
        actions: [
          TextButton(onPressed: () async {
            await Clipboard.setData(const ClipboardData(text: email));
            if (dialogContext.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Support email copied.')));
          }, child: const Text('Copy email')),
          FilledButton.icon(
            onPressed: () async {
              final uri = Uri(scheme: 'mailto', path: email, queryParameters: {'subject': 'Mickey Chatbox support'});
              if (await canLaunchUrl(uri)) {
                await launchUrl(uri, mode: LaunchMode.externalApplication);
              } else if (dialogContext.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No email app is available. Copy the support address instead.')));
              }
            },
            icon: const Icon(Icons.email_outlined),
            label: const Text('Email support'),
          ),
        ],
      ),
    );
  }

  Future<void> _setAutoTranslate(bool enabled) async {
    setState(() => _autoTranslate = enabled);
    try { await _translationSettingsStorage.write(key: 'mickey_auto_translate', value: enabled.toString()); } catch (_) {}
  }

  // Serialize encrypted chat-store writes. Attachment sends trigger several
  // closely spaced saves (local insert, upload status, receipt/sync callbacks).
  // Without a queue, an older snapshot can finish last and erase a newly-added
  // attachment from durable history even though it was already rendered.
  Future<void> _chatSaveQueue = Future<void>.value();

  Future<void> _saveChats() {
    // Capture the chat state only when this write reaches the head of the
    // queue. Capturing it before enqueueing lets a delayed caller append an
    // older snapshot behind a newer save and roll back messages/attachments.
    final write = _chatSaveQueue.then((_) {
      final snapshot = _chats.map((chat) => chat.toMap()).toList();
      return widget.store.saveChats(snapshot);
    });
    _chatSaveQueue = write.catchError((Object _) {});
    return write;
  }

  Future<void> _loadDirectoryContacts() async {
    final client = _availableSupabaseClient;
    if (client == null) return;
    try {
      final rows = await BackendRetry.run(() => client.rpc('list_my_contacts'));
      final directoryRows = (rows as List).cast<Map<String, dynamic>>();
      for (final row in directoryRows) {
        final name = (row['display_name'] as String? ?? '').trim();
        final id = row['id'] as String?;
        if (name.isNotEmpty && id != null) _contactIdsByName[name.toLowerCase()] = id;
      }
      final names = directoryRows.map((row) => (row['display_name'] as String? ?? '').trim()).where((name) => name.isNotEmpty).toList();
      final merged = [..._contacts];
      for (final name in names) {
        if (!merged.any((item) => item.toLowerCase() == name.toLowerCase())) merged.add(name);
      }
      if (merged.length != _contacts.length) {
        await widget.store.saveContacts(merged);
        if (mounted) setState(() { _contacts..clear()..addAll(merged); });
      }
    } catch (_) {
      // Offline use remains available; the local encrypted contact list is preserved.
    }
  }

  Future<String?> _requestBackupPassphrase({required bool confirm}) async {
    final password = TextEditingController();
    final repeated = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(confirm ? 'Protect your backup' : 'Unlock your backup'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: password, obscureText: true, decoration: const InputDecoration(labelText: 'Backup passphrase')),
            if (confirm) TextField(controller: repeated, obscureText: true, decoration: const InputDecoration(labelText: 'Confirm passphrase')),
            const SizedBox(height: 8),
            const Text('Use at least 12 characters. Mickey Chatbox cannot recover a forgotten backup passphrase.'),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () {
            if (password.text.trim().length < 12) return;
            if (confirm && password.text != repeated.text) return;
            Navigator.pop(context, password.text);
          }, child: Text(confirm ? 'Create backup' : 'Unlock')) ,
        ],
      ),
    );
    await _disposeDialogControllers([password, repeated]);
    if (result == null || result.trim().length < 12) return null;
    return result;
  }

  static const String _backupAttachmentPrefix = '@mickey-attachment:';

  Map<String, dynamic>? _backupAttachmentMetadata(String message) {
    if (!message.startsWith(_backupAttachmentPrefix)) return null;
    try {
      return Map<String, dynamic>.from(jsonDecode(message.substring(_backupAttachmentPrefix.length)) as Map);
    } catch (_) {
      return null;
    }
  }

  Future<void> _exportEncryptedBackup() async {
    final passphrase = await _requestBackupPassphrase(confirm: true);
    if (passphrase == null || !mounted) return;
    File? exportFile;
    final temporaryFiles = <File>[];
    try {
      final chats = widget.store.loadChats();
      final found = <String, Map<String, dynamic>>{};
      for (final chat in chats) {
        final messages = chat['messages'];
        if (messages is! List) continue;
        for (final message in messages.whereType<String>()) {
          final metadata = _backupAttachmentMetadata(message);
          final id = metadata?['id'];
          if (metadata != null && id is String && id.isNotEmpty) found[id] = metadata;
        }
      }
      final attachments = <ChatterBackupAttachment>[];
      var totalBytes = 0;
      for (final metadata in found.values) {
        late final Uint8List bytes;
        if (kIsWeb) {
          final userId = Supabase.instance.client.auth.currentUser?.id;
          final id = metadata['web_id'] as String? ?? metadata['id'] as String?;
          if (userId == null || id == null || id.isEmpty) throw StateError('A browser attachment is missing its local identifier.');
          bytes = await (await WebAttachmentVault.open(userId: userId)).readBytes(id);
        } else {
          final temp = await AttachmentVault.decryptToTemporary(metadata);
          temporaryFiles.add(temp);
          bytes = await temp.readAsBytes();
        }
        totalBytes += bytes.length;
        if (totalBytes > EncryptedBackupService.maxAttachmentBytes) {
          throw const FormatException('Attachments exceed the 18 MB backup safety limit. Back up larger files separately.');
        }
        attachments.add(ChatterBackupAttachment(
          id: metadata['id'] as String,
          name: metadata['name'] as String? ?? 'Attachment',
          kind: metadata['kind'] as String? ?? 'file',
          bytes: bytes,
        ));
      }
      final bytes = await EncryptedBackupService.encrypt(
        contacts: widget.store.loadContacts(),
        chats: chats,
        attachments: attachments,
        passphrase: passphrase,
      );
      final backupName = 'chatter-backup-${DateTime.now().millisecondsSinceEpoch}.chatterbackup';
      if (kIsWeb) {
        await exportBytes(name: backupName, mimeType: 'application/octet-stream', bytes: bytes);
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Encrypted backup download started.')));
      } else {
        final directory = await getTemporaryDirectory();
        exportFile = File('${directory.path}/$backupName');
        await exportFile.writeAsBytes(bytes, flush: true);
        await SharePlus.instance.share(ShareParams(
          files: [XFile(exportFile.path)],
          subject: 'Mickey Chatbox encrypted backup',
          text: 'This backup includes conversations and their attachments. Keep your passphrase separate from the file.',
        ));
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Backup export failed: $error')));
    } finally {
      for (final file in temporaryFiles) {
        try { if (await file.exists()) await file.delete(); } catch (_) {}
      }
      try {
        if (exportFile != null && await exportFile.exists()) await exportFile.delete();
      } catch (_) {
        // The encrypted export can be removed by normal temporary-file cleanup.
      }
    }
  }

  Future<void> _importEncryptedBackup() async {
    PlatformFile? selectedFile;
    try {
      selectedFile = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['chatterbackup'],
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not open backup picker: $error')));
      return;
    }
    if (selectedFile == null || !mounted) return;
    late final Uint8List bytes;
    try {
      if (kIsWeb) {
        final browserBytes = await selectedFile.readAsBytes();
        if (browserBytes.isEmpty) throw StateError('The selected backup file is empty.');
        if (browserBytes.length > EncryptedBackupService.maxBackupBytes) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Backup file exceeds the 30 MB safety limit.')));
          return;
        }
        bytes = browserBytes;
      } else if (selectedFile.path != null) {
        final backupFile = File(selectedFile.path!);
        final size = await backupFile.length();
        if (size > EncryptedBackupService.maxBackupBytes) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Backup file exceeds the 36 MB safety limit.')));
          return;
        }
        bytes = await backupFile.readAsBytes();
      } else {
        bytes = await selectedFile.readAsBytes();
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not read backup file: $error')));
      return;
    }
    if (!mounted) return;
    final passphrase = await _requestBackupPassphrase(confirm: false);
    if (passphrase == null || !mounted) return;
    final stagedAttachments = <Map<String, dynamic>>[];
    final temporaryFiles = <File>[];
    try {
      final backup = await EncryptedBackupService.decrypt(bytes: bytes, passphrase: passphrase);
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Restore this backup?'),
          content: Text(
            'Restoring replaces your contacts and chat history and restores ${backup.attachments.length} attachment(s). Existing local data will be replaced.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Replace local data')),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;

      final restoredById = <String, Map<String, dynamic>>{};
      final directory = kIsWeb ? null : await getTemporaryDirectory();
      for (final attachment in backup.attachments) {
        late final Map<String, dynamic> metadata;
        if (kIsWeb) {
          final userId = Supabase.instance.client.auth.currentUser?.id;
          if (userId == null) throw StateError('Sign in before restoring browser attachments.');
          await (await WebAttachmentVault.open(userId: userId)).saveBytes(id: attachment.id, bytes: attachment.bytes);
          metadata = {
            'id': attachment.id,
            'web_id': attachment.id,
            'name': attachment.name,
            'size': attachment.bytes.length,
            'kind': attachment.kind,
          };
        } else {
          final temp = File('${directory!.path}/chatter-restore-${DateTime.now().microsecondsSinceEpoch}-${attachment.id.hashCode}.tmp');
          temporaryFiles.add(temp);
          await temp.writeAsBytes(attachment.bytes, flush: true);
          metadata = await AttachmentVault.save(
            sourcePath: temp.path,
            fileName: attachment.name,
            originalSize: attachment.bytes.length,
            kind: attachment.kind,
          );
        }
        stagedAttachments.add(metadata);
        restoredById[attachment.id] = metadata;
      }

      final restoredChats = backup.chats.map((chat) {
        final copy = Map<String, dynamic>.from(chat);
        final messages = (copy['messages'] as List).cast<String>().map((message) {
          final oldMetadata = _backupAttachmentMetadata(message);
          final oldId = oldMetadata?['id'];
          if (oldMetadata == null || oldId is! String) return message;
          final replacement = restoredById[oldId];
          if (replacement == null) {
            throw FormatException('A conversation references a missing attachment: ${oldMetadata['name'] ?? oldId}');
          }
          return '$_backupAttachmentPrefix${jsonEncode(replacement)}';
        }).toList();
        copy['messages'] = messages;
        return copy;
      }).toList();

      await widget.store.replaceAll(contacts: backup.contacts, chats: restoredChats);
      if (!mounted) return;
      setState(() {
        _contacts..clear()..addAll(backup.contacts);
        _chats..clear()..addAll(restoredChats.map(_Chat.fromMap));
        _tab = 0;
      });
      stagedAttachments.clear();
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Encrypted backup and attachments restored on this device.')));
    } catch (error) {
      for (final metadata in stagedAttachments) {
        try {
          if (kIsWeb) {
            final userId = Supabase.instance.client.auth.currentUser?.id;
            final id = metadata['web_id'] as String? ?? metadata['id'] as String?;
            if (userId != null && id != null) await (await WebAttachmentVault.open(userId: userId)).delete(id);
          } else {
            await AttachmentVault.deleteStoredAttachment(metadata);
          }
        } catch (_) {}
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Backup restore failed. Existing conversations were kept: $error')));
    } finally {
      for (final file in temporaryFiles) {
        try { if (await file.exists()) await file.delete(); } catch (_) {}
      }
    }
  }

  Future<void> _deleteAccount() async {
    final client = _availableSupabaseClient;
    final user = client?.auth.currentUser;
    final email = user?.email;
    if (client == null || user == null || email == null || email.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Sign in with a verified email address to delete your account.')));
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Permanently delete your account?'),
        content: const Text('This deletes your Mickey Chatbox account and account-directory profile. Your encrypted chats and attachments stored only on this device will also be cleared after server deletion succeeds. This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await client.auth.resetPasswordForEmail(email);
    } on AuthException {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not send the account-deletion verification email. Try again shortly.')));
      return;
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not request email verification. Check your connection and try again.')));
      return;
    }
    if (!mounted) return;

    final codeController = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Verify account deletion'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('A fresh six-digit code was requested for $email. Enter it to permanently delete this account.'),
            const SizedBox(height: 12),
            TextField(
              controller: codeController,
              autofocus: true,
              keyboardType: TextInputType.number,
              maxLength: 6,
              decoration: const InputDecoration(labelText: 'Email verification code'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final value = codeController.text.trim();
              if (RegExp(r'^\d{6}$').hasMatch(value)) Navigator.pop(dialogContext, value);
            },
            child: const Text('Verify and delete'),
          ),
        ],
      ),
    );
    await _disposeDialogControllers([codeController]);
    if (code == null || !mounted) return;
    try {
      await client.auth.verifyOTP(email: email, token: code, type: OtpType.recovery);
      try { await PushNotificationService.instance.unregisterForSignOut(); } catch (_) {}
      final response = await client.functions.invoke('delete-account', body: <String, dynamic>{});
      if (response.status < 200 || response.status >= 300) throw Exception('The server did not confirm account deletion.');
      final payload = response.data;
      if (payload is! Map || payload['deleted'] != true) throw Exception('The server did not confirm account deletion.');

      await widget.store.clearAllData();
      try { await AttachmentVault.clearAll(); } catch (_) {}
      await client.auth.signOut();
      if (!mounted) return;
      setState(() {
        _contacts.clear();
        _chats.clear();
        _chatSearch.clear();
        _search.clear();
        _tab = 0;
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Your account was deleted and local Mickey Chatbox data was cleared.')));
    } on AuthException {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('The email code is invalid or expired. Request a new code and try again.')));
    } on FunctionException catch (error) {
      final details = error.details;
      final message = details is Map && details['error'] is String
          ? details['error'] as String
          : 'Account deletion was not completed. Your local data was kept.';
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Account deletion was not confirmed. Your local data was kept.')));
    }
  }

  Future<void> _clearLocalData() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete local Mickey Chatbox data?'),
        content: const Text('This permanently clears contacts and chat history stored on this device. It cannot remove screenshots or copies held by other people.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete data')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      // Clear and refresh the primary chat UI before touching attachment storage.
      // Platform storage plugins can be slow or unavailable in tests; they must
      // never delay the visible completion of deleting contacts and conversations.
      await widget.store.clearAllData();
      if (!mounted) return;
      setState(() {
        _contacts.clear();
        _chats.clear();
        _chatSearch.clear();
        _search.clear();
        _tab = 0;
      });

      try {
        await AttachmentVault.clearAll();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Local contacts, chats and attachments deleted.')),
        );
      } catch (_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Contacts and chats deleted, but some attachment files could not be cleared. Please retry after restarting Mickey Chatbox.')),
        );
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not delete local data: $error')));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    chatterOnMessageNotification = null;
    chatterIsConversationVisible = null;
    unawaited(_callKitEvents?.cancel());
    unawaited(_incomingCallRooms?.cancel());
    _incomingCallPollTimer?.cancel();
    _offlineSyncTimer?.cancel();
    _search.dispose();
    _chatSearch.dispose();
    super.dispose();
  }

  Future<void> _findAndAddUser() => _addContact();

  Future<void> _addContact({String? initialQuery}) async {
    final client = _availableSupabaseClient;
    if (client == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Sign in to search Chatter users.')));
      return;
    }
    final controller = TextEditingController(text: initialQuery ?? '');
    List<Map<String, dynamic>> results = [];
    bool searching = false;
    String? errorText;
    Future<void> runSearch(StateSetter refresh) async {
      final q = controller.text.trim();
      if (q.length < 3) { refresh(() => errorText = 'Enter at least 3 characters.'); return; }
      refresh(() { searching = true; errorText = null; });
      try {
        final rows = await BackendRetry.run(() => client.rpc('search_users', params: {'search_query': q}));
        refresh(() { results = (rows as List).cast<Map<String, dynamic>>(); searching = false; });
      } catch (e) { refresh(() { searching = false; errorText = 'Search failed: $e'; }); }
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          title: const Text('Find people'),
          content: SizedBox(
            width: 420, height: 430,
            child: Column(children: [
              TextField(
                controller: controller, autofocus: true,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => runSearch(refresh),
                decoration: InputDecoration(
                  labelText: 'Email, username, phone or token ID',
                  suffixIcon: IconButton(icon: const Icon(Icons.search), onPressed: () => runSearch(refresh)),
                ),
              ),
              const SizedBox(height: 10),
              if (searching) const LinearProgressIndicator(),
              if (errorText != null) Padding(padding: const EdgeInsets.all(8), child: Text(errorText!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
              Expanded(child: results.isEmpty
                ? Center(child: Text(searching ? 'Searching…' : 'Search by email, username, phone number or token ID.'))
                : ListView.separated(
                    itemCount: results.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final p = results[index];
                      final name = (p['display_name'] as String? ?? 'Chatter user').trim();
                      final avatar = p['avatar_url'] as String?;
                      final username = p['username'] as String?;
                      final bio = p['bio'] as String? ?? '';
                      final city = p['city'] as String? ?? '';
                      final country = p['country'] as String? ?? '';
                      final token = p['public_token'] as String? ?? '';
                      final emailMask = p['email_display'] as String?;
                      final phoneMask = p['phone_display'] as String?;
                      return ListTile(
                        contentPadding: const EdgeInsets.symmetric(vertical: 5),
                        leading: CircleAvatar(
                          backgroundImage: avatar == null || avatar.isEmpty ? null : NetworkImage(avatar),
                          child: avatar == null || avatar.isEmpty ? const Icon(Icons.person) : null,
                        ),
                        title: Text(name, softWrap: true),
                        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          if (username != null && username.isNotEmpty) Text('@$username'),
                          if (bio.isNotEmpty) Text(bio, maxLines: 2, overflow: TextOverflow.ellipsis),
                          if (city.isNotEmpty || country.isNotEmpty) Text([city,country].where((v) => v.isNotEmpty).join(', ')),
                          if (emailMask != null) const Text('Email: ******'),
                          if (phoneMask != null) const Text('Phone: ****** (unverified)'),
                          if (token.isNotEmpty) Text('ID: $token'),
                        ]),
                        trailing: IconButton(
                          tooltip: 'Add contact', icon: const Icon(Icons.person_add_alt_1),
                          onPressed: () async {
                            try {
                              final targetId = p['id']?.toString();
                              if (targetId == null || targetId.isEmpty || targetId == client.auth.currentUser?.id) {
                                throw StateError('The selected account ID is invalid. Search again and select the account.');
                              }
                              // Publish this account's encryption identity before establishing a contact.
                              // A contact must never be reported as ready while local key setup is still pending.
                              await _ensureMessageTransportV2();
                              final added = await BackendRetry.run(() => client.rpc('send_contact_request', params: {'target_user_id': targetId}));
                              final rows = (added as List).cast<Map<String, dynamic>>();
                              if (rows.isEmpty) throw Exception('Account no longer exists.');
                              if (!mounted) return;
                              Navigator.pop(dialogContext);
                              ScaffoldMessenger.of(this.context).showSnackBar(
                                SnackBar(content: Text('Contact request sent to $name. They must accept before messaging is enabled.')),
                              );
                              unawaited(_showContactRequests());
                            } catch (e) { refresh(() => errorText = 'Could not add this person: $e'); }
                          },
                        ),
                      );
                    },
                  ),
              ),
            ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Close'))],
        ),
      ),
    );
    await _disposeDialogControllers([controller]);
  }

  Future<void> _refreshContactRequestCount() async {
    final client = _availableSupabaseClient;
    if (client == null || client.auth.currentUser == null) return;
    try {
      final rows = await BackendRetry.run(() => client.rpc('list_contact_requests'));
      final requests = (rows as List? ?? const []).cast<Map<String, dynamic>>();
      final count = requests.where((row) => row['direction'] == 'incoming').length;
      final total = requests.length;
      final previousTotal = _pendingContactRequestTotal;
      final previousIncoming = _pendingContactRequestCount;
      if (mounted && (count != previousIncoming || total != previousTotal)) {
        setState(() {
          _pendingContactRequestCount = count;
          _pendingContactRequestTotal = total;
        });
      }
      // If an outgoing request disappears, the other account may have accepted
      // it. Refresh the accepted-contact directory so the new chat appears.
      if (total != previousTotal) await _loadDirectoryContacts();
      if (count > previousIncoming && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('You have a new contact request.')));
      }
    } catch (_) {
      // The durable request list remains available; retry on the next poll.
    }
  }

  Future<void> _showContactRequests() async {
    final client = _availableSupabaseClient;
    if (client == null) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, refresh) => AlertDialog(
          title: const Text('Contact requests'),
          content: SizedBox(
            width: 460,
            child: FutureBuilder<dynamic>(
              future: BackendRetry.run(() => client.rpc('list_contact_requests')),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const SizedBox(height: 100, child: Center(child: CircularProgressIndicator()));
                }
                if (snapshot.hasError) {
                  return Column(mainAxisSize: MainAxisSize.min, children: [
                    Text('Could not load contact requests: ${snapshot.error}'),
                    TextButton(onPressed: () => refresh(() {}), child: const Text('Retry')),
                  ]);
                }
                final rows = (snapshot.data as List? ?? const [])
                    .cast<Map<String, dynamic>>();
                if (rows.isEmpty) {
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: 28),
                    child: Text('No pending contact requests.'),
                  );
                }
                return ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 420),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: rows.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final row = rows[index];
                      final name = row['display_name']?.toString() ?? 'Mickey Chatbox user';
                      final peerId = row['peer_id']?.toString() ?? '';
                      final requestId = row['request_id']?.toString() ?? '';
                      final incoming = row['direction'] == 'incoming';
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: CircleAvatar(
                          child: Text(name.isEmpty ? '?' : name.substring(0, 1).toUpperCase()),
                        ),
                        title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(incoming ? 'Wants to connect with you' : 'Waiting for their response'),
                        trailing: incoming
                            ? Wrap(children: [
                                IconButton(
                                  tooltip: 'Decline request',
                                  icon: const Icon(Icons.close),
                                  onPressed: requestId.isEmpty ? null : () async {
                                    try {
                                      await BackendRetry.run(() => client.rpc('respond_contact_request', params: {
                                        'request_id': requestId, 'decision': 'declined',
                                      }));
                                      refresh(() {});
                                    } catch (error) {
                                      if (dialogContext.mounted) ScaffoldMessenger.of(this.context).showSnackBar(SnackBar(content: Text('Could not decline request: $error')));
                                    }
                                  },
                                ),
                                IconButton(
                                  tooltip: 'Accept request',
                                  icon: const Icon(Icons.check_circle_outline),
                                  onPressed: requestId.isEmpty ? null : () async {
                                    try {
                                      await BackendRetry.run(() => client.rpc('respond_contact_request', params: {
                                        'request_id': requestId, 'decision': 'accepted',
                                      }));
                                      if (peerId.isNotEmpty) {
                                        final existing = _chats.where((chat) => chat.peerId == peerId);
                                        if (existing.isEmpty) {
                                          _chats.insert(0, _Chat(name, peerId: peerId));
                                        } else {
                                          existing.first.name = name;
                                        }
                                        _contactIdsByName[name.toLowerCase()] = peerId;
                                        await _saveChats();
                                      }
                                      await _loadDirectoryContacts();
                                      if (dialogContext.mounted) refresh(() {});
                                      if (mounted) setState(() {});
                                    } catch (error) {
                                      if (dialogContext.mounted) ScaffoldMessenger.of(this.context).showSnackBar(SnackBar(content: Text('Could not accept request: $error')));
                                    }
                                  },
                                ),
                              ])
                            : const Text('Pending'),
                      );
                    },
                  ),
                );
              },
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Close')),
            TextButton(onPressed: () => refresh(() {}), child: const Text('Refresh')),
          ],
        ),
      ),
    );
  }

  Future<void> _removeContact(String name) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove contact?'),
        content: Text('Remove $name from your contacts on this device? Existing conversations will remain.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Remove')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final remaining = _contacts.where((item) => item.toLowerCase() != name.toLowerCase()).toList();
      await widget.store.saveContacts(remaining);
      if (!mounted) return;
      setState(() => _contacts
        ..removeWhere((item) => item.toLowerCase() == name.toLowerCase()));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$name removed from contacts.')));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not remove contact: $error')));
    }
  }

  Future<void> _renameContact(String oldName) async {
    final controller = TextEditingController(text: oldName);
    final newName = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Rename contact'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Contact name'),
          onSubmitted: (value) => Navigator.pop(context, value.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    await _disposeDialogControllers([controller]);
    if (newName == null || newName.isEmpty || !mounted || newName == oldName) return;
    if (_contacts.any((item) => item.toLowerCase() == newName.toLowerCase() && item.toLowerCase() != oldName.toLowerCase())) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('A contact with that name already exists.')));
      return;
    }
    final updatedContacts = _contacts.map((item) => item == oldName ? newName : item).toList();
    final previousNames = _chats.map((chat) => chat.name).toList();
    try {
      await widget.store.saveContacts(updatedContacts);
      for (final chat in _chats) {
        if (chat.name == oldName) chat.name = newName;
      }
      await _saveChats();
      if (!mounted) return;
      setState(() {
        _contacts..clear()..addAll(updatedContacts);
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$newName saved.')));
    } catch (error) {
      // Restore in-memory names, then persist through the same serialized queue.
      for (var i = 0; i < _chats.length && i < previousNames.length; i++) {
        _chats[i].name = previousNames[i];
      }
      try { await widget.store.saveContacts(_contacts); } catch (_) {}
      try { await _saveChats(); } catch (_) {}
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not rename contact: $error')));
    }
  }

  Future<void> _deleteChat(_Chat chat) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete conversation?'),
        content: Text('Delete the conversation with ${chat.name} from this device? This cannot be undone unless you have an encrypted backup.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final originalIndex = _chats.indexWhere((item) => identical(item, chat));
    try {
      if (originalIndex >= 0) _chats.removeAt(originalIndex);
      await _saveChats();
      if (!mounted) return;
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Conversation deleted from this device.')));
    } catch (error) {
      if (originalIndex >= 0 && !_chats.any((item) => identical(item, chat))) {
        _chats.insert(originalIndex.clamp(0, _chats.length).toInt(), chat);
      }
      try { await _saveChats(); } catch (_) {}
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not delete conversation: $error')));
    }
  }

  void _openChat(_Chat chat) {
    _activeChatPeerId = chat.peerId;
    if (chat.unreadCount != 0) {
      chat.unreadCount = 0;
      unawaited(_saveChats());
    }
    if (mounted) setState(() {});
    unawaited(Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => _ConversationPage(chat: chat, availableChats: _chats, onChanged: () {
        _chats.remove(chat);
        _chats.insert(0, chat);
        if (mounted) setState(() {});
      }, onPersist: _saveChats, onRestoreIncomingAttachment: (messageId, metadata) => _restoreMissingIncomingAttachment(chat, messageId, metadata), onEnsureMessageTransportV2: _ensureMessageTransportV2, onRetryAttachment: (messageId) => _retryAttachment(chat, messageId), preferredLanguage: _preferredLanguage, autoTranslate: _autoTranslate),
    )).whenComplete(() {
      if (_activeChatPeerId == chat.peerId) _activeChatPeerId = null;
    }));
  }

  Future<void> _retryAttachment(_Chat chat, String messageId) async {
    final matches = chat.pendingAttachments.where((item) => item['_pending_message_id']?.toString() == messageId);
    if (matches.isEmpty || chat.deliveryStatuses[messageId] != 'failed' || !mounted) return;
    chat.deliveryStatuses[messageId] = 'queued';
    await _saveChats();
    if (mounted) setState(() {});
    await _syncOfflineQueues();
  }

  Future<void> _startChat(String name) async {
    final peerId = _contactIdsByName[name.toLowerCase()];
    final matches = _chats.where((item) => peerId != null
        ? item.peerId == peerId
        : item.name.toLowerCase() == name.toLowerCase());
    late final _Chat chat;
    if (matches.isEmpty) {
      chat = _Chat(name, peerId: peerId);
      setState(() => _chats.insert(0, chat));
      await _saveChats();
    } else {
      chat = matches.first;
      if (chat.peerId == null && peerId != null) {
        chat.peerId = peerId;
        await _saveChats();
      }
    }
    _openChat(chat);
  }

  @override
  Widget build(BuildContext context) {
    final contactNames = <String, String>{
      for (final chat in _chats)
        if (chat.peerId != null) chat.peerId!: chat.displayName,
    };
    final pages = [
      _ChatsView(chats: _chats, contacts: _contacts, search: _chatSearch, onSearch: (_) => setState(() {}), onOpen: _openChat, onAdd: _addContact, onDelete: _deleteChat, onChatContact: _startChat, onFindUser: _findAndAddUser),
      CallHistoryView(client: _availableSupabaseClient, userId: _availableSupabaseClient?.auth.currentUser?.id, contactNames: contactNames),
      _ContactsView(contacts: _contacts, search: _search, onAdd: _addContact, onChat: _startChat, onSearch: (_) => setState(() {}), onRemove: _removeContact, onRename: _renameContact),
      _PrivacyView(onClear: _clearLocalData, onExport: _exportEncryptedBackup, onImport: _importEncryptedBackup, onDeleteAccount: _deleteAccount),
      _ProfileView(onScanResult: (token) => _addContact(initialQuery: token)),
      SettingsView(themeMode: widget.themeMode, onThemeModeChanged: widget.onThemeModeChanged),
      const PermissionsView(),
    ];
    return Scaffold(
      appBar: AppBar(
        title: Text(_tab == 1 ? 'Calls' : 'Mickey Chatbox', style: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: -0.4)),
        actions: [
          IconButton(tooltip: 'Group chats', onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const GroupChatsPage())), icon: const Icon(Icons.groups_outlined)),
        ],
      ),
      drawer: Drawer(
        child: SafeArea(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              FutureBuilder<dynamic>(
                future: _availableSupabaseClient?.rpc('get_my_profile') ?? Future.value(const []),
                builder: (context, snapshot) {
                  final rows = (snapshot.data as List?) ?? const [];
                  final data = rows.isEmpty ? <String, dynamic>{} : rows.first as Map<String, dynamic>;
                  final user = _availableSupabaseClient?.auth.currentUser;
                  final name = data['display_name'] as String? ?? user?.userMetadata?['display_name'] as String? ?? 'Your profile';
                  final token = data['public_token'] as String?;
                  return InkWell(
                    onTap: () { Navigator.pop(context); setState(() => _tab = 4); },
                    borderRadius: BorderRadius.circular(18),
                    child: Container(
                      margin: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
                      ),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          CircleAvatar(backgroundColor: Colors.white, foregroundColor: Theme.of(context).colorScheme.primary, child: const Icon(Icons.person_outline)),
                          const SizedBox(width: 11),
                          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                            Text(user?.email ?? 'Your account', maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
                          ])),
                          const Icon(Icons.chevron_right_rounded),
                        ]),
                        const SizedBox(height: 15),
                        Text('YOUR USER ID', style: TextStyle(fontSize: 10, letterSpacing: 1.1, fontWeight: FontWeight.w800, color: Theme.of(context).colorScheme.onSurfaceVariant)),
                        const SizedBox(height: 5),
                        Row(children: [
                          Expanded(child: SelectableText(snapshot.connectionState == ConnectionState.waiting ? 'Loading…' : (token ?? 'Not assigned yet'), style: TextStyle(fontSize: 14, letterSpacing: 1.4, fontWeight: FontWeight.w800, color: Theme.of(context).colorScheme.primary))),
                          IconButton(
                            tooltip: 'Copy user ID',
                            visualDensity: VisualDensity.compact,
                            onPressed: token == null ? null : () async {
                              await Clipboard.setData(ClipboardData(text: token));
                              if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('User ID copied.')));
                            },
                            icon: const Icon(Icons.copy_rounded, size: 19),
                          ),
                        ]),
                      ]),
                    ),
                  );
                },
              ),
              ListTile(leading: const Icon(Icons.people_outline), title: const Text('Contacts'), selected: _tab == 2, onTap: () { Navigator.pop(context); setState(() => _tab = 2); }),
              ListTile(
                leading: const Icon(Icons.person_add_alt_1_outlined),
                title: const Text('Contact requests'),
                subtitle: Text(_pendingContactRequestCount == 0 ? 'Accept or decline connection requests' : '$_pendingContactRequestCount waiting for your response'),
                onTap: () { Navigator.pop(context); _showContactRequests(); },
              ),
              ListTile(
                leading: const Icon(Icons.admin_panel_settings_outlined),
                title: const Text('Permissions'),
                subtitle: const Text('Camera, photos, microphone and notifications'),
                selected: _tab == 6,
                onTap: () { Navigator.pop(context); setState(() => _tab = 6); },
              ),
              ListTile(leading: const Icon(Icons.person_outline), title: const Text('Profile'), selected: _tab == 4, onTap: () { Navigator.pop(context); setState(() => _tab = 4); }),
              ListTile(leading: const Icon(Icons.shield_outlined), title: const Text('Privacy'), selected: _tab == 3, onTap: () { Navigator.pop(context); setState(() => _tab = 3); }),
              ExpansionTile(
                leading: const Icon(Icons.translate_rounded),
                title: const Text('Translate messages'),
                subtitle: const Text('Language and automatic translation'),
                initiallyExpanded: false,
                childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                children: [
                  const Padding(
                    padding: EdgeInsets.only(bottom: 6),
                    child: Align(alignment: Alignment.centerLeft, child: Text('Translate into')),
                  ),
                  DropdownButtonFormField<String>(
                    value: supportedChatLanguages.containsKey(_preferredLanguage) ? _preferredLanguage : 'en',
                    isExpanded: true,
                    menuMaxHeight: 360,
                    decoration: const InputDecoration(
                      hintText: 'Choose a language',
                      prefixIcon: Icon(Icons.language_rounded),
                      contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                      border: OutlineInputBorder(),
                    ),
                    items: supportedChatLanguages.entries
                        .map((entry) => DropdownMenuItem(value: entry.key, child: Text(entry.value, overflow: TextOverflow.ellipsis)))
                        .toList(),
                    onChanged: (value) {
                      if (value != null) _setPreferredLanguage(value);
                    },
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Auto-translate incoming messages'),
                    subtitle: const Text('Keep the original available in each chat'),
                    value: _autoTranslate,
                    onChanged: _setAutoTranslate,
                  ),
                ],
              ),
              ListTile(
                leading: const Icon(Icons.palette_outlined),
                title: const Text('Appearance'),
                subtitle: Text(widget.themeMode == ThemeMode.system ? 'System default' : widget.themeMode == ThemeMode.light ? 'Light mode' : 'Dark mode'),
                onTap: () { Navigator.pop(context); setState(() => _tab = 5); },
              ),
              ListTile(
                leading: const Icon(Icons.description_outlined),
                title: const Text('Terms and Conditions'),
                subtitle: const Text('Read the current terms at any time'),
                onTap: () {
                  Navigator.pop(context);
                  Navigator.of(this.context).push(MaterialPageRoute<void>(builder: (_) => const TermsAndConditionsPage()));
                },
              ),
              ListTile(leading: const Icon(Icons.settings_outlined), title: const Text('Settings'), selected: _tab == 5, onTap: () { Navigator.pop(context); setState(() => _tab = 5); }),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.support_agent_rounded),
                title: const Text('Support'),
                subtitle: const Text('Contact mickeychatbox@gmail.com'),
                onTap: () { Navigator.pop(context); _showSupport(); },
              ),
              const Divider(),
              ListTile(leading: const Icon(Icons.person_search), title: const Text('Find and add user by ID'), onTap: () { Navigator.pop(context); _findAndAddUser(); }),
              if (_availableSupabaseClient != null)
                ListTile(leading: const Icon(Icons.logout), title: const Text('Sign out'), onTap: () async { Navigator.pop(context); await PushNotificationService.instance.unregisterForSignOut(); await AttachmentPreviewCache.instance.clear(); await _availableSupabaseClient?.auth.signOut(); }),
            ],
          ),
        ),
      ),
      body: SafeArea(child: pages[_tab]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab > 3 ? 0 : _tab,
        onDestinationSelected: (index) => setState(() => _tab = index),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.chat_bubble_outline), selectedIcon: Icon(Icons.chat_bubble), label: 'Chats'),
          NavigationDestination(icon: Icon(Icons.call_outlined), selectedIcon: Icon(Icons.call), label: 'Calls'),
          NavigationDestination(icon: Icon(Icons.people_outline), selectedIcon: Icon(Icons.people), label: 'Contacts'),
          NavigationDestination(icon: Icon(Icons.shield_outlined), selectedIcon: Icon(Icons.shield), label: 'Privacy'),
        ],
      ),
    );
  }
}

class _AttachmentMediaPreview extends StatefulWidget {
  const _AttachmentMediaPreview({required this.attachment, required this.onOpen, required this.onDownload, required this.onForward});
  final Map<String, dynamic> attachment;
  final VoidCallback onOpen;
  final VoidCallback onDownload;
  final VoidCallback onForward;

  @override
  State<_AttachmentMediaPreview> createState() => _AttachmentMediaPreviewState();
}

class _AttachmentMediaPreviewState extends State<_AttachmentMediaPreview> {
  File? _temporaryFile;
  Uint8List? _browserBytes;
  VideoPlayerController? _video;
  bool _loading = true;
  String? _error;
  int _prepareGeneration = 0;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  @override
  void didUpdateWidget(covariant _AttachmentMediaPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (jsonEncode(oldWidget.attachment) == jsonEncode(widget.attachment)) return;
    _prepareGeneration++;
    final oldVideo = _video;
    _video = null;
    if (oldVideo != null) unawaited(oldVideo.dispose());
    _temporaryFile = null;
    _browserBytes = null;
    _error = null;
    _loading = true;
    _prepare();
  }

  Future<void> _prepare() async {
    final generation = ++_prepareGeneration;
    VideoPlayerController? preparedVideo;
    try {
      final isVideo = (widget.attachment['kind'] as String? ?? '') == 'video';
      if (kIsWeb) {
        final userId = Supabase.instance.client.auth.currentUser?.id;
        final id = widget.attachment['web_id'] as String? ?? widget.attachment['id'] as String?;
        if (userId == null || id == null || id.isEmpty) {
          throw StateError('This browser attachment is unavailable.');
        }
        final bytes = await (await WebAttachmentVault.open(userId: userId)).readBytes(id);
        _browserBytes = bytes;
        if (isVideo) {
          final name = (widget.attachment['name'] as String? ?? '').toLowerCase();
          final mime = name.endsWith('.webm') ? 'video/webm' : name.endsWith('.mov') ? 'video/quicktime' : 'video/mp4';
          final controller = VideoPlayerController.networkUrl(Uri.dataFromBytes(bytes, mimeType: mime));
          _video = controller;
          await controller.initialize();
          await controller.setLooping(false);
        }
      } else {
        final file = await AttachmentPreviewCache.instance.resolve(widget.attachment);
        if (generation != _prepareGeneration || !mounted) return;
        _temporaryFile = file;
        if (isVideo) {
          final controller = VideoPlayerController.file(file);
          preparedVideo = controller;
          _video = controller;
          await controller.initialize();
          await controller.setLooping(false);
        }
      }
      if (generation != _prepareGeneration || !mounted) {
        await preparedVideo?.dispose();
        return;
      }
      if (mounted) setState(() => _loading = false);
    } catch (error) {
      if (generation != _prepareGeneration) {
        await preparedVideo?.dispose();
        return;
      }
      if (mounted) setState(() { _loading = false; _error = 'Preview unavailable'; });
    }
  }

  @override
  void dispose() {
    _prepareGeneration++;
    _video?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isVideo = (widget.attachment['kind'] as String? ?? '') == 'video';
    final name = widget.attachment['name'] as String? ?? (isVideo ? 'Video' : 'Photo');
    final actionStyle = IconButton.styleFrom(backgroundColor: Colors.transparent, foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant);
    final actions = Column(mainAxisSize: MainAxisSize.min, children: [
      IconButton(tooltip: 'Share attachment', style: actionStyle, constraints: const BoxConstraints.tightFor(width: 40, height: 40), padding: EdgeInsets.zero, onPressed: widget.onOpen, icon: const Icon(Icons.share_outlined)),
      IconButton(tooltip: 'Download attachment', style: actionStyle, constraints: const BoxConstraints.tightFor(width: 40, height: 40), padding: EdgeInsets.zero, onPressed: widget.onDownload, icon: const Icon(Icons.download_outlined)),
      IconButton(tooltip: 'Forward attachment', style: actionStyle, constraints: const BoxConstraints.tightFor(width: 40, height: 40), padding: EdgeInsets.zero, onPressed: widget.onForward, icon: const Icon(Icons.forward_to_inbox_outlined)),
    ]);
    if (_loading) {
      return Row(mainAxisSize: MainAxisSize.min, children: [
        actions,
        const SizedBox(width: 8),
        Flexible(child: ListTile(
          leading: Icon(isVideo ? Icons.videocam_outlined : Icons.image_outlined),
          title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: const Text('Preparing preview…'),
          trailing: const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
          onTap: widget.onOpen,
        )),
      ]);
    }
    final hasPreview = kIsWeb ? _browserBytes != null : _temporaryFile != null;
    if (_error != null || !hasPreview) {
      return Row(mainAxisSize: MainAxisSize.min, children: [
        actions,
        const SizedBox(width: 8),
        Flexible(child: ListTile(
          leading: Icon(isVideo ? Icons.videocam_outlined : Icons.image_outlined),
          title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(_error ?? 'Preview unavailable'),
          onTap: widget.onOpen,
        )),
      ]);
    }
    if (!isVideo) {
      return Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.center, children: [
        actions,
        const SizedBox(width: 8),
        Flexible(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: GestureDetector(
            onTap: widget.onOpen,
            child: kIsWeb
                ? Image.memory(_browserBytes!, width: 220, height: 220, fit: BoxFit.contain, errorBuilder: (_, __, ___) => const SizedBox(width: 220, height: 140, child: Center(child: Icon(Icons.broken_image_outlined, size: 40))))
                : Image.file(_temporaryFile!, width: 220, height: 220, fit: BoxFit.contain, errorBuilder: (_, __, ___) => const SizedBox(width: 220, height: 140, child: Center(child: Icon(Icons.broken_image_outlined, size: 40)))),
          ),
        ),
        const SizedBox(height: 5),
        SizedBox(width: 220, child: Text(widget.attachment['name'] as String? ?? 'Photo', maxLines: 1, overflow: TextOverflow.ellipsis)),
        ])),
      ]);
    }
    final controller = _video!;
    return Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.center, children: [
      actions,
      const SizedBox(width: 8),
      Flexible(child: Column(mainAxisSize: MainAxisSize.min, children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: SizedBox(
            width: 220,
            child: AspectRatio(
              aspectRatio: controller.value.aspectRatio > 0 ? controller.value.aspectRatio : 16 / 9,
              child: Stack(alignment: Alignment.center, children: [
                VideoPlayer(controller),
                IconButton.filledTonal(
                  iconSize: 38,
                  onPressed: () async {
                    if (controller.value.isPlaying) { await controller.pause(); }
                    else { await controller.play(); }
                    if (mounted) setState(() {});
                  },
                  icon: Icon(controller.value.isPlaying ? Icons.pause_circle_filled : Icons.play_circle_fill),
                ),
              ]),
            ),
          ),
        ),
        const SizedBox(height: 5),
        SizedBox(width: 220, child: Text(widget.attachment['name'] as String? ?? 'Video', maxLines: 1, overflow: TextOverflow.ellipsis)),
      ])),
    ]);
  }
}

class _ContactQrScannerPage extends StatelessWidget {
  const _ContactQrScannerPage();
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Scan contact QR')),
    body: Stack(fit: StackFit.expand, children: [
      MobileScanner(onDetect: (capture) {
        for (final barcode in capture.barcodes) {
          final value = barcode.rawValue?.trim() ?? '';
          if (value.isNotEmpty) { Navigator.of(context).pop(value); break; }
        }
      }),
      IgnorePointer(child: Center(child: Container(width: 220, height: 260, decoration: BoxDecoration(border: Border.all(color: Colors.white, width: 3), borderRadius: BorderRadius.circular(20))))),
      Positioned(left: 24, right: 24, bottom: 36, child: Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.72), borderRadius: BorderRadius.circular(12)), child: const Text('Place the other person’s Mickey Chatbox QR code inside the frame.', textAlign: TextAlign.center, style: TextStyle(color: Colors.white)))),
    ]),
  );
}

class _ProfileView extends StatefulWidget {
  const _ProfileView({required this.onScanResult});
  final Future<void> Function(String token) onScanResult;
  @override
  State<_ProfileView> createState() => _ProfileViewState();
}

class _ProfileViewState extends State<_ProfileView> {
  final _name = TextEditingController();
  final _username = TextEditingController();
  final _phone = TextEditingController();
  final _bio = TextEditingController();
  final _city = TextEditingController();
  final _country = TextEditingController();
  final _website = TextEditingController();
  bool _loading = true, _saving = false, _loaded = false;
  String? _avatarUrl, _token;

  @override
  void dispose() {
    _name.dispose(); _username.dispose(); _phone.dispose(); _bio.dispose();
    _city.dispose(); _country.dispose(); _website.dispose(); super.dispose();
  }

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final rows = await _availableSupabaseClient!.rpc('get_my_profile');
      final data = rows.isEmpty ? <String, dynamic>{} : Map<String, dynamic>.from(rows.first as Map);
      _name.text = data['display_name'] as String? ?? '';
      _username.text = data['username'] as String? ?? '';
      _phone.text = data['phone_number'] as String? ?? '';
      _bio.text = data['bio'] as String? ?? '';
      _city.text = data['city'] as String? ?? '';
      _country.text = data['country'] as String? ?? '';
      _website.text = data['website'] as String? ?? '';
      _avatarUrl = data['avatar_url'] as String?;
      _token = data['public_token'] as String?;
    } catch (_) { _loaded = false; }
    finally { if (mounted) setState(() => _loading = false); }
  }

  Future<void> _showPhotoPreview() async {
    final url = _avatarUrl;
    if (url == null || url.isEmpty) {
      await _pickPhoto();
      return;
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog(
        insetPadding: const EdgeInsets.all(18),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          children: [
            InteractiveViewer(
              minScale: 0.8,
              maxScale: 4,
              child: Image.network(
                url,
                fit: BoxFit.contain,
                width: double.infinity,
                errorBuilder: (_, __, ___) => const SizedBox(
                  height: 280,
                  child: Center(child: Text('Could not load this profile photo.')),
                ),
              ),
            ),
            Positioned(
              top: 8,
              right: 8,
              child: IconButton.filledTonal(
                tooltip: 'Close photo',
                onPressed: () => Navigator.pop(dialogContext),
                icon: const Icon(Icons.close),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickPhoto() async {
    final sharePublicly = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Profile photo visibility'),
        content: const Text(
          'Profile photos are stored in a public-read image store. Anyone with the photo URL can view the image. Continue only if you are comfortable sharing this photo publicly.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Not now'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    if (sharePublicly != true || !mounted) return;
    if (!kIsWeb) {
      var permission = await Permission.photos.status;
      if (!permission.isGranted && !permission.isLimited) {
        permission = await Permission.photos.request();
      }
      if (!permission.isGranted && !permission.isLimited) {
        if (!mounted) return;
        final openSettings = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Photo permission needed'),
            content: const Text('Allow Chatter to access your photo library to choose a profile picture. You can keep using the rest of Chatter without this permission.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Open settings')),
            ],
          ),
        );
        if (openSettings == true) await openAppSettings();
        return;
      }
    }
    final client = _availableSupabaseClient;
    final uid = client?.auth.currentUser?.id;
    if (client == null || uid == null) return;
    try {
      final picked = await FilePicker.pickFile(type: FileType.image);
      if (picked == null) return;
      final file = picked;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty || bytes.length > 5 * 1024 * 1024) throw Exception('Choose an image smaller than 5 MB.');
      final ext = (file.extension ?? 'jpg').toLowerCase();
      final mime = ext == 'png' ? 'image/png' : (ext == 'webp' ? 'image/webp' : 'image/jpeg');
      final path = '$uid/avatar-${DateTime.now().millisecondsSinceEpoch}.$ext';
      await client.storage.from('profile-photos').uploadBinary(path, bytes, fileOptions: FileOptions(contentType: mime, upsert: true));
      if (mounted) setState(() => _avatarUrl = client.storage.from('profile-photos').getPublicUrl(path));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not upload photo: $e')));
    }
  }

  Future<void> _scanContactQr() async {
    final scanned = await Navigator.of(context).push<String>(MaterialPageRoute<String>(builder: (_) => const _ContactQrScannerPage()));
    if (!mounted || scanned == null || scanned.trim().isEmpty) return;
    await widget.onScanResult(scanned.trim());
  }

  Future<void> _showContactQr() async {
    final token = _token?.trim() ?? '';
    if (token.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Your contact ID is not available yet. Reload your profile and try again.')));
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Share your contact QR'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            QrImageView(data: token, version: QrVersions.auto, size: 220, backgroundColor: Colors.white),
            const SizedBox(height: 12),
            const Text('Others can scan this code or enter the ID in Find and add user.'),
            const SizedBox(height: 8),
            SelectableText(token, textAlign: TextAlign.center),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Close')),
          FilledButton.icon(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: token));
              Navigator.pop(dialogContext);
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Contact ID copied.')));
            },
            icon: const Icon(Icons.copy),
            label: const Text('Copy ID'),
          ),
        ],
      ),
    );
  }

  Future<void> _changePassword() async {
    final client = _availableSupabaseClient;
    final email = client?.auth.currentUser?.email;
    if (client == null || email == null || email.isEmpty) return;
    final current = TextEditingController();
    final next = TextEditingController();
    final confirm = TextEditingController();
    var obscureCurrent = true;
    var obscureNext = true;
    var obscureConfirm = true;
    final values = await showDialog<List<String>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(builder: (context, setDialogState) => AlertDialog(
        title: const Text('Change password'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: current,
              obscureText: obscureCurrent,
              decoration: InputDecoration(
                labelText: 'Current password',
                suffixIcon: IconButton(onPressed: () => setDialogState(() => obscureCurrent = !obscureCurrent), icon: Icon(obscureCurrent ? Icons.visibility_outlined : Icons.visibility_off_outlined)),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: next,
              obscureText: obscureNext,
              decoration: InputDecoration(
                labelText: 'New password',
                suffixIcon: IconButton(onPressed: () => setDialogState(() => obscureNext = !obscureNext), icon: Icon(obscureNext ? Icons.visibility_outlined : Icons.visibility_off_outlined)),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: confirm,
              obscureText: obscureConfirm,
              decoration: InputDecoration(
                labelText: 'Confirm new password',
                suffixIcon: IconButton(onPressed: () => setDialogState(() => obscureConfirm = !obscureConfirm), icon: Icon(obscureConfirm ? Icons.visibility_outlined : Icons.visibility_off_outlined)),
              ),
            ),
            const SizedBox(height: 8),
            const Text('Use 8+ characters with uppercase, lowercase, a number and a symbol.', style: TextStyle(fontSize: 12)),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(onPressed: () {
            final p = next.text;
            final strong = p.length >= 8 &&
                RegExp(r'[a-z]').hasMatch(p) &&
                RegExp(r'[A-Z]').hasMatch(p) &&
                RegExp(r'[0-9]').hasMatch(p) &&
                RegExp(r'[^A-Za-z0-9]').hasMatch(p);
            if (current.text.isEmpty || !strong || p != confirm.text) return;
            Navigator.pop(dialogContext, [current.text, p]);
          }, child: const Text('Update password')),
        ],
      )),
    );
    await _disposeDialogControllers([current, next, confirm]);
    if (values == null || !mounted) return;
    try {
      await client.auth.signInWithPassword(email: email, password: values[0]);
      await client.auth.updateUser(UserAttributes(password: values[1]));
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Password changed successfully.')));
    } on AuthException catch (e) {
      if (!mounted) return;
      final message = e.message.toLowerCase().contains('invalid login credentials')
          ? 'Current password is incorrect.'
          : 'Could not change password. Please try again.';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not change password. Check your connection and try again.')));
    }
  }

  Future<void> _save() async {
    final client = _availableSupabaseClient;
    if (client == null || _saving) return;
    setState(() => _saving = true);
    try {
      await client.rpc('save_my_profile', params: {
        'p_display_name': _name.text.trim(), 'p_username': _username.text.trim(),
        'p_phone_number': _phone.text.trim().isEmpty ? null : _phone.text.trim(),
        'p_avatar_url': _avatarUrl, 'p_bio': _bio.text.trim(),
        'p_city': _city.text.trim(), 'p_country': _country.text.trim(), 'p_website': _website.text.trim(),
      });
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Profile saved.')));
    } on PostgrestException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save profile: $e')));
    } finally { if (mounted) setState(() => _saving = false); }
  }

  Widget _field(String label, TextEditingController controller, {int maxLines = 1, String? hint}) =>
    TextField(controller: controller, maxLines: maxLines, decoration: InputDecoration(labelText: label, hintText: hint));

  @override
  Widget build(BuildContext context) {
    final client = _availableSupabaseClient;
    if (client == null) return const Center(child: Text('Sign in to view your account profile.'));
    if (_loading) { _load(); return const Center(child: CircularProgressIndicator()); }
    final email = client.auth.currentUser?.email ?? '';
    return ListView(padding: const EdgeInsets.all(22), children: [
      const SizedBox(height: 8),
      Center(child: Stack(
        clipBehavior: Clip.none,
        children: [
          InkWell(
            onTap: _showPhotoPreview,
            borderRadius: BorderRadius.circular(60),
            child: CircleAvatar(
              radius: 54,
              backgroundImage: _avatarUrl == null ? null : NetworkImage(_avatarUrl!),
              child: _avatarUrl == null ? const Icon(Icons.person, size: 54) : null,
            ),
          ),
          Positioned(
            right: -2,
            bottom: -2,
            child: Material(
              color: Theme.of(context).colorScheme.primary,
              shape: const CircleBorder(),
              child: IconButton(
                tooltip: 'Change profile photo',
                onPressed: _pickPhoto,
                color: Colors.white,
                icon: const Icon(Icons.camera_alt),
              ),
            ),
          ),
        ],
      )),
      const SizedBox(height: 8),
      const Center(child: Text('Tap photo to view · camera button to change')),
      const Padding(
        padding: EdgeInsets.symmetric(horizontal: 12),
        child: Text(
          'Profile photos are publicly viewable by anyone with the image link.',
          textAlign: TextAlign.center,
        ),
      ),
      const SizedBox(height: 20),
      Text('PERSONAL DETAILS', style: Theme.of(context).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 1.1, color: Theme.of(context).colorScheme.primary)),
      const SizedBox(height: 10),
      _field('Display name', _name),
      const SizedBox(height: 12),
      _field('Username', _username, hint: '3–24 letters, numbers or underscores'),
      const SizedBox(height: 12),
      OutlinedButton.icon(onPressed: _showContactQr, icon: const Icon(Icons.qr_code_2), label: const Text('Share contact QR')),
      const SizedBox(height: 8),
      OutlinedButton.icon(onPressed: _scanContactQr, icon: const Icon(Icons.qr_code_scanner), label: const Text('Scan someone’s QR')),
      const SizedBox(height: 12),
      TextField(
        controller: _phone,
        keyboardType: TextInputType.phone,
        textInputAction: TextInputAction.next,
        autofillHints: const [AutofillHints.telephoneNumber],
        decoration: const InputDecoration(
          labelText: 'Phone number',
          hintText: '+82 10 1234 5678',
          helperText: 'Optional. Saved to your account for contact lookup; never displayed publicly or treated as verified.',
          prefixIcon: Icon(Icons.phone_outlined),
        ),
      ),
      const SizedBox(height: 20),
      Text('ABOUT YOU', style: Theme.of(context).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 1.1, color: Theme.of(context).colorScheme.primary)),
      const SizedBox(height: 10),
      _field('Bio', _bio, maxLines: 3, hint: 'A short introduction'),
      const SizedBox(height: 12),
      _field('City', _city),
      const SizedBox(height: 12),
      _field('Country', _country),
      const SizedBox(height: 12),
      _field('Website', _website, hint: 'https://…'),
      const SizedBox(height: 20),
      Text('ACCOUNT', style: Theme.of(context).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 1.1, color: Theme.of(context).colorScheme.primary)),
      const SizedBox(height: 10),
      InputDecorator(decoration: const InputDecoration(labelText: 'Account email'), child: Text(email.isEmpty ? 'Not available' : email)),
      const SizedBox(height: 8),
      OutlinedButton.icon(onPressed: _changePassword, icon: const Icon(Icons.lock_reset_outlined), label: const Text('Change password')),
      const SizedBox(height: 12),
      if (_token != null) ListTile(
        contentPadding: EdgeInsets.zero, title: const Text('Your Chatter ID'), subtitle: Text(_token!),
        trailing: IconButton(icon: const Icon(Icons.copy), onPressed: () {
          Clipboard.setData(ClipboardData(text: _token!));
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Chatter ID copied.')));
        }),
      ),
      FilledButton.icon(onPressed: _saving ? null : _save,
        icon: _saving ? const SizedBox(width:18,height:18,child:CircularProgressIndicator(strokeWidth:2)) : const Icon(Icons.save),
        label: Text(_saving ? 'Saving…' : 'Save profile')),
    ]);
  }
}

class _ChatsView extends StatelessWidget {
  const _ChatsView({
    required this.chats,
    required this.contacts,
    required this.search,
    required this.onSearch,
    required this.onOpen,
    required this.onAdd,
    required this.onDelete,
    required this.onChatContact,
    required this.onFindUser,
  });

  final List<_Chat> chats;
  final List<String> contacts;
  final TextEditingController search;
  final ValueChanged<String> onSearch;
  final ValueChanged<_Chat> onOpen;
  final VoidCallback onAdd;
  final ValueChanged<_Chat> onDelete;
  final ValueChanged<String> onChatContact;
  final VoidCallback onFindUser;

  @override
  Widget build(BuildContext context) {
    final query = search.text.trim().toLowerCase();
    final visible = chats.where((chat) =>
      chat.name.toLowerCase().contains(query) ||
      chat.displayName.toLowerCase().contains(query) ||
      chat.preview.toLowerCase().contains(query) ||
      chat.messages.any((message) => message.toLowerCase().contains(query))
    ).toList();

    final matchingContacts = contacts.where((name) =>
      name.toLowerCase().contains(query) &&
      !chats.any((chat) => chat.name.toLowerCase() == name.toLowerCase())
    ).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const ValueKey('chat-search-top'),
                controller: search,
                onChanged: onSearch,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  hintText: 'Search chats, contacts and messages',
                  suffixIcon: query.isEmpty ? null : IconButton(
                    tooltip: 'Clear search',
                    onPressed: () { search.clear(); onSearch(''); },
                    icon: const Icon(Icons.close),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.tonalIcon(
                  onPressed: onAdd,
                  icon: const Icon(Icons.add_comment_outlined),
                  label: const Text('New chat'),
                ),
              ),
            ],
          ),
        ),
        if (query.isEmpty) SizedBox(
          height: 104,
          child: contacts.isEmpty
              ? Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    child: TextButton.icon(
                      onPressed: onFindUser,
                      icon: const Icon(Icons.person_add_alt_1),
                      label: const Text('Find friends'),
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
                  scrollDirection: Axis.horizontal,
                  itemCount: contacts.length + 1,
                  separatorBuilder: (_, __) => const SizedBox(width: 14),
                  itemBuilder: (context, index) {
                    if (index == contacts.length) {
                      return InkWell(
                        onTap: onFindUser,
                        child: const SizedBox(
                          width: 62,
                          child: Column(children: [
                            CircleAvatar(radius: 25, child: Icon(Icons.add)),
                            SizedBox(height: 5),
                            Text('Add', style: TextStyle(fontSize: 12)),
                          ]),
                        ),
                      );
                    }
                    final name = contacts[index];
                    return InkWell(
                      onTap: () => onChatContact(name),
                      child: SizedBox(                        width: 62,
                        child: Column(children: [
                          CircleAvatar(radius: 25, child: Text(name.characters.first.toUpperCase())),
                          const SizedBox(height: 5),
                          Text(name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                        ]),
                      ),
                    );
                  },
                ),
        ),
        const Divider(height: 1),
        Expanded(
          child: query.isNotEmpty
              ? (visible.isEmpty && matchingContacts.isEmpty
                  ? const _EmptyState(icon: Icons.search_off_rounded, title: 'No matches found', message: 'Try another contact name or a word from a conversation.')
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                      children: [
                        if (visible.isNotEmpty) ...[
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 8),
                            child: Text('CONVERSATIONS', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 1.1)),
                          ),
                          for (final chat in visible)
                            ListTile(
                              contentPadding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
                              leading: CircleAvatar(child: Text(chat.displayName.characters.first.toUpperCase())),
                              title: Text(chat.displayName, maxLines: 2, softWrap: true, overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontWeight: chat.unreadCount > 0 ? FontWeight.w900 : FontWeight.w700)),
                              subtitle: Text(chat.preview, maxLines: 2, overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontWeight: chat.unreadCount > 0 ? FontWeight.w800 : FontWeight.normal)),
                              trailing: chat.unreadCount > 0
                                  ? Container(
                                      constraints: const BoxConstraints(minWidth: 22, minHeight: 22),
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                                      decoration: BoxDecoration(color: Theme.of(context).colorScheme.primary, borderRadius: BorderRadius.circular(20)),
                                      alignment: Alignment.center,
                                      child: Text(chat.unreadCount > 99 ? '99+' : '${chat.unreadCount}',
                                        style: TextStyle(color: Theme.of(context).colorScheme.onPrimary, fontSize: 11, fontWeight: FontWeight.w800)),
                                    )
                                  : null,
                              onTap: () => onOpen(chat),
                            ),
                        ],
                        if (matchingContacts.isNotEmpty) ...[
                          const Padding(
                            padding: EdgeInsets.only(top: 12, bottom: 8),
                            child: Text('CONTACTS', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 1.1)),
                          ),
                          for (final name in matchingContacts)
                            ListTile(
                              contentPadding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
                              leading: CircleAvatar(child: Text(name.characters.first.toUpperCase())),
                              title: Text(name, maxLines: 2, softWrap: true, overflow: TextOverflow.ellipsis),
                              subtitle: const Text('Start a conversation', maxLines: 1, overflow: TextOverflow.ellipsis),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () => onChatContact(name),
                            ),
                        ],
                      ],
                    ))
              : chats.isEmpty
                  ? _EmptyState(
                      icon: Icons.forum_rounded,
                      title: 'Your space to talk.',
                      message: 'Start a conversation by finding or adding someone. Your chats will appear here.',
                      action: FilledButton.icon(onPressed: onFindUser, icon: const Icon(Icons.person_search), label: const Text('Find a friend')),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                      itemCount: visible.length,
                      separatorBuilder: (_, __) => const Divider(height: 1, indent: 76),
                      itemBuilder: (context, index) {
                        final chat = visible[index];
                        return ListTile(
                          contentPadding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
                          leading: CircleAvatar(radius: 26, child: Text(chat.displayName.characters.first.toUpperCase())),
                          title: Text(chat.displayName, style: TextStyle(fontWeight: chat.unreadCount > 0 ? FontWeight.w900 : FontWeight.w700)),
                          subtitle: Text(chat.preview, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontWeight: chat.unreadCount > 0 ? FontWeight.w800 : FontWeight.normal)),
                          onTap: () => onOpen(chat),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (chat.unreadCount > 0)
                                Container(
                                  constraints: const BoxConstraints(minWidth: 22, minHeight: 22),
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                                  decoration: BoxDecoration(color: Theme.of(context).colorScheme.primary, borderRadius: BorderRadius.circular(20)),
                                  alignment: Alignment.center,
                                  child: Text(chat.unreadCount > 99 ? '99+' : '${chat.unreadCount}',
                                    style: TextStyle(color: Theme.of(context).colorScheme.onPrimary, fontSize: 11, fontWeight: FontWeight.w800)),
                                ),
                              PopupMenuButton<String>(
                                tooltip: 'Conversation options',
                                onSelected: (value) { if (value == 'delete') onDelete(chat); },
                                itemBuilder: (context) => const [
                                  PopupMenuItem<String>(value: 'delete', child: Text('Delete conversation')),
                                ],
                              ),
                            ],
                          ),
                        );
                      },
                    ),
        ),

      ],
    );
  }
}

class _ContactsView extends StatelessWidget {
  const _ContactsView({required this.contacts, required this.search, required this.onAdd, required this.onChat, required this.onSearch, required this.onRemove, required this.onRename});
  final List<String> contacts;
  final TextEditingController search;
  final VoidCallback onAdd;
  final ValueChanged<String> onChat;
  final ValueChanged<String> onSearch;
  final ValueChanged<String> onRemove;
  final ValueChanged<String> onRename;

  @override
  Widget build(BuildContext context) {
    final visible = contacts.where((name) => name.toLowerCase().contains(search.text.toLowerCase())).toList();
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: TextField(
          controller: search,
          onChanged: onSearch,
          decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search contacts'),
        ),
      ),
      Expanded(
        child: visible.isEmpty
            ? _EmptyState(
                icon: Icons.people_alt_outlined,
                title: 'Your people, your choice.',
                message: "Add a contact to start a conversation. Contacts are stored encrypted in this device's app-private storage.",
                action: FilledButton.icon(onPressed: onAdd, icon: const Icon(Icons.person_add_alt_1), label: const Text('Add contact')),
              )
            : ListView.builder(
                itemCount: visible.length,
                itemBuilder: (context, index) => ListTile(
                  leading: CircleAvatar(child: Text(visible[index].characters.first.toUpperCase())),
                  title: Text(visible[index]),
                  trailing: PopupMenuButton<String>(
                    tooltip: 'Contact options',
                    onSelected: (value) {
                      if (value == 'remove') onRemove(visible[index]);
                      if (value == 'rename') onRename(visible[index]);
                    },
                    itemBuilder: (context) => const [
                      PopupMenuItem<String>(value: 'rename', child: Text('Rename contact')),
                      PopupMenuItem<String>(
                        value: 'remove',
                        child: Text('Remove contact'),
                      ),
                    ],
                  ),
                  onTap: () => onChat(visible[index]),
                ),
              ),
      ),
    ]);
  }
}

class _PrivacyView extends StatelessWidget {
  const _PrivacyView({required this.onClear, required this.onExport, required this.onImport, required this.onDeleteAccount});

  final VoidCallback onClear;
  final VoidCallback onExport;
  final VoidCallback onImport;
  final VoidCallback onDeleteAccount;

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(20),
    children: [
      const Icon(Icons.shield_moon_outlined, size: 54),
      const SizedBox(height: 16),
      Text('Privacy comes first', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
      const SizedBox(height: 8),
      const Text('Your account and contact list use Supabase. Chat history and drafts are stored in encrypted app-private storage on this device. Live message delivery is still being tested and is not guaranteed.'),
      const SizedBox(height: 20),
      const _PrivacyItem(icon: Icons.phone_android, title: 'Your conversations', detail: 'Your chat history and attachments are kept in the app on your device.'),
      const _PrivacyItem(icon: Icons.lock_outline, title: 'Encryption', detail: 'Saved app data is encrypted on your device. This is different from end-to-end encryption between people.'),
      const _PrivacyItem(icon: Icons.cloud_outlined, title: 'Messaging status', detail: 'Encrypted message delivery is under active testing. Messages may fail to send or arrive; do not rely on this test build for urgent communication.'),
      const SizedBox(height: 12),
      OutlinedButton.icon(onPressed: onExport, icon: const Icon(Icons.ios_share), label: const Text('Export encrypted backup')),
      const SizedBox(height: 8),
      OutlinedButton.icon(onPressed: onImport, icon: const Icon(Icons.restore), label: const Text('Restore encrypted backup')),
      const SizedBox(height: 8),
      OutlinedButton.icon(
        onPressed: onClear,
        icon: const Icon(Icons.delete_outline),
        label: const Text('Delete local data'),
      ),
      const SizedBox(height: 18),
      const Divider(),
      const SizedBox(height: 8),
      Text('Account removal', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
      const SizedBox(height: 6),
      const Text('Permanently delete your account after a fresh email verification. This is separate from deleting local data.'),
      const SizedBox(height: 8),
      OutlinedButton.icon(
        onPressed: onDeleteAccount,
        icon: const Icon(Icons.person_remove_alt_1),
        label: const Text('Delete account permanently'),
        style: OutlinedButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
      ),
      const SizedBox(height: 12),
      const Divider(),
      Text('Legal and account controls', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
      TextButton.icon(
        onPressed: () async => launchUrl(Uri.parse('https://satishsapkota111-stack.github.io/Chatter-Android-Build/privacy.html'), mode: LaunchMode.externalApplication),
        icon: const Icon(Icons.privacy_tip_outlined),
        label: const Text('Read Privacy Policy'),
      ),
      TextButton.icon(
        onPressed: () async => launchUrl(Uri.parse('https://satishsapkota111-stack.github.io/Chatter-Android-Build/delete-account.html'), mode: LaunchMode.externalApplication),
        icon: const Icon(Icons.open_in_new),
        label: const Text('Request account deletion on the web'),
      ),
    ],
  );
}

class _PrivacyItem extends StatelessWidget {
  const _PrivacyItem({required this.icon, required this.title, required this.detail});
  final IconData icon;
  final String title;
  final String detail;
  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 12),
    child: ListTile(
      leading: Icon(icon),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
      subtitle: Padding(padding: const EdgeInsets.only(top: 5), child: Text(detail)),
    ),
  );
}

class _ConversationPage extends StatefulWidget {
  const _ConversationPage({required this.chat, required this.availableChats, required this.onChanged, required this.onPersist, required this.onRestoreIncomingAttachment, required this.onEnsureMessageTransportV2, required this.onRetryAttachment, required this.preferredLanguage, required this.autoTranslate});
  final _Chat chat;
  final List<_Chat> availableChats;
  final VoidCallback onChanged;
  final Future<void> Function() onPersist;
  final Future<void> Function(String, Map<String, dynamic>) onRestoreIncomingAttachment;
  final Future<MessageTransportV2> Function() onEnsureMessageTransportV2;
  final Future<void> Function(String) onRetryAttachment;
  final String preferredLanguage;
  final bool autoTranslate;
  @override
  State<_ConversationPage> createState() => _ConversationPageState();
}

class _ConversationPageState extends State<_ConversationPage> {
  final _message = TextEditingController();
  bool _sendingMessage = false;
  List<Map<String, dynamic>> get _pendingAttachments => widget.chat.pendingAttachments;
  LiveChatSession? _liveSession;
  Future<void>? _connectingLiveChat;
  dynamic _fileTransfer;
  final List<Map<String, dynamic>> _pendingTransferSignals = [];
  String _liveStatus = 'Local only';
  String _messageSearchQuery = '';
  bool _peerTyping = false;
  bool _blockedByMe = false;
  String? _peerAvatarUrl;
  String? _peerProfileName;
  Timer? _peerTypingTimer;
  Timer? _expiryTimer;
  Timer? _liveReconnectTimer;
  Timer? _chatNoticeTimer;

  void _showChatNotice(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    _chatNoticeTimer?.cancel();
    messenger.hideCurrentMaterialBanner();
    messenger.showMaterialBanner(MaterialBanner(
      content: SelectableText(message),
      leading: const Icon(Icons.info_outline_rounded),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      actions: [TextButton(onPressed: messenger.hideCurrentMaterialBanner, child: const Text('DISMISS'))],
    ));
    // Notices are temporary feedback, not persistent blockers. Automatically
    // clear them after five seconds even when the user does nothing.
    _chatNoticeTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) messenger.hideCurrentMaterialBanner();
    });
  }
  int _liveReconnectAttempt = 0;
  String? _lastOutgoingMessageId;
  Map<String, dynamic>? _replyingTo;
  final Map<String, List<Map<String, dynamic>>> _pendingReactions = {};

  List<String> get _visibleMessages => _messageSearchQuery.isEmpty
      ? widget.chat.messages
      : widget.chat.messages.where((message) {
          final text = message.startsWith(_incomingPrefix) ? message.substring(_incomingPrefix.length) : message;
          final attachment = _attachmentFromMessage(text);
          final searchable = attachment == null ? text : '${attachment['name'] ?? ''}';
          return searchable.toLowerCase().contains(_messageSearchQuery);
        }).toList();

  Future<void> _expireMessages() async {
    final now = DateTime.now().toUtc();
    var changed = false;
    for (var index = widget.chat.messages.length - 1; index >= 0; index--) {
      if (index >= widget.chat.messageIds.length) continue;
      final id = widget.chat.messageIds[index];
      final raw = widget.chat.messageMetadata[id]?['expires_at'];
      if (raw is! String) continue;
      final expiresAt = DateTime.tryParse(raw);
      if (expiresAt == null || expiresAt.isAfter(now)) continue;
      final attachment = _attachmentFromMessage(widget.chat.messages[index]);
      if (attachment != null) await AttachmentVault.deleteStoredAttachment(attachment);
      widget.chat.messages.removeAt(index);
      widget.chat.messageIds.removeAt(index);
      widget.chat.deliveryStatuses.remove(id);
      widget.chat.messageMetadata.remove(id);
      changed = true;
    }
    if (!changed || !mounted) return;
    setState(() {
      widget.chat.preview = widget.chat.messages.isEmpty ? 'Start a conversation' : widget.chat.messages.last;
    });
    widget.onChanged();
    await widget.onPersist();
  }

  Future<void> _startCall(String mediaType) async {
    final peerId = widget.chat.peerId;
    if (peerId == null || peerId.isEmpty) {
      _showChatNotice('This contact is not connected to a call account yet.');
      return;
    }
    try {
      final roomId = await GroupCallService().createDirectCall(peerId: peerId, mediaType: mediaType);
      if (!mounted) return;
      await Navigator.push(context, MaterialPageRoute(builder: (_) => MickeyCallScreen(
        roomId: roomId,
        participantIds: [peerId],
        mediaType: mediaType,
        initiator: true,
      )));
      if (mounted) setState(() {});
    } catch (error) {
      if (mounted) _showChatNotice('Could not start call: $error');
    }
  }

  Future<void> _setDisappearingMessages() async {
    const options = <int, String>{
      0: 'Off',
      86400: 'After 1 day',
      604800: 'After 7 days',
      2592000: 'After 30 days',
    };
    final selected = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        const ListTile(title: Text('Disappearing messages'), subtitle: Text('Applies to new messages and attachments in this conversation.')),
        for (final entry in options.entries)
          ListTile(
            title: Text(entry.value),
            trailing: widget.chat.disappearingAfterSeconds == entry.key ? const Icon(Icons.check) : null,
            onTap: () => Navigator.pop(sheetContext, entry.key),
          ),
      ])),
    );
    if (selected == null || !mounted) return;
    setState(() => widget.chat.disappearingAfterSeconds = selected);
    widget.onChanged();
    await widget.onPersist();
  }

  Future<void> _searchMessages() async {
    final controller = TextEditingController(text: _messageSearchQuery);
    final query = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Search this conversation'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textInputAction: TextInputAction.search,
          decoration: const InputDecoration(labelText: 'Message text or attachment name', prefixIcon: Icon(Icons.search), border: OutlineInputBorder()),
          onSubmitted: (value) => Navigator.pop(dialogContext, value.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(dialogContext, ''), child: const Text('Clear')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, controller.text.trim()), child: const Text('Search')),
        ],
      ),
    );
    controller.dispose();
    if (query == null || !mounted) return;
    setState(() => _messageSearchQuery = query.toLowerCase());
  }

  Future<void> _markStoredIncomingMessagesRead() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      if (!(preferences.getBool('pref_read_receipts') ?? true)) return;
      final peerId = widget.chat.peerId;
      final session = _liveSession;
      if (peerId == null || peerId.isEmpty || session == null) return;
      for (var index = 0; index < widget.chat.messages.length; index++) {
        if (!widget.chat.messages[index].startsWith(_incomingPrefix)) continue;
        if (index >= widget.chat.messageIds.length) continue;
        final id = widget.chat.messageIds[index];
        if (id.isEmpty || widget.chat.deliveryStatuses[id] == 'read') continue;
        try {
          // LiveChatSession delegates new v2 receipts to the durable receipt
          // RPC and falls back only for messages from the legacy history.
          await session.sendReceipt(messageId: id, status: 'read');
        } catch (error) {
          _showChatNotice('Could not mark message $id as read: $error');
        }
      }
    } catch (_) {
      // Read receipts retry on the next conversation open.
    }
  }

  void _onNativeFileStatus(String messageId, String status) {
    if (!mounted || !widget.chat.messageIds.contains(messageId)) return;
    setState(() => widget.chat.deliveryStatuses[messageId] = status);
    widget.onPersist();
  }

  void _onNativeTransferStatus(String status) {
    if (!mounted) return;

  }


  Future<void> _connectLiveChat() {
    if (_liveSession != null) return Future<void>.value();
    final active = _connectingLiveChat;
    if (active != null) return active;
    final future = _establishLiveChat();
    _connectingLiveChat = future;
    return future.whenComplete(() {
      if (identical(_connectingLiveChat, future)) _connectingLiveChat = null;
    });
  }

  Future<LiveChatSession> _ensureLiveSession() async {
    final existing = _liveSession;
    if (existing != null) return existing;
    await _connectLiveChat();
    final connected = _liveSession;
    if (connected == null) {
      throw StateError(
        'Secure connection is not ready ($_liveStatus). Keep this conversation open and retry.',
      );
    }
    return connected;
  }

  Future<void> _establishLiveChat() async {
    final peerId = widget.chat.peerId;
    if (peerId == null) return;
    if (mounted) setState(() => _liveStatus = 'Connecting…');
    try {
      late final LiveChatSession session;
      session = await LiveChatSession.connect(
        peerId: peerId,
        onSignal: (signal) {
          final transfer = _fileTransfer;
          if (transfer != null) {
            unawaited(transfer.handleSignal(signal));
          } else {
            _pendingTransferSignals.add(Map<String, dynamic>.from(signal));
          }
        },
        onReceipt: (messageId, status) {
          if (!mounted) return;
          setState(() {
            widget.chat.deliveryStatuses[messageId] = status;
            if (messageId == _lastOutgoingMessageId) {
            }
          });
          widget.onPersist();
        },
        onTyping: (active) {
          if (!mounted) return;
          _peerTypingTimer?.cancel();
          setState(() => _peerTyping = active);
          if (active) {
            _peerTypingTimer = Timer(const Duration(seconds: 4), () {
              if (mounted) setState(() => _peerTyping = false);
            });
          }
        },
        // Live delivery is best-effort. Do not block the encrypted offline
        // queue while the WebSocket is connecting or recovering.
        waitForSubscription: false,
        onStatus: (status) {
          if (!mounted) return;
          final normalized = status.toLowerCase();
          setState(() => _liveStatus = normalized.contains('subscribed')
              ? 'Live'
              : (normalized.contains('channelerror') ||
                      normalized.contains('timedout') ||
                      normalized.contains('closed')
                  ? 'Offline — encrypted messages will queue while reconnecting ($status)'
                  : status));
        },
      );
      if (!mounted) {
        await session.close();
        return;
      }
      _liveSession = session;
      _liveReconnectTimer?.cancel();
      _liveReconnectTimer = null;
      _liveReconnectAttempt = 0;
      unawaited(_markStoredIncomingMessagesRead());
      if (kIsWeb) {
        final userId = Supabase.instance.client.auth.currentUser!.id;
        final vault = await WebAttachmentVault.open(userId: userId);
        _fileTransfer = WebDirectFileTransfer(
          session: session,
          peerId: peerId,
          onStatus: _onNativeTransferStatus,
          onFileStatus: _onNativeFileStatus,
          onFileReceived: (stream, size, name, transferMessageId, expiresAt) async {
            if (transferMessageId != null && widget.chat.messageIds.contains(transferMessageId)) return;
            final id = LiveChatSession.newMessageId();
            await vault.saveStream(id: id, bytes: stream, expectedSize: size);
            final metadata = {'id': id, 'name': name, 'size': size, 'kind': _kindFromName(name), 'web_id': id};
            if (!mounted) return;
            setState(() {
              widget.chat.messages.add('$_incomingPrefix$_attachmentPrefix${jsonEncode(metadata)}');
              final savedId = transferMessageId ?? LiveChatSession.newMessageId();
              widget.chat.messageIds.add(savedId);
              if (expiresAt != null) widget.chat.messageMetadata[savedId] = {'expires_at': expiresAt};
              widget.chat.preview = '📎 $name';
            });
            widget.onChanged();
            await widget.onPersist();
            if (transferMessageId != null) await _applyPendingReactions(transferMessageId);
          },
        );
      } else {
        _fileTransfer = DirectFileTransfer(
          session: session,
          peerId: peerId,
          onStatus: _onNativeTransferStatus,
          onFileStatus: _onNativeFileStatus,
          onFileReceived: (path, name, size, transferMessageId, expiresAt) async {
            if (transferMessageId != null && widget.chat.messageIds.contains(transferMessageId)) return;
            final metadata = await AttachmentVault.save(
              sourcePath: path,
              fileName: name,
              originalSize: size,
              kind: _kindFromName(name),
            );
            if (!mounted) return;
            setState(() {
              widget.chat.messages.add('$_incomingPrefix$_attachmentPrefix${jsonEncode(metadata)}');
              final savedId = transferMessageId ?? LiveChatSession.newMessageId();
              widget.chat.messageIds.add(savedId);
              if (expiresAt != null) widget.chat.messageMetadata[savedId] = {'expires_at': expiresAt};
              widget.chat.preview = '📎 $name';
            });
            widget.onChanged();
            await widget.onPersist();
            if (transferMessageId != null) await _applyPendingReactions(transferMessageId);
          },
        );
      }
      for (final signal in _pendingTransferSignals) {
        unawaited(_fileTransfer!.handleSignal(signal));
      }
      _pendingTransferSignals.clear();
    } catch (error) {
      if (!mounted) return;
      final detail = '${error.runtimeType}: $error';
      setState(() => _liveStatus = _blockedByMe
          ? 'Blocked by you'
          : 'Connection failed: $detail');
      if (!_blockedByMe) {
        _showChatNotice('Secure connection failed. Full diagnostic:\n$detail');
      }
      if (SecureChatRetryPolicy.shouldRetry(error)) _scheduleLiveReconnect();
    }
  }

  void _scheduleLiveReconnect() {
    if (!mounted || _blockedByMe || widget.chat.peerId == null || _liveSession != null) return;
    _liveReconnectTimer?.cancel();
    final delay = SecureChatRetryPolicy.delayForAttempt(_liveReconnectAttempt);
    _liveReconnectAttempt++;
    _liveReconnectTimer = Timer(delay, () {
      if (mounted && !_blockedByMe && _liveSession == null) {
        unawaited(_connectLiveChat());
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _message.text = widget.chat.draft;
    _loadBlockedState();
    _loadPeerProfile();
    _expireMessages();
    _expiryTimer = Timer.periodic(const Duration(minutes: 1), (_) => _expireMessages());
    // V2 read receipts do not depend on the optional realtime typing/call
    // signaling channel being connected.
    unawaited(_markStoredIncomingMessagesRead());
  }
  @override
  void dispose() {
    _message.dispose();
    _peerTypingTimer?.cancel();
    _expiryTimer?.cancel();
    _liveReconnectTimer?.cancel();
    _chatNoticeTimer?.cancel();
    unawaited(_fileTransfer?.close());
    unawaited(_liveSession?.close());
    super.dispose();
  }

  Future<void> _loadPeerProfile() async {
    final peerId = widget.chat.peerId;
    if (peerId == null || peerId.isEmpty || _availableSupabaseClient == null) return;
    try {
      final rows = await _availableSupabaseClient!.rpc('get_contact_profile', params: {'p_user_id': peerId});
      if (!mounted || rows is! List || rows.isEmpty) return;
      final profile = Map<String, dynamic>.from(rows.first as Map);
      setState(() {
        _peerAvatarUrl = profile['avatar_url'] as String?;
        final name = profile['display_name'] as String?;
        if (name != null && name.trim().isNotEmpty) _peerProfileName = name.trim();
      });
    } catch (_) {
      // Keep the locally saved contact name if the directory profile is unavailable.
    }
  }

  Future<void> _loadBlockedState() async {
    final peerId = widget.chat.peerId;
    if (peerId == null) return;
    var blocked = false;
    try {
      blocked = await SafetyService().isBlocked(peerId);
    } catch (_) {
      // A temporary lookup failure must not prevent the secure connection attempt.
    }
    if (!mounted) return;
    setState(() {
      _blockedByMe = blocked;
      if (blocked) _liveStatus = 'Blocked by you';
    });
    if (!blocked) unawaited(_connectLiveChat());
  }

  Future<void> _blockContact() async {
    final peerId = widget.chat.peerId;
    if (peerId == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Block this contact?'),
        content: const Text('They will not be able to deliver new messages to you. Undelivered messages in both directions will be removed. You can unblock them later from this conversation.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Block')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await SafetyService().blockUser(peerId);
      await _fileTransfer?.close();
      await _liveSession?.close();
      _fileTransfer = null;
      _liveSession = null;
      _pendingTransferSignals.clear();
      if (mounted) {
        setState(() { _blockedByMe = true; _liveStatus = 'Blocked'; });
        Navigator.pop(context);
      }
    } catch (error) {
      if (mounted) _showChatNotice('Could not block contact: $error');
    }
  }

  Future<void> _unblockContact() async {
    final peerId = widget.chat.peerId;
    if (peerId == null) return;
    try {
      await SafetyService().unblockUser(peerId);
      if (!mounted) return;
      setState(() { _blockedByMe = false; _liveStatus = 'Connecting…'; });
      await _connectLiveChat();
    } catch (error) {
      if (mounted) _showChatNotice('Could not unblock contact: $error');
    }
  }

  Future<void> _reportContact() async {
    final peerId = widget.chat.peerId;
    if (peerId == null) return;
    final details = TextEditingController();
    var reason = 'spam';
    final report = await showDialog<Map<String, String>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(builder: (context, setDialogState) => AlertDialog(
        title: const Text('Report this contact'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          DropdownButtonFormField<String>(
            value: reason,
            decoration: const InputDecoration(labelText: 'Reason'),
            items: const [
              DropdownMenuItem(value: 'spam', child: Text('Spam')),
              DropdownMenuItem(value: 'harassment', child: Text('Harassment')),
              DropdownMenuItem(value: 'impersonation', child: Text('Impersonation')),
              DropdownMenuItem(value: 'inappropriate_content', child: Text('Inappropriate content')),
              DropdownMenuItem(value: 'other', child: Text('Other')),
            ],
            onChanged: (value) { if (value != null) setDialogState(() => reason = value); },
          ),
          const SizedBox(height: 10),
          TextField(controller: details, maxLength: 1000, maxLines: 3, decoration: const InputDecoration(labelText: 'Additional details (optional)', border: OutlineInputBorder())),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, {'reason': reason, 'details': details.text}), child: const Text('Submit report')),
        ],
      )),
    );
    await _disposeDialogControllers([details]);
    if (report == null) return;
    try {
      await SafetyService().reportUser(reportedUserId: peerId, reason: report['reason']!, details: report['details'] ?? '');
      if (mounted) _showChatNotice('Report submitted. Thank you.');
    } catch (error) {
      if (mounted) _showChatNotice('Could not submit report: $error');
    }
  }

  Future<void> _setNickname() async {
    final controller = TextEditingController(text: widget.chat.nickname);
    final nickname = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Set chat nickname'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Nickname', hintText: 'Leave blank to use contact name'),
          onSubmitted: (value) => Navigator.pop(context, value.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, ''), child: const Text('Clear')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    await _disposeDialogControllers([controller]);
    if (nickname == null || !mounted) return;
    setState(() => widget.chat.nickname = nickname.trim());
    widget.onChanged();
    await widget.onPersist();
  }

  Future<void> _applyIncomingReaction(Map<String, dynamic> metadata, String userId) async {
    final targetId = metadata['target_id'];
    final emoji = metadata['emoji'];
    if (targetId is! String || targetId.isEmpty || userId.isEmpty || emoji is! String) {
      throw const FormatException('Incoming reaction is missing its target, sender, or emoji.');
    }
    final messageIndex = widget.chat.messageIds.indexOf(targetId);
    if (messageIndex < 0) {
      // The caller must leave the durable envelope queued until the target
      // message is recovered; acknowledging now would permanently lose it.
      throw StateError('Reaction target $targetId is not saved on this device yet.');
    }
    final extras = widget.chat.messageMetadata[targetId] ?? <String, dynamic>{};
    final reactions = (extras['reactions'] as List? ?? const [])
        .map((item) => Map<String, dynamic>.from(item as Map)).toList();
    reactions.removeWhere((item) => item['user_id'] == userId);
    if (emoji.isNotEmpty) reactions.add({'user_id': userId, 'emoji': emoji});
    extras['reactions'] = reactions;
    widget.chat.messageMetadata[targetId] = extras;
    if (mounted) setState(() {});
    await widget.onPersist();
  }

  Future<void> _applyPendingReactions(String messageId) async {
    final pending = _pendingReactions.remove(messageId) ?? const <Map<String, dynamic>>[];
    for (final reaction in pending) {
      await _applyIncomingReaction(
        {'target_id': messageId, 'emoji': reaction['emoji']},
        reaction['user_id'] as String? ?? '',
      );
    }
  }

  Future<void> _chooseReaction(String targetId) async {
    const emojis = ['👍', '❤️', '😂', '😮', '😢', '🙏', '🔥', '🎉'];
    final emoji = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(child: Padding(
        padding: const EdgeInsets.all(16),
        child: Wrap(spacing: 14, runSpacing: 14, children: [
          for (final item in emojis)
            InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: () => Navigator.pop(sheetContext, item),
              child: Padding(padding: const EdgeInsets.all(8), child: Text(item, style: const TextStyle(fontSize: 28))),
            ),
        ]),
      )),
    );
    if (emoji == null || !mounted) return;
    final selfId = Supabase.instance.client.auth.currentUser?.id;
    final session = _liveSession;
    final peerId = widget.chat.peerId;
    if (selfId == null) return;
    if (peerId != null && session == null) {
      setState(() => _liveStatus = 'Connect to the conversation before reacting.');
      return;
    }
    final currentReactions = widget.chat.messageMetadata[targetId]?['reactions'] as List? ?? const [];
    Map<String, dynamic>? currentReaction;
    for (final item in currentReactions) {
      if (item is Map && item['user_id'] == selfId) {
        currentReaction = Map<String, dynamic>.from(item);
        break;
      }
    }
    final selectedEmoji = currentReaction?['emoji'] == emoji ? '' : emoji;
    await _applyIncomingReaction({'target_id': targetId, 'emoji': selectedEmoji}, selfId);
    if (peerId != null) {
      try {
        final transport = await widget.onEnsureMessageTransportV2();
        final reactionMessageId = LiveChatSession.newMessageId();
        await transport.send(
          recipientId: peerId,
          messageId: reactionMessageId,
          plaintext: emoji,
          metadata: {'kind': 'reaction', 'target_id': targetId, 'emoji': selectedEmoji},
        );
        // The local reaction was persisted before this send; clear the
        // ciphertext now that the durable server queue accepted it.
        await transport.completeMessage(reactionMessageId);
      } catch (error) {
        if (mounted) setState(() => _liveStatus = 'Reaction saved here but could not be sent: $error');
      }
    }
  }

  Future<void> _messageActions(int index, String rawMessage) async {
    if (index < 0 || index >= widget.chat.messages.length) return;
    final messageId = index < widget.chat.messageIds.length ? widget.chat.messageIds[index] : null;
    final incoming = rawMessage.startsWith(_incomingPrefix);
    final content = incoming ? rawMessage.substring(_incomingPrefix.length) : rawMessage;
    final attachment = _attachmentFromMessage(content);
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        if (attachment != null) ...[
          ListTile(leading: const Icon(Icons.download_outlined), title: const Text('Download attachment'), onTap: () => Navigator.pop(sheetContext, 'download')),
          ListTile(leading: const Icon(Icons.forward_to_inbox_outlined), title: const Text('Forward attachment'), onTap: () => Navigator.pop(sheetContext, 'forward')),
          ListTile(leading: const Icon(Icons.open_in_new), title: const Text('Open or share attachment'), onTap: () => Navigator.pop(sheetContext, 'open')),
        ],
        ListTile(leading: const Icon(Icons.reply), title: const Text('Reply'), onTap: () => Navigator.pop(sheetContext, 'reply')),
        ListTile(leading: const Icon(Icons.add_reaction_outlined), title: const Text('React'), onTap: () => Navigator.pop(sheetContext, 'react')),
        if (attachment != null && !incoming && widget.chat.peerId != null && (messageId == null || widget.chat.deliveryStatuses[messageId] == 'failed'))
          ListTile(
            leading: const Icon(Icons.refresh),
            title: const Text('Retry sending attachment'),
            onTap: () => Navigator.pop(sheetContext, 'retry'),
          ),
        if (attachment == null && !incoming)
          ListTile(
            leading: const Icon(Icons.edit_outlined),
            title: const Text('Edit on this device'),
            onTap: () => Navigator.pop(sheetContext, 'edit'),
          ),
        ListTile(
          leading: const Icon(Icons.delete_outline),
          title: const Text('Delete from this device'),
          onTap: () => Navigator.pop(sheetContext, 'delete'),
        ),
      ])),
    );
    if (action == null || !mounted) return;
    if (action == 'reply' && messageId != null) {
      final replyText = attachment == null ? content : (attachment['name'] as String? ?? 'Attachment');
      setState(() => _replyingTo = {'id': messageId, 'text': replyText});
    } else if (action == 'react' && messageId != null) {
      await _chooseReaction(messageId);
    } else if (action == 'download' && attachment != null) {
      await _downloadAttachment(attachment);
    } else if (action == 'open' && attachment != null) {
      await _shareAttachment(attachment);
    } else if (action == 'forward' && attachment != null) {
      await _forwardAttachment(attachment);
    } else if (action == 'retry' && attachment != null) {
      final path = attachment['path'] as String?;
      final name = attachment['name'] as String? ?? 'Attachment';
      final size = (attachment['size'] as num?)?.toInt() ?? 0;
      final retryId = messageId ?? LiveChatSession.newMessageId();
      final nativeRetry = !kIsWeb && Platform.isAndroid;
      if (nativeRetry && !AttachmentDeliveryCoordinator.tryAcquire(retryId)) {
        _showChatNotice('This attachment is already being sent.');
        return;
      }
      try {
        if (messageId != null) {
          widget.chat.deliveryStatuses[messageId] = 'sending';
          await widget.onPersist();
        }
        if (kIsWeb) {
          final peerId = widget.chat.peerId;
          final userId = Supabase.instance.client.auth.currentUser?.id;
          final localId = attachment['web_id'] as String? ?? attachment['id'] as String?;
          if (peerId == null || userId == null || localId == null || localId.isEmpty) {
            throw StateError('This browser attachment is unavailable for retry.');
          }
          final bytes = await (await WebAttachmentVault.open(userId: userId)).readBytes(localId);
          if (bytes.isEmpty || bytes.length > CloudAttachmentService.maxBytes) {
            throw StateError('This attachment is empty or exceeds the 100 MB limit.');
          }
          final transport = await widget.onEnsureMessageTransportV2();
          final cloudMetadata = await CloudAttachmentService().uploadBytes(
            bytes: bytes,
            recipientId: peerId,
            attachmentId: LiveChatSession.newMessageId(),
            name: name,
            kind: attachment['kind'] as String? ?? 'file',
          );
          final expiresAt = messageId == null ? null : widget.chat.messageMetadata[messageId]?['expires_at'] as String?;
          if (expiresAt != null) cloudMetadata['expires_at'] = expiresAt;
          await transport.send(
            recipientId: peerId,
            messageId: retryId,
            plaintext: '📎 $name',
            metadata: cloudMetadata,
          );
          if (messageId == null) widget.chat.messageIds.add(retryId);
          widget.chat.deliveryStatuses[retryId] = 'sent';
        } else {
          if ((path == null &&
                  (attachment['source_path'] as String?)?.isNotEmpty != true) ||
              size < 1) {
            throw StateError('This attachment has no available local source. Select it again.');
          }
          // Retry through the same encrypted cloud queue as the initial send.
          // A WebRTC data channel incorrectly required the recipient to be
          // online with this chat open, defeating offline attachment delivery.
          Map<String, dynamic> cloudMetadata;
          if (attachment['cloud_metadata'] is Map) {
            cloudMetadata = Map<String, dynamic>.from(
              attachment['cloud_metadata'] as Map,
            );
          } else if (Platform.isAndroid) {
            final uploadKey = attachment['_upload_key']?.toString() ??
                WebCloudAttachmentService.createUploadKey();
            attachment['_upload_key'] = uploadKey;
            widget.chat.messages[index] =
                '$_attachmentPrefix${jsonEncode(attachment)}';
            await widget.onPersist();
            cloudMetadata = await AndroidAttachmentSender.upload(
              attachment: attachment,
              recipientId: widget.chat.peerId!,
              messageId: retryId,
              name: name,
              kind: attachment['kind'] as String? ?? 'file',
              encryptionKey: uploadKey,
            );
          } else {
            cloudMetadata = await _uploadLegacyNativeAttachment(
              attachment: attachment,
              recipientId: widget.chat.peerId!,
              messageId: retryId,
              name: name,
              kind: attachment['kind'] as String? ?? 'file',
            );
          }
          final expiresAt = messageId == null
              ? null
              : widget.chat.messageMetadata[messageId]?['expires_at'] as String?;
          if (expiresAt != null) cloudMetadata['expires_at'] = expiresAt;
          attachment.remove('_upload_key');
          attachment['cloud_metadata'] = Map<String, dynamic>.from(cloudMetadata);
          widget.chat.messages[index] = '$_attachmentPrefix${jsonEncode(attachment)}';
          await widget.onPersist();
          final transport = await widget.onEnsureMessageTransportV2();
          await transport.send(
            recipientId: widget.chat.peerId!,
            messageId: retryId,
            plaintext: '📎 $name',
            metadata: cloudMetadata,
          );
          if (messageId == null) widget.chat.messageIds.add(retryId);
          widget.chat.deliveryStatuses[retryId] = 'sent';

        }
        await widget.onPersist();
        widget.onChanged();
      } catch (error) {
        if (messageId != null) widget.chat.deliveryStatuses[messageId] = 'failed';
        await widget.onPersist();
        if (mounted) _showChatNotice('Could not retry attachment: $error');
      } finally {
        if (nativeRetry) AttachmentDeliveryCoordinator.release(retryId);
      }
    } else if (action == 'edit' && attachment == null && !incoming) {
      await _editMessage(index);
    } else if (action == 'delete') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Delete from this device?'),
          content: const Text('This removes only your local copy. It does not delete the message already delivered to the other person.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Delete')),
          ],
        ),
      );
      if (confirmed != true || !mounted || index >= widget.chat.messages.length) return;
      final attachmentToDelete = _attachmentFromMessage(widget.chat.messages[index]);
      if (attachmentToDelete != null) await AttachmentVault.deleteStoredAttachment(attachmentToDelete);
      setState(() {
        widget.chat.messages.removeAt(index);
        if (index < widget.chat.messageIds.length) {
          final removedId = widget.chat.messageIds.removeAt(index);
          widget.chat.deliveryStatuses.remove(removedId);
          widget.chat.messageMetadata.remove(removedId);
        }
        widget.chat.preview = widget.chat.messages.isEmpty ? 'Start a conversation' : widget.chat.messages.last;
      });
      widget.onChanged();
      await widget.onPersist();
    }
  }

  Future<Map<String, dynamic>> _uploadLegacyNativeAttachment({
    required Map<String, dynamic> attachment,
    required String recipientId,
    required String messageId,
    required String name,
    required String kind,
  }) async {
    final temporary = await AttachmentVault.decryptToTemporary(attachment);
    try {
      return await CloudAttachmentService().upload(
        sourcePath: temporary.path,
        recipientId: recipientId,
        attachmentId: messageId,
        name: name,
        kind: kind,
      );
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }

  Future<void> _editMessage(int index) async {
    if (index < 0 || index >= widget.chat.messages.length) return;
    final controller = TextEditingController(text: widget.chat.messages[index]);
    final updated = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Edit message'),
        content: TextField(
          controller: controller,
          autofocus: true,
          minLines: 1,
          maxLines: 8,
          keyboardType: TextInputType.multiline,
          decoration: const InputDecoration(labelText: 'Message'),
          onSubmitted: (value) => Navigator.pop(context, value.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    await _disposeDialogControllers([controller]);
    if (updated == null || updated.isEmpty || !mounted || index >= widget.chat.messages.length) return;
    setState(() {
      widget.chat.messages[index] = updated;
      if (index == widget.chat.messages.length - 1) widget.chat.preview = updated;
    });
    widget.onChanged();
    await widget.onPersist();
  }


  Future<void> _showConversationDetails() async {
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Conversation details'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.person_outline), title: const Text('Contact'), subtitle: Text(widget.chat.displayName)),
            ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.wifi_outlined), title: const Text('Connection'), subtitle: Text(_liveStatus)),
            ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.verified_user_outlined), title: const Text('Privacy'), subtitle: const Text('Review how Mickey Chatbox protects your conversations')),
          ],
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
      ),
    );
  }

  Future<void> _showEmojiPicker() async {
    const emojis = <String>[
      '😀','😃','😄','😁','😆','😅','😂','🤣','🥲','😊','😇','🙂','🙃','😉','😍','🥰',
      '😘','😗','😋','😛','😜','🤪','🤗','🤔','🤭','🤫','😎','🥳','😭','😢','😡','🤯',
      '👍','👎','👏','🙌','🙏','🤝','💪','❤️','🧡','💛','💚','💙','💜','🖤','💔','💕',
      '💖','💯','🔥','✨','🎉','🎊','🌹','🌸','☀️','🌈','⭐','⚡','🍀','☕','🍕','🎂',
      '🐱','🐶','🦋','🌍','🚀','⚽','🎵','📸','💬','✅','❌','👀','🤷','💐','🫶','🧸',
    ];
    final emoji = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 18),
          child: SizedBox(
            height: 300,
            child: GridView.builder(
              itemCount: emojis.length,
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 8, mainAxisSpacing: 4, crossAxisSpacing: 4),
              itemBuilder: (context, index) => InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => Navigator.pop(context, emojis[index]),
                child: Center(child: Text(emojis[index], style: const TextStyle(fontSize: 27))),
              ),
            ),
          ),
        ),
      ),
    );
    if (emoji == null || !mounted) return;
    final old = _message.value;
    final selection = old.selection;
    final start = selection.isValid ? selection.start : old.text.length;
    final end = selection.isValid ? selection.end : old.text.length;
    final updated = old.text.replaceRange(start, end, emoji);
    _message.value = TextEditingValue(text: updated, selection: TextSelection.collapsed(offset: start + emoji.length));
    widget.chat.draft = updated;
    await widget.onPersist();
    if (mounted) setState(() {});
  }

  Future<void> _discardCompressedUploadCopy(Map<String, dynamic> pending) async {
    final copy = pending['_upload_copy'];
    if (copy is! Map) return;
    final id = copy['web_id']?.toString() ?? copy['id']?.toString();
    if (kIsWeb) {
      final userId = Supabase.instance.client.auth.currentUser?.id;
      if (userId != null && id != null && id.isNotEmpty) {
        try { await (await WebAttachmentVault.open(userId: userId)).delete(id); } catch (_) {}
      }
      return;
    }
    final path = copy['path']?.toString();
    if (path != null && path.isNotEmpty) {
      try {
        final file = File(path);
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
  }

  Future<void> _send() async {
    final draftAtSend = _message.text;
    final value = draftAtSend.trim();
    final readyAttachments = List<Map<String, dynamic>>.from(_pendingAttachments).where((pending) {
      final id = pending['_pending_message_id']?.toString();
      final status = id == null ? null : widget.chat.deliveryStatuses[id];
      if (kIsWeb || !Platform.isAndroid) {
        return id == null || status != 'failed';
      }
      // A user pressing Send is an explicit retry request. Recover failed
      // items and stale "sending" states left behind by an interrupted app.
      return id == null || shouldRetryAndroidAttachmentOnSend(status);
    }).toList();
    if (value.isEmpty && readyAttachments.isEmpty) {
      if (_pendingAttachments.isNotEmpty) {
        _showChatNotice(
          'No attachment is ready to send. Check its status and tap Retry beside it.',
        );
      }
      return;
    }
    if (_sendingMessage) return;
    setState(() => _sendingMessage = true);
    _lastOutgoingMessageId = null;
    try {
      final peerId = widget.chat.peerId;

      // Recover stale states before this new send attempt. _sendingMessage
      // guards concurrent attempts, so a persisted "sending" state here can
      // only be left over from an interrupted previous run.
      if (!kIsWeb && Platform.isAndroid) {
        for (final pending in readyAttachments) {
          final id = pending['_pending_message_id']?.toString();
          if (id == null) continue;
          final status = widget.chat.deliveryStatuses[id];
          if (status == 'failed' || status == 'sending') {
            widget.chat.deliveryStatuses[id] = 'queued';
          }
        }
      }

      // Commit each selected attachment to the conversation before any
      // network/key setup. A connection failure must never make a selected
      // photo, video, audio clip, or file vanish from the message history.
      for (final pending in readyAttachments) {
        final attachmentId = pending['_pending_message_id'] as String? ??
            LiveChatSession.newMessageId();
        pending['_pending_message_id'] = attachmentId;
        final localMetadata = Map<String, dynamic>.from(pending)
          ..remove('_pending_message_id')
          ..remove('_pending_cloud_metadata');
        final encoded = '$_attachmentPrefix${jsonEncode(localMetadata)}';
        final existingIndex = widget.chat.messageIds.indexOf(attachmentId);
        if (existingIndex < 0) {
          widget.chat.messages.add(encoded);
          widget.chat.messageIds.add(attachmentId);
        } else if (existingIndex < widget.chat.messages.length) {
          widget.chat.messages[existingIndex] = encoded;
        }
        if (peerId != null) {
          widget.chat.deliveryStatuses.putIfAbsent(
            attachmentId,
            () => (!kIsWeb && Platform.isAndroid) ? 'queued' : 'sending',
          );
        }
        widget.chat.preview = '📎 ${pending['name'] ?? 'Attachment'}';
      }
      if (_pendingAttachments.isNotEmpty) {
        widget.onChanged();
        await widget.onPersist();
        if (mounted) setState(() {});
      }

      MessageTransportV2? transport;
      final androidAttachmentSend = !kIsWeb && Platform.isAndroid && readyAttachments.isNotEmpty;
      if (peerId != null) {
        try {
          transport = await widget.onEnsureMessageTransportV2();
        } catch (firstError) {
          // Retry device registration once. Android media upload is independent
          // of message-envelope delivery, so a transport outage must not block
          // the attachment from being uploaded and durably queued.
          await Future<void>.delayed(const Duration(milliseconds: 350));
          try {
            transport = await widget.onEnsureMessageTransportV2();
          } catch (error) {
            if (androidAttachmentSend) {
              transport = null;
              _showChatNotice('Secure message delivery is temporarily unavailable. Your attachment will upload and remain queued.');
            } else {
              for (final pending in _pendingAttachments) {
                final attachmentId = pending['_pending_message_id']?.toString();
                if (attachmentId != null && widget.chat.messageIds.contains(attachmentId)) {
                  widget.chat.deliveryStatuses[attachmentId] = 'failed';
                }
              }
              await widget.onPersist();
              if (mounted) setState(() {});
              _showChatNotice('Connection interrupted. Your selected content is saved; tap Retry when ready.');
              return;
            }
          }
        }
      }

      if (value.isNotEmpty) {
        final messageId = LiveChatSession.newMessageId();
        final now = DateTime.now();
        final reply = _replyingTo;
        final replyText = reply?['text']?.toString() ?? '';
        final replyPreview = replyText.length > 160 ? '${replyText.substring(0, 160)}…' : replyText;
        final metadata = <String, dynamic>{};
        if (reply != null) metadata.addAll({'kind': 'reply', 'reply_to': reply['id'], 'reply_preview': replyPreview});
        if (widget.chat.disappearingAfterSeconds > 0) {
          metadata['expires_at'] = now.toUtc().add(Duration(seconds: widget.chat.disappearingAfterSeconds)).toIso8601String();
        }
        if (!mounted) return;
        setState(() {
          _lastOutgoingMessageId = messageId;
          widget.chat.messages.add(value);
          widget.chat.messageIds.add(messageId);
          if (metadata.isNotEmpty) widget.chat.messageMetadata[messageId] = metadata;
          if (peerId != null) widget.chat.deliveryStatuses[messageId] = 'sending';
          widget.chat.preview = value;
          if (_message.text == draftAtSend) {
            _message.clear();
            widget.chat.draft = '';
          } else {
            widget.chat.draft = _message.text;
          }
          _replyingTo = null;
        });
        widget.onChanged();
        await widget.onPersist();
        if (peerId != null) {
          if (transport == null && androidAttachmentSend) {
            widget.chat.deliveryStatuses[messageId] = 'queued';
            await widget.onPersist();
          } else {
            try {
              await transport!.send(
                recipientId: peerId,
                messageId: messageId,
                plaintext: value,
                metadata: metadata.isEmpty ? null : metadata,
              );
              if (!mounted) return;
              setState(() => widget.chat.deliveryStatuses[messageId] = 'sent');
              await widget.onPersist();
              await transport!.completeMessage(messageId);
            } catch (error) {
              if (!androidAttachmentSend) rethrow;
              widget.chat.deliveryStatuses[messageId] = 'queued';
              await widget.onPersist();
              _showChatNotice('Text message is queued. The attachment upload will continue independently.');
            }
          }
        }
        await _applyPendingReactions(messageId);
      }

      var sentAttachments = 0;
      if (!kIsWeb && Platform.isAndroid) {
        sentAttachments = await _deliverAndroidAttachmentQueue(
          readyAttachments,
          transport,
          peerId,
        );
      } else {
        for (final pending in readyAttachments) {
          final attachmentId = pending['_pending_message_id'] as String? ?? LiveChatSession.newMessageId();
          pending['_pending_message_id'] = attachmentId;
          final name = pending['name'] as String? ?? 'Attachment';
          final kind = pending['kind'] as String? ?? 'file';
          final expiry = widget.chat.disappearingAfterSeconds > 0
              ? DateTime.now().toUtc().add(Duration(seconds: widget.chat.disappearingAfterSeconds)).toIso8601String()
              : null;
          try {
            // Insert the local encrypted attachment into the conversation before
            // any network work. This makes the media visible and durable even if
            // upload, live delivery, or the route is interrupted.
            final initialLocalMetadata = Map<String, dynamic>.from(pending)
              ..remove('_pending_message_id')
              ..remove('_pending_cloud_metadata')
              ..remove('_upload_copy');
            final initialEncoded = '$_attachmentPrefix${jsonEncode(initialLocalMetadata)}';
            final existingMessageIndex = widget.chat.messageIds.indexOf(attachmentId);
            if (existingMessageIndex < 0) {
              widget.chat.messages.add(initialEncoded);
              widget.chat.messageIds.add(attachmentId);
            } else if (existingMessageIndex < widget.chat.messages.length) {
              widget.chat.messages[existingMessageIndex] = initialEncoded;
            }
            if (expiry != null) {
              widget.chat.messageMetadata[attachmentId] = {'expires_at': expiry};
            }
            if (peerId != null) widget.chat.deliveryStatuses[attachmentId] = 'sending';
            widget.chat.preview = '📎 $name';
            await widget.onPersist();
            if (mounted) setState(() {});
  
            Map<String, dynamic>? cloudMetadata = pending['_pending_cloud_metadata'] is Map
                ? Map<String, dynamic>.from(pending['_pending_cloud_metadata'] as Map)
                : null;
            final uploadCopy = pending['_upload_copy'] is Map
                ? Map<String, dynamic>.from(pending['_upload_copy'] as Map)
                : pending;
            if (peerId != null && cloudMetadata == null) {
              if (kIsWeb) {
                final userId = Supabase.instance.client.auth.currentUser?.id;
                if (userId == null) throw StateError('Sign in before sending attachments.');
                final localId = uploadCopy['web_id'] as String? ?? uploadCopy['id'] as String?;
                if (localId == null) throw StateError('The selected attachment is no longer available.');
                final bytes = await (await WebAttachmentVault.open(userId: userId)).readBytes(localId);
                cloudMetadata = await CloudAttachmentService().uploadBytes(
                  bytes: bytes, recipientId: peerId, attachmentId: attachmentId, name: name, kind: kind,
                );
              } else if (Platform.isAndroid) {
                // Persist the key before upload so a retry after interruption
                // recreates the exact same encrypted object and can safely
                // confirm an already-completed Storage upload.
                final uploadKey = pending['_upload_key']?.toString() ??
                    WebCloudAttachmentService.createUploadKey();
                pending['_upload_key'] = uploadKey;
                await widget.onPersist();
                cloudMetadata = await AndroidAttachmentSender.upload(
                  attachment: uploadCopy,
                  recipientId: peerId,
                  messageId: attachmentId,
                  name: name,
                  kind: kind,
                  encryptionKey: uploadKey,
                );
              } else {
                final temporary = await AttachmentVault.decryptToTemporary(uploadCopy);
                try {
                  cloudMetadata = await CloudAttachmentService().upload(
                    sourcePath: temporary.path, recipientId: peerId,
                    attachmentId: attachmentId, name: name, kind: kind,
                  );
                } finally {
                  if (await temporary.exists()) await temporary.delete();
                }
              }
              if (expiry != null) cloudMetadata['expires_at'] = expiry;
              pending.remove('_upload_key');
              pending['_pending_cloud_metadata'] = Map<String, dynamic>.from(cloudMetadata);
              // Save the confirmed remote locator and key before attempting
              // to send the encrypted message envelope.
              await widget.onPersist();
            }
  
            final localMetadata = Map<String, dynamic>.from(pending)
              ..remove('_pending_message_id')
              ..remove('_pending_cloud_metadata')
              ..remove('_upload_copy');
            if (cloudMetadata != null) {
              localMetadata['cloud_metadata'] = Map<String, dynamic>.from(cloudMetadata);
            }
            final encoded = '$_attachmentPrefix${jsonEncode(localMetadata)}';
            final messageIndex = widget.chat.messageIds.indexOf(attachmentId);
            if (messageIndex >= 0 && messageIndex < widget.chat.messages.length) {
              widget.chat.messages[messageIndex] = encoded;
            }
            if (expiry != null) widget.chat.messageMetadata[attachmentId] = {'expires_at': expiry};
            if (peerId != null) widget.chat.deliveryStatuses[attachmentId] = 'sending';
            widget.chat.preview = '📎 $name';
            await widget.onPersist();
            if (mounted) setState(() {});
  
            if (peerId != null) {
              await transport!.send(
                recipientId: peerId,
                messageId: attachmentId,
                plaintext: '📎 $name',
                metadata: cloudMetadata!,
              );
              widget.chat.deliveryStatuses[attachmentId] = 'sent';
            }
            // Persist the sent message while the attachment is still in the
            // pending queue. If local persistence fails, keep the original
            // selection so the user can retry instead of losing the media.
            await widget.onPersist();
            _pendingAttachments.remove(pending);
            await _discardCompressedUploadCopy(pending);
            sentAttachments++;
            if (mounted) setState(() {});
            widget.onChanged();
            await widget.onPersist();
            if (peerId != null) await transport!.completeMessage(attachmentId);
          } catch (error) {
            if (widget.chat.messageIds.contains(attachmentId)) {
              widget.chat.deliveryStatuses[attachmentId] = 'failed';
            }
            await widget.onPersist();
            _showChatNotice('Attachment not sent: $error. It is paused; use Retry beside the attachment.');
            break;
          }
        }
  
      }
      if (!mounted) return;
      widget.onChanged();
      await widget.onPersist();
      if (sentAttachments > 0) {
        _showChatNotice(peerId != null
            ? '$sentAttachments attachment(s) sent.'
            : '$sentAttachments attachment(s) saved securely on this device.');
      } else if (peerId == null && value.isNotEmpty) {
        _showChatNotice('Saved on this phone only. Add this person by their user ID to enable live messaging.');
      }
      setState(() {});
    } catch (error) {
      if (mounted) {
        final outgoingId = _lastOutgoingMessageId;
        if (outgoingId != null && widget.chat.messageIds.contains(outgoingId) &&
            widget.chat.deliveryStatuses[outgoingId] == 'sending') {
          setState(() => widget.chat.deliveryStatuses[outgoingId] = 'queued');
          await widget.onPersist();
        }
        _showChatNotice('Message queued or not sent: $error. The encrypted outbox will retry automatically.');
      }
    } finally {
      if (mounted) setState(() => _sendingMessage = false);
    }
  }


  /// Native Android attachment delivery. Each item has its own durable state:
  /// local copy -> queued -> sending -> sent/failed. One failure never blocks
  /// the remaining selected attachments, and retries target exactly one item.
  Future<int> _deliverAndroidAttachmentQueue(
    List<Map<String, dynamic>> attachments,
    MessageTransportV2? transport,
    String? peerId,
  ) async {
    var sent = 0;
    for (final pending in List<Map<String, dynamic>>.from(attachments)) {
      final id = pending['_pending_message_id']?.toString().isNotEmpty == true
          ? pending['_pending_message_id'].toString()
          : LiveChatSession.newMessageId();
      pending['_pending_message_id'] = id;
      final name = pending['name']?.toString() ?? 'Attachment';
      final kind = pending['kind']?.toString() ?? 'file';
      if (!AttachmentDeliveryCoordinator.tryAcquire(id)) continue;
      try {
        final existingIndex = widget.chat.messageIds.indexOf(id);
        final localMetadata = Map<String, dynamic>.from(pending)
          ..remove('_pending_message_id')
          ..remove('_pending_cloud_metadata')
          ..remove('_upload_copy');
        if (peerId == null) {
          final encoded = '$_attachmentPrefix${jsonEncode(localMetadata)}';
          if (existingIndex < 0) {
            widget.chat.messages.add(encoded);
            widget.chat.messageIds.add(id);
          } else if (existingIndex < widget.chat.messages.length) {
            widget.chat.messages[existingIndex] = encoded;
          }
          widget.chat.preview = '📎 $name';
          await widget.onPersist();
          _pendingAttachments.remove(pending);
          await _discardCompressedUploadCopy(pending);
          await widget.onPersist();
          sent++;
          continue;
        }

        final expiry = widget.chat.messageMetadata[id]?['expires_at'] as String? ??
            (widget.chat.disappearingAfterSeconds > 0
                ? DateTime.now().toUtc()
                    .add(Duration(seconds: widget.chat.disappearingAfterSeconds))
                    .toIso8601String()
                : null);
        final initialEncoded = '$_attachmentPrefix${jsonEncode(localMetadata)}';
        if (existingIndex < 0) {
          widget.chat.messages.add(initialEncoded);
          widget.chat.messageIds.add(id);
        } else if (existingIndex < widget.chat.messages.length) {
          widget.chat.messages[existingIndex] = initialEncoded;
        }
        if (expiry != null) widget.chat.messageMetadata[id] = {'expires_at': expiry};
        widget.chat.deliveryStatuses[id] = 'sending';
        widget.chat.preview = '📎 $name';
        await widget.onPersist();
        if (mounted) setState(() {});

        Map<String, dynamic>? cloudMetadata =
            pending['_pending_cloud_metadata'] is Map
                ? Map<String, dynamic>.from(
                    pending['_pending_cloud_metadata'] as Map,
                  )
                : null;
        if (cloudMetadata == null) {
          final uploadCopy = pending['_upload_copy'] is Map
              ? Map<String, dynamic>.from(pending['_upload_copy'] as Map)
              : pending;
          final uploadKey = pending['_upload_key']?.toString() ??
              WebCloudAttachmentService.createUploadKey();
          pending['_upload_key'] = uploadKey;
          await widget.onPersist();
          cloudMetadata = await AndroidAttachmentSender.upload(
            attachment: uploadCopy,
            recipientId: peerId,
            messageId: id,
            name: name,
            kind: kind,
            encryptionKey: uploadKey,
          );
          if (expiry != null) cloudMetadata['expires_at'] = expiry;
          // Persist the upload key and storage locator before sending its
          // message envelope. A retry then reuses the same uploaded object.
          pending.remove('_upload_key');
          pending['_pending_cloud_metadata'] =
              Map<String, dynamic>.from(cloudMetadata);
          await widget.onPersist();
        } else if (expiry != null) {
          cloudMetadata['expires_at'] = expiry;
        }

        final deliveredMetadata = Map<String, dynamic>.from(localMetadata)
          ..['cloud_metadata'] = Map<String, dynamic>.from(cloudMetadata);
        final encoded = '$_attachmentPrefix${jsonEncode(deliveredMetadata)}';
        final messageIndex = widget.chat.messageIds.indexOf(id);
        if (messageIndex >= 0 && messageIndex < widget.chat.messages.length) {
          widget.chat.messages[messageIndex] = encoded;
        }
        await widget.onPersist();

        if (transport == null) {
          // The encrypted cloud object and its key/locator are now durable.
          // Keep the message in the pending queue until secure envelope
          // transport is available; never make upload depend on device setup.
          widget.chat.deliveryStatuses[id] = 'queued';
          await widget.onPersist();
          continue;
        }

        await transport.send(
          recipientId: peerId,
          messageId: id,
          plaintext: '📎 $name',
          metadata: cloudMetadata,
        );
        widget.chat.deliveryStatuses[id] = 'sent';
        await widget.onPersist();
        await transport.completeMessage(id);


        _pendingAttachments.remove(pending);
        await _discardCompressedUploadCopy(pending);
        await widget.onPersist();
        sent++;
        widget.onChanged();
        if (mounted) setState(() {});
      } catch (error) {
        widget.chat.deliveryStatuses[id] = 'failed';
        await widget.onPersist();
        _showChatNotice(
          'Attachment "$name" was not sent: $error. It remains saved; use Retry beside it.',
        );
        // Continue with the next item. A failed video must not prevent a
        // selected photo or document from being delivered.
      } finally {
        AttachmentDeliveryCoordinator.release(id);
      }
    }
    return sent;
  }

  Future<void> _retryNativeAttachment(
    Map<String, dynamic> pending,
    String id,
  ) async {
    if (_sendingMessage) return;
    setState(() => _sendingMessage = true);
    try {
      widget.chat.deliveryStatuses[id] = 'queued';
      await widget.onPersist();
      MessageTransportV2? transport;
      final peerId = widget.chat.peerId;
      if (peerId != null) {
        try {
          transport = await widget.onEnsureMessageTransportV2();
        } catch (_) {
          // Retry the durable upload even while secure envelope setup is offline.
          // The item remains queued after upload and the outbox sends it later.
          transport = null;
        }
      }
      await _deliverAndroidAttachmentQueue([pending], transport, peerId);
      widget.onChanged();
      await widget.onPersist();
      if (mounted) setState(() {});
    } catch (error) {
      widget.chat.deliveryStatuses[id] = 'failed';
      await widget.onPersist();
      _showChatNotice('Could not retry attachment: $error. The saved copy is still available.');
    } finally {
      if (mounted) setState(() => _sendingMessage = false);
    }
  }

  String _kindFromName(String name) {
    final extension = name.toLowerCase().split('.').last;
    if (['jpg', 'jpeg', 'png', 'gif', 'webp', 'heic', 'bmp'].contains(extension)) return 'photo';
    if (['mp4', 'mov', 'mkv', 'webm', 'avi', '3gp'].contains(extension)) return 'video';
    if (['mp3', 'm4a', 'aac', 'wav', 'ogg', 'flac', 'opus'].contains(extension)) return 'audio';
    return 'file';
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  Map<String, dynamic>? _attachmentFromMessage(String message) {
    if (!message.startsWith(_attachmentPrefix)) return null;
    try {
      return Map<String, dynamic>.from(jsonDecode(message.substring(_attachmentPrefix.length)) as Map);
    } catch (_) {
      return null;
    }
  }

  Future<bool> _requireMediaPermission(String kind) async {
    if (kIsWeb) return true;
    final permission = switch (kind) {
      'photo' => Permission.photos,
      'video' => Permission.videos,
      'audio' => Permission.audio,
      _ => null,
    };
    if (permission == null) return true;
    var status = await permission.status;
    if (status.isGranted || status.isLimited) return true;
    status = await permission.request();
    if (status.isGranted || status.isLimited) return true;
    if (!mounted) return false;
    final openSettings = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('${kind[0].toUpperCase()}${kind.substring(1)} permission needed'),
        content: Text('Allow Chatter to access your $kind library to choose and send $kind. This feature stays disabled while access is denied.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Open settings')),
        ],
      ),
    );
    if (openSettings == true) await openAppSettings();
    return false;
  }

  Future<Map<String, dynamic>> _saveBrowserAttachment(Uint8List bytes, String name, String kind) async {
    final userId = Supabase.instance.client.auth.currentUser?.id;
    if (userId == null) throw StateError('Sign in before saving attachments.');
    final id = LiveChatSession.newMessageId();
    final vault = await WebAttachmentVault.open(userId: userId);
    await vault.saveBytes(id: id, bytes: bytes);
    return {'id': id, 'web_id': id, 'name': name, 'size': bytes.length, 'kind': kind};
  }

  Future<void> _pickAttachments(FileType type, String kind) async {
    try {
      // file_picker 13 defaults to multiple selection and exposes
      // readAsBytes/readAsByteStream on each PlatformFile.
      final pickedFiles = await FilePicker.pickFiles(type: type);
      if (pickedFiles.isEmpty || !mounted) return;
      var added = 0;
      for (final picked in pickedFiles) {
        Uint8List? browserBytes;
        var pickedSize = 0;
        if (kIsWeb) {
          browserBytes = await picked.readAsBytes();
          pickedSize = browserBytes.length;
        } else {
          pickedSize = await picked.length() ?? 0;
        }
        if (pickedSize < 1) {
          throw StateError('The selected file size could not be determined. Choose it again.');
        }

        var attachmentKind = kind;
        if (kind == 'file') {
          final detectedKind = _kindFromName(picked.name);
          if (detectedKind == 'photo' || detectedKind == 'video' || detectedKind == 'audio') {
            attachmentKind = detectedKind;
          }
        }
        if (pickedSize >= videoUploadLimitBytes && attachmentKind != 'video') {
          _showChatNotice('File size is too large. Please choose a smaller video.');
          continue;
        }
        // Oversized videos must reach the compression path below. Applying
        // the raw Storage limit here caused the picker to reject the original
        // before it could create an upload-sized copy. Non-video files remain
        // subject to the normal encrypted upload limit.
        if (pickedSize > CloudAttachmentService.maxBytes && attachmentKind != 'video') {
          _showChatNotice('File size is too large. Please choose a smaller video.');
          continue;
        }

        final local = kIsWeb
            ? await _saveBrowserAttachment(browserBytes!, picked.name, attachmentKind)
            : await AttachmentVault.saveStream(
                sourceStream: picked.readAsByteStream(),
                fileName: picked.name,
                originalSize: pickedSize,
                kind: attachmentKind,
              );

        if (attachmentKind == 'video' && pickedSize >= videoUploadLimitBytes) {
          try {
            final compressed = kIsWeb
                ? await compressVideoBytes(browserBytes!, picked.name)
                : await _compressNativePickedVideo(local);
            if (compressed.isEmpty || compressed.length >= videoUploadLimitBytes) {
              throw StateError('Compression failed.');
            }
            final uploadCopy = kIsWeb
                ? await _saveBrowserAttachment(compressed, picked.name, 'video')
                : await AttachmentVault.saveStream(
                    sourceStream: Stream<List<int>>.value(compressed),
                    fileName: picked.name,
                    originalSize: compressed.length,
                    kind: 'video',
                  );
            local['_upload_copy'] = uploadCopy;
          } catch (error) {
            // The original has already been saved into the local vault. If
            // compression fails, remove that unqueued copy instead of leaving
            // an orphan that can consume storage or confuse later recovery.
            try {
              if (kIsWeb) {
                final userId = Supabase.instance.client.auth.currentUser?.id;
                final localId = local['web_id']?.toString() ?? local['id']?.toString();
                if (userId != null && localId != null && localId.isNotEmpty) {
                  await (await WebAttachmentVault.open(userId: userId)).delete(localId);
                }
              } else {
                await AttachmentVault.deleteStoredAttachment(local);
              }
              await _discardCompressedUploadCopy(local);
            } catch (cleanupError) {
              debugPrint('Could not clean up rejected oversized video: $cleanupError');
            }
            debugPrint('Oversized video compression failed: $error');
            _showChatNotice('This video could not be compressed for sending. The original was kept out of the send queue.');
            continue;
          }
        }

        _pendingAttachments.add(local);
        await widget.onPersist();
        added++;
      }
      if (!mounted) return;
      setState(() {});
      if (added > 0) {
        _showChatNotice('$added file(s) selected. Review the selection, then press Send.');
      }
    } catch (error, stackTrace) {
      debugPrint('Attachment selection failed: $error\n$stackTrace');
      if (mounted) {
        setState(() {});
        _showChatNotice('Could not select file: $error');
      }
    }
  }

  Future<Uint8List> _compressNativePickedVideo(Map<String, dynamic> local) async {
    final originalTemporary = await AttachmentVault.decryptToTemporary(local);
    try {
      return await compressVideoPath(originalTemporary.path);
    } finally {
      if (await originalTemporary.exists()) await originalTemporary.delete();
    }
  }

  Future<void> _downloadAttachment(Map<String, dynamic> attachment) async {
    File? temporary;
    try {
      final kind = attachment['kind'] as String? ?? 'file';
      final name = attachment['name'] as String? ?? 'attachment';
      if (kIsWeb) {
        final userId = Supabase.instance.client.auth.currentUser?.id;
        if (userId == null) throw StateError('Sign in to access this attachment.');
        final id = attachment['web_id'] as String? ?? attachment['id'] as String?;
        if (id == null || id.isEmpty) throw StateError('This browser attachment has no local storage identifier.');
        final bytes = await (await WebAttachmentVault.open(userId: userId)).readBytes(id);
        final mimeType = switch (kind) {
          'photo' => 'image/*',
          'video' => 'video/*',
          'audio' => 'audio/*',
          _ => 'application/octet-stream',
        };
        await exportBytes(name: name, mimeType: mimeType, bytes: bytes);
        if (mounted) _showChatNotice('Attachment download started.');
        return;
      }
      temporary = await AttachmentVault.decryptToTemporary(attachment);
      if (Platform.isIOS) {
        if (kind == 'photo') {
          await Gal.putImage(temporary.path);
          if (!mounted) return;
          _showChatNotice('Saved to Photos.');
        } else if (kind == 'video') {
          await Gal.putVideo(temporary.path);
          if (!mounted) return;
          _showChatNotice('Saved to Photos.');
        } else {
          await SharePlus.instance.share(ShareParams(files: [XFile(temporary.path, name: name)], subject: name));
        }
        return;
      }
      await MediaStore.ensureInitialized();
      final mediaStore = MediaStore();
      final dirType = kind == 'photo' ? DirType.photo : kind == 'video' ? DirType.video : kind == 'audio' ? DirType.audio : DirType.download;
      final dirName = kind == 'photo' ? DirName.pictures : kind == 'video' ? DirName.movies : kind == 'audio' ? DirName.music : DirName.download;
      final saved = await mediaStore.saveFile(tempFilePath: temporary.path, dirType: dirType, dirName: dirName, relativePath: 'Mickey Chatbox');
      if (!mounted) return;
      if (saved == null || !saved.isSuccessful) throw StateError('Android could not save this attachment.');
      final folder = kind == 'photo' ? 'Pictures' : kind == 'video' ? 'Movies' : kind == 'audio' ? 'Music' : 'Downloads';
      _showChatNotice('Saved to $folder/Mickey Chatbox/${saved.name}');
    } catch (error) {
      if (!mounted) return;
      _showChatNotice('Could not download attachment: $error');
    } finally {
      if (temporary != null) { try { if (await temporary.exists()) await temporary.delete(); } catch (_) {} }
    }
  }

  Future<void> _forwardAttachment(Map<String, dynamic> attachment) async {
    final targets = widget.availableChats.where((item) => item.peerId != null && item.peerId != widget.chat.peerId).toList();
    if (targets.isEmpty) {
      _showChatNotice('Add another Mickey Chatbox contact before forwarding.');
      return;
    }
    final target = await showModalBottomSheet<_Chat>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('Forward to Mickey Chatbox contact')),
            ...targets.map((item) => ListTile(
              leading: const CircleAvatar(child: Icon(Icons.person_outline)),
              title: Text(item.displayName),
              onTap: () => Navigator.pop(sheetContext, item),
            )),
          ],
        ),
      ),
    );
    if (target == null || !mounted) return;
    File? temporary;
    File? compressedTemporary;
    Uint8List? browserBytes;
    Uint8List? compressedBytes;
    String? forwardedMessageId;
    try {
      final name = attachment['name'] as String? ?? 'Attachment';
      final kind = attachment['kind'] as String? ?? 'file';
      if (kIsWeb) {
        final userId = Supabase.instance.client.auth.currentUser?.id;
        final sourceId = attachment['web_id'] as String? ?? attachment['id'] as String?;
        if (userId == null || sourceId == null || sourceId.isEmpty) {
          throw StateError('This browser attachment is unavailable for forwarding.');
        }
        browserBytes = await (await WebAttachmentVault.open(userId: userId)).readBytes(sourceId);
      } else {
        temporary = await AttachmentVault.decryptToTemporary(attachment);
      }
      final originalSize = kIsWeb ? browserBytes!.length : await temporary!.length();
      if (originalSize >= videoUploadLimitBytes && kind != 'video') {
        _showChatNotice('File size is too large. Please choose a smaller video.');
        return;
      }
      if (kind == 'video' && originalSize >= videoUploadLimitBytes) {
        try {
          compressedBytes = kIsWeb
              ? await compressVideoBytes(browserBytes!, name)
              : await compressVideoPath(temporary!.path);
          if (compressedBytes.isEmpty || compressedBytes.length >= videoUploadLimitBytes) {
            throw StateError('Compression failed.');
          }
        } catch (_) {
          _showChatNotice('File size is too large. Please choose a smaller video.');
          return;
        }
        if (!kIsWeb) {
          final directory = await getTemporaryDirectory();
          compressedTemporary = File('${directory.path}/mickey-forward-${DateTime.now().microsecondsSinceEpoch}.mp4');
          await compressedTemporary!.writeAsBytes(compressedBytes!, flush: true);
        }
      }
      final peerId = target.peerId!;
      final id = LiveChatSession.newMessageId();
      forwardedMessageId = id;
      final forwardUploadKey = !kIsWeb && Platform.isAndroid
          ? WebCloudAttachmentService.createUploadKey()
          : null;
      final cloudMetadata = kIsWeb
          ? await CloudAttachmentService().uploadBytes(
              bytes: compressedBytes ?? browserBytes!, recipientId: peerId, attachmentId: id, name: name, kind: kind,
            )
          : Platform.isAndroid
              ? await AndroidAttachmentSender.upload(
                  attachment: compressedTemporary != null
                      ? <String, dynamic>{
                          'source_path': compressedTemporary!.path,
                          'size': await compressedTemporary!.length(),
                          'name': name,
                          'kind': kind,
                        }
                      : attachment,
                  recipientId: peerId,
                  messageId: id,
                  name: name,
                  kind: kind,
                  encryptionKey: forwardUploadKey!,
                )
              : await CloudAttachmentService().upload(
                  sourcePath: compressedTemporary?.path ?? temporary!.path,
                  recipientId: peerId,
                  attachmentId: id,
                  name: name,
                  kind: kind,
                );

      // Reuse the existing local attachment reference. Forwarding must not
      // duplicate the media bytes or depend on network success to retain it.
      final localCopy = Map<String, dynamic>.from(attachment)
        ..['cloud_metadata'] = Map<String, dynamic>.from(cloudMetadata);
      target.messages.add('$_attachmentPrefix${jsonEncode(localCopy)}');
      target.messageIds.add(id);
      target.deliveryStatuses[id] = 'sending';
      target.preview = '📎 $name';
      widget.onChanged();
      await widget.onPersist();

      final transport = await widget.onEnsureMessageTransportV2();
      await transport.send(
        recipientId: peerId,
        messageId: id,
        plaintext: '📎 $name',
        metadata: cloudMetadata,
      );
      target.deliveryStatuses[id] = 'sent';
      await widget.onPersist();
      await transport.completeMessage(id);
      if (mounted) _showChatNotice('Forwarded to ${target.displayName}. Delivery will complete when their app reconnects.');
    } catch (error) {
      // If the target copy was already persisted, keep it visible and retryable.
      if (forwardedMessageId != null && target.messageIds.contains(forwardedMessageId)) {
        target.deliveryStatuses[forwardedMessageId!] = 'failed';
        await widget.onPersist();
      }
      if (mounted) _showChatNotice('Could not forward attachment: $error. The saved copy remains available to retry.');
    } finally {
      if (temporary != null) { try { if (await temporary.exists()) await temporary.delete(); } catch (_) {} }
      if (compressedTemporary != null) { try { if (await compressedTemporary.exists()) await compressedTemporary.delete(); } catch (_) {} }
    }
  }

  Future<void> _shareAttachment(Map<String, dynamic> attachment) async {
    File? temporary;
    try {
      final name = attachment['name'] as String? ?? 'attachment';
      if (kIsWeb) {
        final userId = Supabase.instance.client.auth.currentUser?.id;
        if (userId == null) throw StateError('Sign in to access this attachment.');
        final id = attachment['web_id'] as String? ?? attachment['id'] as String?;
        if (id == null || id.isEmpty) throw StateError('This browser attachment has no local storage identifier.');
        final bytes = await (await WebAttachmentVault.open(userId: userId)).readBytes(id);
        final extension = name.toLowerCase().split('.').last;
        final mimeType = switch (extension) {
          'jpg' || 'jpeg' => 'image/jpeg',
          'png' => 'image/png',
          'gif' => 'image/gif',
          'webp' => 'image/webp',
          'mp4' => 'video/mp4',
          'mov' => 'video/quicktime',
          'webm' => 'video/webm',
          'mp3' => 'audio/mpeg',
          'm4a' => 'audio/mp4',
          'wav' => 'audio/wav',
          'pdf' => 'application/pdf',
          _ => 'application/octet-stream',
        };
        await SharePlus.instance.share(ShareParams(
          files: [XFile.fromData(bytes, name: name, mimeType: mimeType)],
          subject: name,
        ));
        return;
      }
      temporary = await AttachmentVault.decryptToTemporary(attachment);
      await SharePlus.instance.share(ShareParams(
        files: [XFile(temporary.path, name: name)],
        subject: name,
      ));
    } catch (error) {
      if (!mounted) return;
      _showChatNotice('Could not open attachment: $error');
    } finally {
      if (temporary != null) { try { if (await temporary.exists()) await temporary.delete(); } catch (_) {} }
    }
  }

  Widget _messageContent(String message) {
    final attachment = _attachmentFromMessage(message);
    if (attachment == null) {
      return _FormattedMessage(
        message: message,
        onCopyCode: (code) async {
          await Clipboard.setData(ClipboardData(text: code));
        },
      );
    }
    final kind = attachment['kind'] as String? ?? 'file';
    final downloadState = attachment['download_state']?.toString();
    if (downloadState == 'downloading' || downloadState == 'failed') {
      final icon = kind == 'photo'
          ? Icons.image_outlined
          : kind == 'video'
              ? Icons.videocam_outlined
              : Icons.insert_drive_file_outlined;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 28),
          const SizedBox(width: 10),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  attachment['name'] as String? ?? 'Attachment',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                Text(
                  downloadState == 'failed'
                      ? 'Download failed. Chatter will retry automatically.'
                      : 'Downloading attachment…',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ],
      );
    }
    if (kind == 'photo' || kind == 'video') {
      return _AttachmentMediaPreview(
        attachment: attachment,
        onOpen: () => _shareAttachment(attachment),
        onDownload: () => _downloadAttachment(attachment),
        onForward: () => _forwardAttachment(attachment),
      );
    }
    final icon = switch (kind) {
      'photo' => Icons.image_outlined,
      'video' => Icons.videocam_outlined,
      'audio' => Icons.audiotrack_rounded,
      _ => Icons.insert_drive_file_outlined,
    };
    final actionStyle = IconButton.styleFrom(backgroundColor: Colors.transparent, foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant);
    return Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.center, children: [
      Column(mainAxisSize: MainAxisSize.min, children: [
        IconButton(tooltip: 'Share attachment', style: actionStyle, constraints: const BoxConstraints.tightFor(width: 40, height: 40), padding: EdgeInsets.zero, onPressed: () => _shareAttachment(attachment), icon: const Icon(Icons.share_outlined)),
        IconButton(tooltip: 'Download attachment', style: actionStyle, constraints: const BoxConstraints.tightFor(width: 40, height: 40), padding: EdgeInsets.zero, onPressed: () => _downloadAttachment(attachment), icon: const Icon(Icons.download_outlined)),
        IconButton(tooltip: 'Forward attachment', style: actionStyle, constraints: const BoxConstraints.tightFor(width: 40, height: 40), padding: EdgeInsets.zero, onPressed: () => _forwardAttachment(attachment), icon: const Icon(Icons.forward_to_inbox_outlined)),
      ]),
      const SizedBox(width: 8),
      Flexible(child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 27),
        const SizedBox(width: 10),
        Flexible(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(attachment['name'] as String? ?? 'Attachment', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 3),
          Text('${_formatBytes((attachment['size'] as num?)?.toInt() ?? 0)} · Original file', style: Theme.of(context).textTheme.bodySmall),
        ])),
      ])),
    ]);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    resizeToAvoidBottomInset: true,
    appBar: AppBar(
      titleSpacing: 0,
      title: Row(
        children: [
          CircleAvatar(
            radius: 19,
            backgroundImage: _peerAvatarUrl == null || _peerAvatarUrl!.isEmpty
                ? null
                : NetworkImage(_peerAvatarUrl!),
            child: _peerAvatarUrl == null || _peerAvatarUrl!.isEmpty
                ? Text((widget.chat.displayName.trim().isEmpty ? '?' : widget.chat.displayName.trim().characters.first).toUpperCase())
                : null,
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.chat.nickname.trim().isNotEmpty ? widget.chat.displayName : (_peerProfileName ?? widget.chat.displayName),
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Text(
                  _peerTyping ? 'Typing…' : _liveStatus,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              ],
            ),
          ),
        ],
      ),
      actions: [
        IconButton(tooltip: 'Audio call', onPressed: widget.chat.peerId == null ? null : () => _startCall('audio'), icon: const Icon(Icons.call_outlined)),
        IconButton(tooltip: 'Video call', onPressed: widget.chat.peerId == null ? null : () => _startCall('video'), icon: const Icon(Icons.videocam_outlined)),
        IconButton(tooltip: 'Search messages', onPressed: widget.chat.messages.isEmpty ? null : _searchMessages, icon: const Icon(Icons.search)),
        PopupMenuButton<String>(
          tooltip: 'Chat options',
          onSelected: (value) {
            if (value == 'nickname') _setNickname();
            if (value == 'details') _showConversationDetails();
            if (value == 'expiry') _setDisappearingMessages();
            if (value == 'block') _blockContact();
            if (value == 'unblock') _unblockContact();
            if (value == 'report') _reportContact();
          },
          itemBuilder: (context) => [
            const PopupMenuItem<String>(value: 'nickname', child: Text('Set nickname')),
            const PopupMenuItem<String>(value: 'details', child: Text('Conversation details')),
            const PopupMenuItem<String>(value: 'expiry', child: Text('Disappearing messages')),
            if (_blockedByMe) const PopupMenuItem<String>(value: 'unblock', child: Text('Unblock contact'))
            else const PopupMenuItem<String>(value: 'block', child: Text('Block contact')),
            const PopupMenuItem<String>(value: 'report', child: Text('Report contact')),
          ],
        ),
      ],
    ),
    body: Column(children: [
      Expanded(
        child: CustomPaint(
          painter: _MickeyChatWallpaperPainter(
            color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.045),
          ),
          child: widget.chat.messages.isEmpty
            ? const _EmptyState(icon: Icons.mark_chat_unread_outlined, title: 'Say hello', message: 'Start a conversation. Live messaging is being prepared for this test release.')
            : Column(children: [
                if (_messageSearchQuery.isNotEmpty)
                  Material(color: Theme.of(context).colorScheme.secondaryContainer, child: ListTile(
                    dense: true,
                    title: Text('${_visibleMessages.length} matching message${_visibleMessages.length == 1 ? '' : 's'}'),
                    subtitle: Text('Search: $_messageSearchQuery', maxLines: 1, overflow: TextOverflow.ellipsis),
                    trailing: IconButton(tooltip: 'Clear search', onPressed: () => setState(() => _messageSearchQuery = ''), icon: const Icon(Icons.close)),
                  )),
                Expanded(child: _visibleMessages.isEmpty
                    ? const Center(child: Text('No messages match this search.'))
                    : ListView.builder(
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                physics: const ClampingScrollPhysics(),
                padding: const EdgeInsets.all(16),
                itemCount: _visibleMessages.length,
                itemBuilder: (context, index) {
                  final message = _visibleMessages[index];
                  final originalIndex = widget.chat.messages.indexOf(message);
                  final messageId = originalIndex >= 0 && originalIndex < widget.chat.messageIds.length ? widget.chat.messageIds[originalIndex] : null;
                  final delivery = messageId == null ? null : widget.chat.deliveryStatuses[messageId];
                  final messageExtras = messageId == null ? null : widget.chat.messageMetadata[messageId];
                  final incoming = message.startsWith(_incomingPrefix);
                  final visibleMessage = incoming ? message.substring(_incomingPrefix.length) : message;
                  return Dismissible(
                    key: ValueKey<String>('message-$index-${message.hashCode}'),
                    direction: DismissDirection.endToStart,
                    dismissThresholds: const {DismissDirection.endToStart: 0.82},
                    confirmDismiss: (_) async => await showDialog<bool>(
                      context: context,
                      builder: (dialogContext) => AlertDialog(
                        title: const Text('Delete this message?'),
                        content: const Text('This removes the message from this device only.'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
                          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Delete')),
                        ],
                      ),
                    ) ?? false,
                    background: Container(
                      alignment: Alignment.centerRight,
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.only(right: 20),
                      decoration: BoxDecoration(color: Theme.of(context).colorScheme.errorContainer, borderRadius: BorderRadius.circular(18)),
                      child: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.onErrorContainer),
                    ),
                    onDismissed: (_) {
                      final originalIndex = widget.chat.messages.indexOf(message);
                      if (originalIndex < 0) return;
                      final removed = widget.chat.messages.removeAt(originalIndex);
                      final removedAttachment = _attachmentFromMessage(removed);
                      final removedId = originalIndex < widget.chat.messageIds.length
                          ? widget.chat.messageIds.removeAt(originalIndex)
                          : LiveChatSession.newMessageId();
                      Map<String, dynamic>? removedPendingAttachment;
                      for (final pending in _pendingAttachments) {
                        if (pending['_pending_message_id']?.toString() == removedId) {
                          removedPendingAttachment = pending;
                          break;
                        }
                      }
                      if (removedPendingAttachment != null) {
                        _pendingAttachments.remove(removedPendingAttachment);
                      }
                      final removedDelivery = widget.chat.deliveryStatuses.remove(removedId);
                      final removedMetadata = widget.chat.messageMetadata.remove(removedId);
                      final oldPreview = widget.chat.preview;
                      widget.chat.preview = widget.chat.messages.isEmpty ? 'Start a conversation' : widget.chat.messages.last;
                      widget.onChanged();
                      widget.onPersist();
                      ScaffoldMessenger.of(context).hideCurrentSnackBar();
                      final deletionNotice = ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                        content: const Text('Message deleted from this device.'),
                        action: SnackBarAction(label: 'Undo', onPressed: () {
                          final restoreIndex = originalIndex.clamp(0, widget.chat.messages.length).toInt();
                          widget.chat.messages.insert(restoreIndex, removed);
                          widget.chat.messageIds.insert(restoreIndex.clamp(0, widget.chat.messageIds.length).toInt(), removedId);
                          if (removedDelivery != null) widget.chat.deliveryStatuses[removedId] = removedDelivery;
                          if (removedPendingAttachment != null &&
                              !_pendingAttachments.contains(removedPendingAttachment)) {
                            _pendingAttachments.add(removedPendingAttachment);
                          }
                          if (removedMetadata != null) widget.chat.messageMetadata[removedId] = removedMetadata;
                          widget.chat.preview = widget.chat.messages.isEmpty ? oldPreview : widget.chat.messages.last;
                          widget.onChanged();
                          widget.onPersist();
                          if (mounted) setState(() {});
                        }),
                      ));
                      deletionNotice.closed.then((reason) {
                        if (reason != SnackBarClosedReason.action && removedAttachment != null) {
                          unawaited(AttachmentPreviewCache.instance.evict(removedAttachment));
                          unawaited(AttachmentVault.deleteStoredAttachment(removedAttachment).catchError((_) {}));
                        }
                      });
                      setState(() {});
                    },
                    child: GestureDetector(
                      onLongPress: () => _messageActions(widget.chat.messages.indexOf(message), message),
                      child: Align(
                        alignment: incoming ? Alignment.centerLeft : Alignment.centerRight,
                        child: Column(
                          crossAxisAlignment: incoming ? CrossAxisAlignment.start : CrossAxisAlignment.end,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Padding(
                              padding: EdgeInsets.only(
                                left: incoming ? 5 : 0,
                                right: incoming ? 0 : 5,
                                bottom: 2,
                              ),
                              child: Text(
                                incoming ? widget.chat.displayName : 'You',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            Container(
                              margin: const EdgeInsets.only(bottom: 2),
                              padding: _attachmentFromMessage(visibleMessage) != null ? EdgeInsets.zero : const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
                              constraints: BoxConstraints(maxWidth: _attachmentFromMessage(visibleMessage) != null ? 420 : 300),
                              decoration: _attachmentFromMessage(visibleMessage) != null ? null : BoxDecoration(color: incoming ? (Theme.of(context).brightness == Brightness.dark ? const Color(0xFF30343D) : const Color(0xFFE4E6EB)) : Theme.of(context).colorScheme.primary, borderRadius: BorderRadius.only(topLeft: const Radius.circular(18), topRight: const Radius.circular(18), bottomLeft: Radius.circular(incoming ? 4 : 18), bottomRight: Radius.circular(incoming ? 18 : 4))),
                              child: Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
                                if (messageExtras?['reply_preview'] is String) Container(alignment: Alignment.centerLeft, margin: const EdgeInsets.only(bottom: 6), padding: const EdgeInsets.all(7), decoration: BoxDecoration(color: Theme.of(context).colorScheme.surface.withValues(alpha: .65), borderRadius: BorderRadius.circular(8)), child: Text('Replying to: ${messageExtras!['reply_preview']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.labelSmall)),
                                DefaultTextStyle(style: TextStyle(color: incoming || _attachmentFromMessage(visibleMessage) != null ? Theme.of(context).colorScheme.onSurface : Colors.white, fontSize: 15), child: incoming && widget.autoTranslate && _attachmentFromMessage(visibleMessage) == null ? _TranslatedIncomingMessage(original: visibleMessage, targetLanguage: widget.preferredLanguage) : _messageContent(visibleMessage)),
                                if ((messageExtras?['reactions'] as List? ?? const []).isNotEmpty) Wrap(spacing: 4, children: (messageExtras!['reactions'] as List).map((item) => Map<String, dynamic>.from(item as Map)).map((reaction) => Chip(label: Text(reaction['emoji'] as String? ?? ''), visualDensity: VisualDensity.compact, padding: EdgeInsets.zero)).toList()),
                              ]),
                            ),
                            if (!incoming && delivery != null) Padding(padding: const EdgeInsets.only(right: 5, top: 8), child: _MickeyReceipt(status: delivery, color: Theme.of(context).colorScheme.onSurfaceVariant)),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              )),
            ]),
        ),
      ),
      if (_replyingTo != null) Material(color: Theme.of(context).colorScheme.secondaryContainer, child: ListTile(dense: true, title: const Text('Replying to'), subtitle: Text(_replyingTo!['text'] as String? ?? '', maxLines: 1, overflow: TextOverflow.ellipsis), trailing: IconButton(tooltip: 'Cancel reply', onPressed: () => setState(() => _replyingTo = null), icon: const Icon(Icons.close)))),
      SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_pendingAttachments.isNotEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: _pendingAttachments.map((item) {
                    final id = item['_pending_message_id']?.toString();
                    final failed = id != null && widget.chat.deliveryStatuses[id] == 'failed';
                    return Row(mainAxisSize: MainAxisSize.min, children: [
                      Chip(
                        avatar: Icon(
                          (item['kind'] == 'photo') ? Icons.image_outlined
                              : (item['kind'] == 'video') ? Icons.videocam_outlined
                              : Icons.attach_file,
                          size: 18,
                        ),
                        label: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 150),
                          child: Text('${item['name'] as String? ?? 'Attachment'}${failed ? ' · Failed' : ''}', overflow: TextOverflow.ellipsis),
                        ),
                        onDeleted: () async {
                          _pendingAttachments.remove(item);
                          if (id != null) {
                            final messageIndex = widget.chat.messageIds.indexOf(id);
                            if (messageIndex >= 0) {
                              widget.chat.messageIds.removeAt(messageIndex);
                              if (messageIndex < widget.chat.messages.length) widget.chat.messages.removeAt(messageIndex);
                            }
                            widget.chat.deliveryStatuses.remove(id);
                            widget.chat.messageMetadata.remove(id);
                          }
                          widget.chat.preview = widget.chat.messages.isEmpty ? 'Start a conversation' : widget.chat.messages.last;
                          try { await AttachmentVault.deleteStoredAttachment(item); } catch (_) {}
                          widget.onChanged();
                          await widget.onPersist();
                          if (mounted) setState(() {});
                        },
                      ),
                      if (failed && id != null)
                        IconButton(
                          tooltip: 'Retry attachment',
                          visualDensity: VisualDensity.compact,
                          onPressed: _sendingMessage ? null : () async {
                            if (!kIsWeb && Platform.isAndroid) {
                              await _retryNativeAttachment(item, id);
                            } else {
                              // Preserve the existing iOS and web retry flow.
                              widget.chat.deliveryStatuses[id] = 'queued';
                              await widget.onPersist();
                              if (!mounted) return;
                              setState(() {});
                              await _send();
                            }
                          },
                          icon: const Icon(Icons.refresh_rounded),
                        ),
                    ]);
                  }).toList(),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: Row(children: [
            PopupMenuButton<String>(
              tooltip: 'Attach original file',
              icon: const Icon(Icons.add_circle_outline_rounded),
              onSelected: (value) {
                switch (value) {
                  case 'photo':
                    _pickAttachments(FileType.image, 'photo');
                    break;
                  case 'video':
                    _pickAttachments(FileType.video, 'video');
                    break;
                  case 'audio':
                    _pickAttachments(FileType.audio, 'audio');
                    break;
                  case 'file':
                    _pickAttachments(FileType.any, 'file');
                    break;
                }
              },
              itemBuilder: (context) => const [
                PopupMenuItem(value: 'photo', child: ListTile(leading: Icon(Icons.photo_outlined), title: Text('Photos'), dense: true)),
                PopupMenuItem(value: 'video', child: ListTile(leading: Icon(Icons.video_library_outlined), title: Text('Videos'), dense: true)),
                PopupMenuItem(value: 'audio', child: ListTile(leading: Icon(Icons.audio_file_outlined), title: Text('Audio'), dense: true)),
                PopupMenuItem(value: 'file', child: ListTile(leading: Icon(Icons.attach_file), title: Text('Files'), dense: true)),
              ],
            ),
            IconButton(tooltip: 'Choose emoji', onPressed: _showEmojiPicker, icon: Icon(Icons.emoji_emotions_outlined, color: Theme.of(context).colorScheme.primary)),
            Expanded(child: TextField(controller: _message, minLines: 1, maxLines: 6, keyboardType: TextInputType.multiline, textInputAction: TextInputAction.newline, onSubmitted: (_) async => _send(), onChanged: (value) { widget.chat.draft = value; widget.onPersist(); final session = _liveSession; if (session != null) unawaited(session.sendTyping(active: value.trim().isNotEmpty)); }, decoration: const InputDecoration(hintText: 'Aa', isDense: true, contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 12)))),
            const SizedBox(width: 8),
            IconButton.filled(key: const ValueKey('send-message'), tooltip: _sendingMessage ? 'Sending message…' : 'Send message', onPressed: _sendingMessage ? null : _send, icon: _sendingMessage ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.send_rounded)),
              ]),
            ),
          ],
        ),
      ),
    ]),
  );
}



class _TranslatedIncomingMessage extends StatefulWidget {
  const _TranslatedIncomingMessage({required this.original, required this.targetLanguage});
  final String original;
  final String targetLanguage;
  @override
  State<_TranslatedIncomingMessage> createState() => _TranslatedIncomingMessageState();
}

class _TranslatedIncomingMessageState extends State<_TranslatedIncomingMessage> {
  late Future<MessageTranslation?> _translation;
  bool _showOriginal = false;

  @override
  void initState() {
    super.initState();
    _translation = MessageTranslationService.instance.translate(widget.original, widget.targetLanguage);
  }

  @override
  void didUpdateWidget(covariant _TranslatedIncomingMessage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.original != widget.original || oldWidget.targetLanguage != widget.targetLanguage) {
      _showOriginal = false;
      _translation = MessageTranslationService.instance.translate(widget.original, widget.targetLanguage);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<MessageTranslation?>(
    future: _translation,
    builder: (context, snapshot) {
      final result = snapshot.data;
      if (snapshot.connectionState != ConnectionState.done) {
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _FormattedMessage(message: widget.original, onCopyCode: (code) => Clipboard.setData(ClipboardData(text: code))),
          const SizedBox(height: 5),
          Text('Translating on this device…', style: Theme.of(context).textTheme.labelSmall),
        ]);
      }
      if (snapshot.hasError || result == null) return _FormattedMessage(message: widget.original, onCopyCode: (code) => Clipboard.setData(ClipboardData(text: code)));
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _FormattedMessage(message: _showOriginal ? widget.original : result.text, onCopyCode: (code) => Clipboard.setData(ClipboardData(text: code))),
        const SizedBox(height: 3),
        Text('Translated from ${result.sourceLanguage}', style: Theme.of(context).textTheme.labelSmall),
        Align(alignment: Alignment.centerLeft, child: TextButton(
          style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(0, 28), tapTargetSize: MaterialTapTargetSize.shrinkWrap),
          onPressed: () => setState(() => _showOriginal = !_showOriginal),
          child: Text(_showOriginal ? 'See translation' : 'See original'),
        )),
      ]);
    },
  );
}

/// Renders fenced code separately from prose so indentation and line breaks
/// remain intact. Each code block gets its own copy action directly below it.
class _FormattedMessage extends StatefulWidget {
  const _FormattedMessage({required this.message, required this.onCopyCode});
  final String message;
  final Future<void> Function(String) onCopyCode;

  @override
  State<_FormattedMessage> createState() => _FormattedMessageState();
}

class _FormattedMessageState extends State<_FormattedMessage> {
  static final RegExp _fencedCode = RegExp(r'```([^\n`]*)\n([\s\S]*?)(?:```|$)');
  final Set<int> _copiedBlocks = <int>{};

  @override
  Widget build(BuildContext context) {
    final normalized = widget.message.replaceAll('\r\n', '\n');
    final matches = _fencedCode.allMatches(normalized).toList();
    if (matches.isEmpty) return Text(widget.message);
    final children = <Widget>[];
    var cursor = 0;
    for (final match in matches) {
      if (match.start > cursor) {
        final prose = normalized.substring(cursor, match.start);
        if (prose.isNotEmpty) {
          children.add(Text(prose));
          children.add(const SizedBox(height: 8));
        }
      }
      final language = (match.group(1) ?? '').trim();
      final code = (match.group(2) ?? '').trimRight();
      final colors = Theme.of(context).colorScheme;
      children.add(Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: colors.outlineVariant),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (language.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 9, 12, 0),
                child: Text(language, style: TextStyle(
                  color: colors.onSurfaceVariant, fontSize: 11,
                  fontWeight: FontWeight.w700, letterSpacing: 0.5,
                )),
              ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.all(12),
              child: SelectableText(code, style: TextStyle(
                color: colors.onSurface, fontFamily: 'monospace',
                fontSize: 13, height: 1.45,
              )),
            ),
          ],
        ),
      ));
      final blockId = match.start;
      final copied = _copiedBlocks.contains(blockId);
      children.add(Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          key: ValueKey<String>('copy-code-$blockId'),
          onPressed: copied ? null : () async {
            try {
              await widget.onCopyCode(code);
              if (mounted) setState(() => _copiedBlocks.add(blockId));
            } catch (_) {
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Could not copy code.')),
              );
            }
          },
          icon: Icon(copied ? Icons.check_rounded : Icons.copy_rounded, size: 16),
          label: Text(copied ? 'Code copied.' : 'Copy code'),
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          ),
        ),
      ));
      cursor = match.end;
    }
    if (cursor < normalized.length) {
      children.add(Text(normalized.substring(cursor)));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }
}
class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.icon, required this.title, required this.message, this.action});
  final IconData icon;
  final String title;
  final String message;
  final Widget? action;
  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 76, height: 76,
            decoration: BoxDecoration(color: Theme.of(context).colorScheme.primaryContainer, borderRadius: BorderRadius.circular(24)),
            child: Icon(icon, size: 34, color: Theme.of(context).colorScheme.onPrimaryContainer),
          ),
          const SizedBox(height: 22),
          Text(title, textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 9),
          Text(message, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant, height: 1.45)),
          if (action != null) ...[const SizedBox(height: 22), action!],
        ]),
      ),
    ),
  );
}

/// Compact Mickey-head receipt shared in scale and geometry with the web client.
class _MickeyReceipt extends StatelessWidget {
  const _MickeyReceipt({required this.status, required this.color});
  final String status;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final normalized = status.toLowerCase();
    final label = normalized == 'read' ? 'Seen' :
        normalized == 'delivered' ? 'Delivered' :
        normalized == 'failed' ? 'Failed' :
        normalized == 'sending' ? 'Sending' : 'Sent';
    if (normalized == 'failed') {
      return Tooltip(message: label, child: Icon(Icons.warning_amber_rounded, size: 13, color: Theme.of(context).colorScheme.error));
    }
    if (normalized == 'sending') {
      return Tooltip(message: label, child: SizedBox(width: 11, height: 11, child: CircularProgressIndicator(
        strokeWidth: 1.4, valueColor: AlwaysStoppedAnimation<Color>(color))));
    }
    final filled = normalized == 'delivered' || normalized == 'read';
    final stroke = filled ? const Color(0xFF258BEE) : color;
    return Tooltip(
      message: label,
      child: CustomPaint(
        size: const Size(18, 16),
        painter: _MickeyReceiptPainter(
          color: stroke,
          filled: filled,
          seen: normalized == 'read',
        ),
      ),
    );
  }
}

class _MickeyReceiptPainter extends CustomPainter {
  const _MickeyReceiptPainter({
    required this.color,
    required this.filled,
    required this.seen,
  });

  final Color color;
  final bool filled;
  final bool seen;

  @override
  void paint(Canvas canvas, Size size) {
    // One joined silhouette: a broad face with deliberately small ears.
    final face = Path()..addOval(const Rect.fromLTWH(2.4, 5.0, 13.2, 10.5));
    final leftEar = Path()..addOval(const Rect.fromLTWH(3.1, 1.6, 4.7, 4.7));
    final rightEar = Path()..addOval(const Rect.fromLTWH(10.2, 1.6, 4.7, 4.7));
    final head = Path.combine(
      PathOperation.union,
      Path.combine(PathOperation.union, face, leftEar),
      rightEar,
    );
    final shapePaint = Paint()
      ..color = color
      ..style = filled ? PaintingStyle.fill : PaintingStyle.stroke
      ..strokeWidth = 1.15
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(head, shapePaint);

    final detailColor = filled ? Colors.white : color;
    final detail = Paint()..color = detailColor..style = PaintingStyle.fill;
    if (seen) {
      canvas.drawOval(const Rect.fromLTWH(6.2, 8.2, 1.15, 1.65), detail);
      canvas.drawOval(const Rect.fromLTWH(10.5, 8.2, 1.15, 1.65), detail);
    }
    // A clear, generous smile makes the face read as Mickey rather than dots.
    final smile = Path()
      ..moveTo(5.8, 11.0)
      ..quadraticBezierTo(9.0, 14.6, 12.4, 11.0);
    canvas.drawPath(
      smile,
      Paint()
        ..color = detailColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.15
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _MickeyReceiptPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.filled != filled ||
      oldDelegate.seen != seen;
}

class _MickeyChatWallpaperPainter extends CustomPainter {
  const _MickeyChatWallpaperPainter({required this.color});
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final outline = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    for (var row = 0; row * 148.0 < size.height + 100; row++) {
      for (var column = 0; column * 168.0 < size.width + 100; column++) {
        final center = Offset(
          column * 168.0 + (row.isOdd ? 84.0 : 0.0) + 82.0,
          row * 148.0 + 76.0,
        );
        final face = Path()
          ..addOval(Rect.fromCenter(
            center: center.translate(0, 13),
            width: 70,
            height: 64,
          ));
        final leftEar = Path()
          ..addOval(Rect.fromCircle(center: center.translate(-31, -12), radius: 19));
        final rightEar = Path()
          ..addOval(Rect.fromCircle(center: center.translate(31, -12), radius: 19));
        final head = Path.combine(
          PathOperation.union,
          Path.combine(PathOperation.union, face, leftEar),
          rightEar,
        );
        canvas.drawPath(head, outline);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _MickeyChatWallpaperPainter oldDelegate) =>
      oldDelegate.color != color;
}
