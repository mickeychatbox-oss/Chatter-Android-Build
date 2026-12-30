import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:file_picker/file_picker.dart';
import 'package:cross_file/cross_file.dart';
import 'package:share_plus/share_plus.dart';
import 'package:video_player/video_player.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'live_chat_session.dart';
import 'video_compression_service.dart';
import 'message_transport_v2.dart';
import 'message_transport_v2_crypto.dart';
import 'group_call_service.dart';
import 'mickey_call_screen.dart';
import 'group_chats_page.dart';
import 'web_direct_file_transfer.dart';
import 'safety_service.dart';
import 'brand_theme.dart';
import 'web_chat_store.dart';
import 'web_attachment_vault.dart';
import 'web_cloud_attachment_service.dart';
import 'file_export.dart';
import 'web_account_views.dart';
import 'call_history_view.dart';
import 'web_notification_service.dart';
import 'mickey_notification_sound.dart';

Future<Uint8List> _downloadCloudAttachmentBytes(Map<String, dynamic> metadata) async {
  final path = metadata['storage_path'];
  final encodedKey = metadata['key'];
  final attachmentId = metadata['attachment_id'];
  if (path is! String || encodedKey is! String ||
      attachmentId is! String || attachmentId.isEmpty ||
      !path.endsWith('.mcbx') || path.split('/').length != 3 ||
      path.split('/').any((part) => part.isEmpty || part == '.' || part == '..')) {
    throw const FormatException('Encrypted attachment reference is invalid.');
  }
  final keyBytes = base64Url.decode(base64Url.normalize(encodedKey));
  if (keyBytes.length != 32) throw StateError('Attachment decryption key is invalid.');
  final expected = (metadata['size'] as num?)?.toInt();
  if (expected == null || expected < 1 || expected > 100 * 1024 * 1024) {
    throw const FormatException('Attachment size metadata is invalid.');
  }
  final encrypted = await Supabase.instance.client.storage
      .from('chat-attachments')
      .download(path);
  final cipher = AesGcm.with256bits();
  if (encrypted.length >= 5 &&
      ascii.decode(encrypted.sublist(0, 5), allowInvalid: true) == 'MCBX2') {
    var offset = 5;
    var index = 0;
    var total = 0;
    final output = BytesBuilder(copy: false);
    while (offset < encrypted.length) {
      if (encrypted.length - offset < 32) {
        throw const FormatException('Encrypted attachment chunk header is incomplete.');
      }
      final length = ByteData.sublistView(encrypted, offset, offset + 4)
          .getUint32(0, Endian.big);
      offset += 4;
      if (length < 1 || length > 64 * 1024 ||
          encrypted.length - offset < 28 + length) {
        throw const FormatException('Encrypted attachment chunk size is invalid.');
      }
      final nonce = encrypted.sublist(offset, offset + 12);
      offset += 12;
      final mac = encrypted.sublist(offset, offset + 16);
      offset += 16;
      final ciphertext = encrypted.sublist(offset, offset + length);
      offset += length;
      final clear = await cipher.decrypt(
        SecretBox(ciphertext, nonce: nonce, mac: Mac(mac)),
        secretKey: SecretKey(keyBytes),
        aad: utf8.encode('chatter-cloud-attachment-v2:$attachmentId:$index'),
      );
      index++;
      total += clear.length;
      if (total > 100 * 1024 * 1024) {
        throw const FormatException('Attachment exceeds the allowed size.');
      }
      output.add(clear);
    }
    if (total != expected) {
      throw const FormatException('Decrypted attachment length did not match its metadata.');
    }
    return output.takeBytes();
  }
  if (encrypted.length < 28) throw StateError('Encrypted attachment is incomplete.');
  final clear = await cipher.decrypt(
    SecretBox(
      encrypted.sublist(28),
      nonce: encrypted.sublist(0, 12),
      mac: Mac(encrypted.sublist(12, 28)),
    ),
    secretKey: SecretKey(keyBytes),
  );
  if (clear.length != expected) {
    throw const FormatException('Decrypted attachment length did not match its metadata.');
  }
  return Uint8List.fromList(clear);
}

/// Compact Mickey-head receipt; dimensions and golden-ratio geometry match Android.
class _WebMickeyReceipt extends StatelessWidget {
  const _WebMickeyReceipt({required this.status, required this.color});
  final String status;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final value = status.toLowerCase();
    final label = value == 'read' ? 'Seen' : value == 'delivered' ? 'Delivered' : value == 'failed' ? 'Failed' : value == 'sending' ? 'Sending' : 'Sent';
    if (value == 'failed') {
      return Tooltip(message: label, child: Icon(Icons.warning_amber_rounded, size: 13, color: Theme.of(context).colorScheme.error));
    }
    if (value == 'sending') {
      return Tooltip(message: label, child: SizedBox(width: 11, height: 11, child: CircularProgressIndicator(
        strokeWidth: 1.4, valueColor: AlwaysStoppedAnimation<Color>(color))));
    }
    final filled = value == 'delivered' || value == 'read';
    final stroke = filled ? const Color(0xFF258BEE) : color;
    return Tooltip(
      message: label,
      child: CustomPaint(
        size: const Size(18, 16),
        painter: _WebMickeyReceiptPainter(
          color: stroke,
          filled: filled,
          seen: value == 'read',
        ),
      ),
    );
  }
}

class _WebMickeyReceiptPainter extends CustomPainter {
  const _WebMickeyReceiptPainter({
    required this.color,
    required this.filled,
    required this.seen,
  });

  final Color color;
  final bool filled;
  final bool seen;

  @override
  void paint(Canvas canvas, Size size) {
    final face = Path()..addOval(const Rect.fromLTWH(2.4, 5.0, 13.2, 10.5));
    final leftEar = Path()..addOval(const Rect.fromLTWH(3.1, 1.6, 4.7, 4.7));
    final rightEar = Path()..addOval(const Rect.fromLTWH(10.2, 1.6, 4.7, 4.7));
    final head = Path.combine(
      PathOperation.union,
      Path.combine(PathOperation.union, face, leftEar),
      rightEar,
    );
    canvas.drawPath(
      head,
      Paint()
        ..color = color
        ..style = filled ? PaintingStyle.fill : PaintingStyle.stroke
        ..strokeWidth = 1.15
        ..strokeJoin = StrokeJoin.round,
    );

    final detailColor = filled ? Colors.white : color;
    final detail = Paint()..color = detailColor..style = PaintingStyle.fill;
    if (seen) {
      canvas.drawOval(const Rect.fromLTWH(6.2, 8.2, 1.15, 1.65), detail);
      canvas.drawOval(const Rect.fromLTWH(10.5, 8.2, 1.15, 1.65), detail);
    }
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
  bool shouldRepaint(covariant _WebMickeyReceiptPainter oldDelegate) =>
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


class ChatterWebApp extends StatelessWidget {
  const ChatterWebApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Mickey Chatbox',
    debugShowCheckedModeBanner: false,
    theme: BrandTheme.light(),
    darkTheme: BrandTheme.dark(),
    home: const _WebGate(),
  );
}

class _WebGate extends StatelessWidget {
  const _WebGate();
  @override
  Widget build(BuildContext context) => StreamBuilder<AuthState>(
    stream: Supabase.instance.client.auth.onAuthStateChange,
    builder: (context, snapshot) {
      if (snapshot.data?.event == AuthChangeEvent.passwordRecovery) return const _WebPasswordRecoveryPage();
      final user = Supabase.instance.client.auth.currentUser;
      if (user == null) return const _WebAuthPage();
      return _WebContactsPage(key: ValueKey(user.id), userId: user.id);
    },
  );
}

class _WebAuthPage extends StatefulWidget {
  const _WebAuthPage();
  @override
  State<_WebAuthPage> createState() => _WebAuthPageState();
}

class _WebAuthPageState extends State<_WebAuthPage> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _register = false, _busy = false, _showPassword = false;
  String? _error, _notice;
  @override
  void dispose() { _email.dispose(); _password.dispose(); super.dispose(); }

  Future<void> _submit() async {
    final email = _email.text.trim();
    if (!email.contains('@') || _password.text.isEmpty) {
      setState(() => _error = 'Enter a valid email address and password.');
      return;
    }
    setState(() { _busy = true; _error = null; _notice = null; });
    try {
      final auth = Supabase.instance.client.auth;
      if (_register) {
        final result = await auth.signUp(email: email, password: _password.text, emailRedirectTo: Uri.base.toString());
        if (result.session == null && mounted) _notice = 'Check your email to confirm your account, then return here to sign in.';
      } else {
        await auth.signInWithPassword(email: email, password: _password.text);
      }
    } on AuthException catch (e) {
      _error = e.message;
    } catch (_) {
      _error = 'Could not connect. Check your internet connection and try again.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resetPassword() async {
    final email = _email.text.trim();
    if (!email.contains('@')) {
      setState(() => _error = 'Enter your email address first.');
      return;
    }
    setState(() { _busy = true; _error = null; _notice = null; });
    try {
      await Supabase.instance.client.auth.resetPasswordForEmail(email, redirectTo: Uri.base.toString());
      if (mounted) setState(() => _notice = 'If the account exists, a password reset link has been sent.');
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not request a password reset. Try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(child: Center(child: SingleChildScrollView(
      padding: const EdgeInsets.all(22),
      child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 430), child: Card(
        child: Padding(padding: const EdgeInsets.all(26), child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.forum_rounded, size: 54, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 12),
            Text('Mickey Chatbox', textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            Text(_register ? 'Create your account' : 'Sign in to your account', textAlign: TextAlign.center),
            const SizedBox(height: 24),
            TextField(controller: _email, keyboardType: TextInputType.emailAddress, autofillHints: const [AutofillHints.username, AutofillHints.email], decoration: const InputDecoration(labelText: 'Email', border: OutlineInputBorder())),
            const SizedBox(height: 12),
            TextField(controller: _password, obscureText: !_showPassword, autofillHints: _register ? const [AutofillHints.newPassword] : const [AutofillHints.password], onSubmitted: (_) => _busy ? null : _submit(), decoration: InputDecoration(labelText: 'Password', border: const OutlineInputBorder(), suffixIcon: IconButton(icon: Icon(_showPassword ? Icons.visibility_off : Icons.visibility), onPressed: () => setState(() => _showPassword = !_showPassword)))),
            if (_error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
            if (_notice != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_notice!, style: TextStyle(color: Theme.of(context).colorScheme.primary))),
            const SizedBox(height: 18),
            FilledButton(onPressed: _busy ? null : _submit, child: Text(_busy ? 'Please wait…' : _register ? 'Create account' : 'Sign in')),
            if (!_register) TextButton(onPressed: _busy ? null : _resetPassword, child: const Text('Forgot password?')),
            TextButton(onPressed: _busy ? null : () => setState(() { _register = !_register; _error = null; _notice = null; }), child: Text(_register ? 'Already have an account? Sign in' : 'Create an account')),
            const SizedBox(height: 8),
            const Text('iPhone and iPad browser edition. In Safari, use Share → Add to Home Screen to keep it on your Home Screen.', textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: Colors.black54)),
          ],
        )),
      )),
    ))),
  );
}

class _WebPasswordRecoveryPage extends StatefulWidget {
  const _WebPasswordRecoveryPage();
  @override
  State<_WebPasswordRecoveryPage> createState() => _WebPasswordRecoveryPageState();
}
class _WebPasswordRecoveryPageState extends State<_WebPasswordRecoveryPage> {
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false;
  String? _error;
  @override
  void dispose() { _password.dispose(); _confirm.dispose(); super.dispose(); }
  Future<void> _save() async {
    if (_password.text.length < 8 || _password.text != _confirm.text) {
      setState(() => _error = _password.text != _confirm.text ? 'The passwords do not match.' : 'Use at least 8 characters.');
      return;
    }
    setState(() { _busy = true; _error = null; });
    try {
      await Supabase.instance.client.auth.updateUser(UserAttributes(password: _password.text));
      await Supabase.instance.client.auth.signOut();
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not update your password. Try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 430), child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Icon(Icons.lock_reset_rounded, size: 48),
        const SizedBox(height: 16),
        Text('Choose a new password', style: Theme.of(context).textTheme.titleLarge, textAlign: TextAlign.center),
        const SizedBox(height: 20),
        TextField(controller: _password, obscureText: true, decoration: const InputDecoration(labelText: 'New password', border: OutlineInputBorder())),
        const SizedBox(height: 12),
        TextField(controller: _confirm, obscureText: true, decoration: const InputDecoration(labelText: 'Confirm password', border: OutlineInputBorder())),
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
        const SizedBox(height: 18),
        FilledButton(onPressed: _busy ? null : _save, child: Text(_busy ? 'Updating…' : 'Update password')),
      ]),
    )))),
  );
}

class _WebContactsPage extends StatefulWidget {
  const _WebContactsPage({required this.userId, super.key});
  final String userId;
  @override
  State<_WebContactsPage> createState() => _WebContactsPageState();
}
class _WebContactsPageState extends State<_WebContactsPage> with WidgetsBindingObserver {
  WebChatStore? _store;
  List<Map<String, dynamic>> _contacts = [];
  bool _loading = true;
  String? _error;
  Timer? _globalQueueSyncTimer;
  bool _globalQueueSyncInProgress = false;
  MessageTransportV2? _globalMessageTransport;
  final Set<String> _activeChatPeers = {};
  StreamSubscription<List<Map<String, dynamic>>>? _incomingCalls;
  Timer? _incomingCallPollTimer;
  final Set<String> _handledIncomingCalls = {};
  bool _incomingCallPollInProgress = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    LiveChatSession.globalIncomingHandler = _persistGlobalV2Message;
    _load();
    _watchIncomingCallsGlobally();
    _globalQueueSyncTimer = Timer.periodic(
      const Duration(seconds: 4),
      (_) => unawaited(_syncOfflineQueuesGlobally()),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_syncOfflineQueuesGlobally());
      unawaited(_pollIncomingCalls());
    }
  }

  void _watchIncomingCallsGlobally() {
    _incomingCalls = Supabase.instance.client
        .from('call_rooms')
        .stream(primaryKey: ['id'])
        .eq('direct_peer_id', widget.userId)
        .listen(
      _handleIncomingCallRows,
      onError: (Object error, StackTrace stack) {
        debugPrint('Web incoming-call Realtime listener failed: $error');
      },
    );
    unawaited(_pollIncomingCalls());
    _incomingCallPollTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => unawaited(_pollIncomingCalls()),
    );
  }

  Future<void> _persistGlobalV2Message(Map<String, dynamic> message) async {
    final store = _store;
    if (store == null) throw StateError('The browser chat store is not ready.');
    final senderId = message['from'];
    final id = message['id'];
    if (senderId is! String || senderId.isEmpty || id is! String || id.isEmpty) {
      throw const FormatException('Incoming v2 message identity is incomplete.');
    }
    var peerName = 'Chatter contact';
    try {
      final profile = await Supabase.instance.client.rpc(
        'get_contact_profile',
        params: {'p_user_id': senderId},
      );
      if (profile is List && profile.isNotEmpty) {
        final name = (profile.first as Map)['display_name']?.toString().trim();
        if (name != null && name.isNotEmpty) peerName = name;
      }
    } catch (_) {}

    final metadata = message['metadata'] is Map
        ? Map<String, dynamic>.from(message['metadata'] as Map)
        : <String, dynamic>{};
    if (metadata['kind'] == 'reaction') {
      final targetId = metadata['target_id'];
      final emoji = metadata['emoji'];
      if (targetId is! String || emoji is! String) {
        throw const FormatException('Incoming reaction metadata is invalid.');
      }
      final chats = await store.loadChats();
      final chatIndex = chats.indexWhere((chat) => chat['peer_id'] == senderId);
      if (chatIndex < 0) throw StateError('The reaction conversation is not stored yet.');
      final chat = Map<String, dynamic>.from(chats[chatIndex]);
      final messages = (chat['messages'] as List? ?? const [])
          .map((item) => Map<String, dynamic>.from(item as Map)).toList();
      final targetIndex = messages.indexWhere((item) => item['id'] == targetId);
      if (targetIndex < 0) throw StateError('The reaction target has not been synchronized yet.');
      final target = messages[targetIndex];
      final reactions = (target['reactions'] as List? ?? const [])
          .map((item) => Map<String, dynamic>.from(item as Map)).toList();
      reactions.removeWhere((item) => item['user_id'] == senderId);
      if (emoji.isNotEmpty) reactions.add({'user_id': senderId, 'emoji': emoji});
      target['reactions'] = reactions;
      chat['messages'] = messages;
      chats[chatIndex] = chat;
      await store.saveChats(chats);
      return;
    }

    final visible = <String, dynamic>{
      'id': id,
      'text': message['text'] as String? ?? '',
      'mine': false,
      'transport_version': 2,
      'sent_at': message['sent_at']?.toString() ?? DateTime.now().toUtc().toIso8601String(),
      if (metadata['kind'] == 'reply') 'reply_to': metadata['reply_to'],
      if (metadata['kind'] == 'reply') 'reply_preview': metadata['reply_preview'],
      if (metadata['expires_at'] is String) 'expires_at': metadata['expires_at'],
    };
    final expiresAt = DateTime.tryParse(metadata['expires_at']?.toString() ?? '');
    if (expiresAt != null && !expiresAt.isAfter(DateTime.now().toUtc())) return;

    if (metadata['kind'] == 'attachment') {
      final attachmentId = metadata['attachment_id'];
      if (attachmentId is! String || attachmentId.isEmpty) {
        throw const FormatException('Incoming attachment is missing its identifier.');
      }
      final bytes = await _downloadCloudAttachmentBytes(metadata);
      final vault = await WebAttachmentVault.open(userId: widget.userId);
      await vault.saveBytes(id: attachmentId, bytes: bytes);
      final name = metadata['name'] as String? ?? 'Attachment';
      visible
        ..['text'] = '📎 $name'
        ..['attachment_name'] = name
        ..['attachment_mime'] = _webMimeType(name)
        ..['attachment_id'] = attachmentId
        ..['attachment_size'] = bytes.length;
    }

    final chats = await store.loadChats();
    final index = chats.indexWhere((chat) => chat['peer_id'] == senderId);
    final record = index >= 0
        ? Map<String, dynamic>.from(chats[index])
        : <String, dynamic>{
            'peer_id': senderId,
            'peer_name': peerName,
            'messages': <Map<String, dynamic>>[],
          };
    final messages = (record['messages'] as List? ?? const [])
        .map((item) => Map<String, dynamic>.from(item as Map)).toList();
    final existingIndex = messages.indexWhere((item) => item['id'] == id);
    if (existingIndex >= 0) {
      final existing = messages[existingIndex];
      messages[existingIndex] = {
        ...existing,
        ...visible,
        if (existing['reactions'] != null) 'reactions': existing['reactions'],
      };
    } else {
      messages.add(visible);
    }
    messages.sort((a, b) =>
        (DateTime.tryParse(a['sent_at']?.toString() ?? '') ?? DateTime.fromMillisecondsSinceEpoch(0))
            .compareTo(DateTime.tryParse(b['sent_at']?.toString() ?? '') ?? DateTime.fromMillisecondsSinceEpoch(0)));
    record['peer_name'] = peerName;
    record['preview'] = visible['text'] as String? ?? '';
    if (existingIndex < 0) {
      record['unread_count'] = ((record['unread_count'] as num?)?.toInt() ?? 0) + 1;
    }
    record['messages'] = messages;
    if (index >= 0) {
      chats[index] = record;
    } else {
      chats.add(record);
    }
    chats.remove(record);
    chats.insert(0, record);
    await store.saveChats(chats);
    unawaited(MickeyNotificationSound.play());
    if (mounted) setState(() {});
  }

  Future<MessageTransportV2> _ensureGlobalMessageTransport() async {
    final existing = _globalMessageTransport;
    if (existing != null) return existing;
    final crypto = await MessageTransportV2Crypto.open(
      client: Supabase.instance.client,
      platform: 'web',
    );
    final transport = MessageTransportV2(
      client: Supabase.instance.client,
      deviceId: crypto.deviceId,
      platform: crypto.platform,
      devicePublicKey: crypto.publicKey,
      encrypt: crypto.encryptEnvelope,
      decrypt: crypto.decryptEnvelope,
      persistIncoming: _persistGlobalV2Message,
      onFailure: (stage, error) => debugPrint('Web v2 $stage failed: $error'),
    );
    await transport.registerDevice();
    _globalMessageTransport = transport;
    return transport;
  }

  Future<void> _syncOfflineQueuesGlobally() async {
    final store = _store;
    if (!mounted || store == null || _globalQueueSyncInProgress ||
        _activeChatPeers.isNotEmpty ||
        Supabase.instance.client.auth.currentUser?.id != widget.userId) return;
    _globalQueueSyncInProgress = true;
    try {
      final transport = await _ensureGlobalMessageTransport();
      await transport.drainInbox();
      final receipts = await transport.fetchSentReceipts();
      final statusByPeer = <String, Map<String, String>>{};
      for (final receipt in receipts) {
        final peerId = receipt['recipient_id'];
        final messageId = receipt['message_id'];
        final status = receipt['status'];
        if (peerId is! String || messageId is! String || status is! String) continue;
        final byMessage = statusByPeer.putIfAbsent(peerId, () => <String, String>{});
        final previous = byMessage[messageId];
        if (status == 'read' || previous == null) byMessage[messageId] = status;
      }
      if (statusByPeer.isNotEmpty) {
        final chats = await store.loadChats();
        var changed = false;
        for (final chat in chats) {
          final peerId = chat['peer_id'];
          if (peerId is! String) continue;
          final byMessage = statusByPeer[peerId];
          if (byMessage == null) continue;
          final messages = (chat['messages'] as List? ?? const [])
              .map((item) => Map<String, dynamic>.from(item as Map)).toList();
          for (final message in messages) {
            if (message['mine'] != true) continue;
            final id = message['id'];
            final status = id is String ? byMessage[id] : null;
            if (status != null && message['delivery'] != status) {
              message['delivery'] = status;
              changed = true;
            }
          }
          chat['messages'] = messages;
        }
        if (changed) await store.saveChats(chats);
      }
    } catch (error) {
      debugPrint('Web global v2 inbox recovery failed: $error');
    } finally {
      _globalQueueSyncInProgress = false;
    }
  }

  String _webMimeType(String name) {
    final extension = name.toLowerCase().split('.').last;
    const types = <String, String>{
      'jpg': 'image/jpeg', 'jpeg': 'image/jpeg', 'png': 'image/png',
      'gif': 'image/gif', 'webp': 'image/webp', 'heic': 'image/heic',
      'mp4': 'video/mp4', 'mov': 'video/quicktime', 'webm': 'video/webm',
      'mp3': 'audio/mpeg', 'm4a': 'audio/mp4', 'wav': 'audio/wav',
      'pdf': 'application/pdf', 'txt': 'text/plain', 'zip': 'application/zip',
    };
    return types[extension] ?? 'application/octet-stream';
  }

  Future<void> _pollIncomingCalls() async {
    if (_incomingCallPollInProgress || !mounted ||
        Supabase.instance.client.auth.currentUser?.id != widget.userId) return;
    _incomingCallPollInProgress = true;
    try {
      final rows = await Supabase.instance.client
          .from('call_rooms')
          .select('id,created_by,direct_peer_id,media_type,status,created_at')
          .eq('direct_peer_id', widget.userId)
          .eq('status', 'ringing')
          .order('created_at')
          .limit(20);
      _handleIncomingCallRows(List<Map<String, dynamic>>.from(rows));
    } catch (error) {
      debugPrint('Web incoming-call recovery poll failed: $error');
    } finally {
      _incomingCallPollInProgress = false;
    }
  }

  void _handleIncomingCallRows(List<Map<String, dynamic>> rows) {
    if (!mounted || Supabase.instance.client.auth.currentUser?.id != widget.userId) return;
    for (final row in rows) {
      final id = row['id']?.toString();
      if (id == null || id.isEmpty || row['status'] != 'ringing' ||
          row['created_by'] == widget.userId || !_handledIncomingCalls.add(id)) continue;
      unawaited(_showIncomingCallGlobally(row));
    }
  }

  Future<void> _showIncomingCallGlobally(Map<String, dynamic> call) async {
    if (!mounted) return;
    final roomId = call['id'] as String;
    final callerId = call['created_by'] as String;
    final mediaType = call['media_type'] as String? ?? 'audio';
    var callerName = 'Your contact';
    try {
      final rows = await Supabase.instance.client.rpc(
        'get_contact_profile',
        params: {'p_user_id': callerId},
      );
      if (rows is List && rows.isNotEmpty) {
        final name = (rows.first as Map)['display_name']?.toString().trim();
        if (name != null && name.isNotEmpty) callerName = name;
      }
    } catch (_) {}
    if (!mounted) return;
    unawaited(MickeyNotificationSound.play());
    unawaited(MickeyNotificationSound.play());
    final accept = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: Text(mediaType == 'video' ? 'Incoming video call' : 'Incoming audio call'),
        content: Text('$callerName is calling.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Decline')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Answer')),
        ],
      ),
    );
    if (!mounted) return;
    if (accept == true) {
      await Navigator.push(context, MaterialPageRoute(builder: (_) => MickeyCallScreen(
        roomId: roomId, participantIds: [callerId], mediaType: mediaType, initiator: false,
      )));
    } else if (accept == false) {
      try {
        await GroupCallService().decline(roomId);
      } catch (error) {
        debugPrint('Could not decline incoming web call: $error');
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _globalQueueSyncTimer?.cancel();
    _incomingCallPollTimer?.cancel();
    LiveChatSession.globalIncomingHandler = null;
    _globalMessageTransport = null;
    unawaited(_incomingCalls?.cancel());
    super.dispose();
  }

  bool _isUuidLikeName(String? value) {
    final name = value?.trim() ?? '';
    return name.isEmpty ||
        RegExp(
          r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
        ).hasMatch(name);
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final store = _store ?? await WebChatStore.open(userId: widget.userId);
      final rows = await Supabase.instance.client.rpc('list_my_contacts');
      final contacts = (rows as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();

      // Resolve missing or UUID-shaped contact labels from the trusted profile RPC.
      for (final person in contacts) {
        final id = person['id']?.toString();
        if (id == null || id.isEmpty) continue;
        // Always refresh the display label from the trusted profile RPC so a
        // stale/placeholder contact-list value cannot mask the real name.
        try {
          final profileRows = await Supabase.instance.client.rpc(
            'get_contact_profile',
            params: {'p_user_id': id},
          );
          if (profileRows is List && profileRows.isNotEmpty) {
            final profile = Map<String, dynamic>.from(profileRows.first as Map);
            final profileName = profile['display_name']?.toString().trim();
            if (!_isUuidLikeName(profileName)) person['display_name'] = profileName;
          }
        } catch (_) {
          // Keep a safe generic label when profile hydration is unavailable.
        }
        if (_isUuidLikeName(person['display_name']?.toString())) {
          person['display_name'] = 'Chatter user';
        }
      }

      await store.saveContacts(contacts.map((p) => p['id']).whereType<String>().toList());
      if (!mounted) return;
      setState(() { _store = store; _contacts = contacts; _loading = false; });
      unawaited(_syncOfflineQueuesGlobally());
    } catch (e) {
      if (mounted) setState(() { _error = 'Could not load contacts. Check your connection and try again. $e'; _loading = false; });
    }
  }

  Future<void> _findPeople() async {
    final query = TextEditingController();
    List<Map<String, dynamic>> results = [];
    bool searching = false;
    String? error;
    await showDialog<void>(context: context, builder: (dialogContext) => StatefulBuilder(builder: (context, refresh) => AlertDialog(
      title: const Text('Find people'),
      content: SizedBox(width: 420, height: 420, child: Column(children: [
        TextField(controller: query, autofocus: true, decoration: InputDecoration(labelText: 'Email, username or token', border: const OutlineInputBorder(), suffixIcon: IconButton(icon: const Icon(Icons.search), onPressed: () async {
          if (query.text.trim().length < 3) { refresh(() => error = 'Enter at least 3 characters.'); return; }
          refresh(() { searching = true; error = null; });
          try {
            final rows = await Supabase.instance.client.rpc('search_users', params: {'search_query': query.text.trim()});
            refresh(() { results = (rows as List).map((e) => Map<String, dynamic>.from(e as Map)).toList(); searching = false; });
          } catch (_) { refresh(() { error = 'Search failed. Try again.'; searching = false; }); }
        })), onSubmitted: (_) async {
          if (query.text.trim().length < 3) return;
          refresh(() { searching = true; error = null; });
          try {
            final rows = await Supabase.instance.client.rpc('search_users', params: {'search_query': query.text.trim()});
            refresh(() { results = (rows as List).map((e) => Map<String, dynamic>.from(e as Map)).toList(); searching = false; });
          } catch (_) { refresh(() { error = 'Search failed. Try again.'; searching = false; }); }
        }),
        if (searching) const LinearProgressIndicator(),
        if (error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
        Expanded(child: ListView(children: results.map((person) {
          final display = (person['display_name'] as String?)?.trim();
          return ListTile(
            title: Text(display == null || display.isEmpty ? 'Chatter user' : display, softWrap: true),
            subtitle: Text(person['username'] as String? ?? person['email_display'] as String? ?? '', softWrap: true),
            trailing: IconButton(icon: const Icon(Icons.person_add_alt_1), onPressed: () async {
              try {
                await Supabase.instance.client.rpc('add_contact_by_id', params: {'target_user_id': person['id']});
                if (dialogContext.mounted) Navigator.pop(dialogContext);
                await _load();
              } catch (_) { refresh(() => error = 'Could not add this contact.'); }
            }),
          );
        }).toList())),
      ])),
      actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Close'))],
    )));
    query.dispose();
  }

  Future<void> _openChat(String peerId, String peerName, WebChatStore store) async {
    final chats = await store.loadChats();
    final chatIndex = chats.indexWhere((chat) => chat['peer_id'] == peerId);
    if (chatIndex >= 0 && ((chats[chatIndex]['unread_count'] as num?)?.toInt() ?? 0) > 0) {
      chats[chatIndex]['unread_count'] = 0;
      await store.saveChats(chats);
      if (mounted) setState(() {});
    }
    _activeChatPeers.add(peerId);
    try {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => _WebChatPage(peerId: peerId, peerName: peerName, store: store),
        ),
      );
    } finally {
      _activeChatPeers.remove(peerId);
      unawaited(_syncOfflineQueuesGlobally());
    }
  }

  Future<void> _openRecentChats() async {
    final store = _store;
    if (store == null) return;
    final chats = await store.loadChats();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => SizedBox(
        height: MediaQuery.sizeOf(sheetContext).height * 0.72,
        child: chats.isEmpty
          ? const Center(child: Text('No conversations yet. Open a contact to start chatting.'))
          : ListView.separated(
              itemCount: chats.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, index) {
                final chat = chats[index];
                final peerId = chat['peer_id'] as String?;
                final peerName = chat['peer_name'] as String? ?? 'Chatter user';
                return ListTile(
                  leading: const CircleAvatar(child: Icon(Icons.person_outline)),
                  title: Text(peerName, softWrap: true,
                    style: TextStyle(fontWeight: ((chat['unread_count'] as num?)?.toInt() ?? 0) > 0 ? FontWeight.w900 : FontWeight.w700)),
                  subtitle: Text(chat['preview'] as String? ?? 'Open conversation', maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontWeight: ((chat['unread_count'] as num?)?.toInt() ?? 0) > 0 ? FontWeight.w800 : FontWeight.normal)),
                  trailing: ((chat['unread_count'] as num?)?.toInt() ?? 0) > 0
                    ? Container(
                        constraints: const BoxConstraints(minWidth: 22, minHeight: 22),
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                        decoration: BoxDecoration(color: Theme.of(context).colorScheme.primary, borderRadius: BorderRadius.circular(20)),
                        alignment: Alignment.center,
                        child: Text(((chat['unread_count'] as num?)?.toInt() ?? 0) > 99 ? '99+' : '${(chat['unread_count'] as num).toInt()}',
                          style: TextStyle(color: Theme.of(context).colorScheme.onPrimary, fontSize: 11, fontWeight: FontWeight.w800)),
                      )
                    : null,
                  onTap: peerId == null ? null : () {
                    Navigator.pop(sheetContext);
                    unawaited(_openChat(peerId, peerName, store));
                  },
                );
              },
            ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    drawer: Drawer(child: SafeArea(child: ListView(padding: EdgeInsets.zero, children: [
      const Padding(padding: EdgeInsets.fromLTRB(18, 22, 18, 12), child: Text('Mickey Chatbox', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800))),
      ListTile(leading: const Icon(Icons.chat_bubble_outline), title: const Text('Chats'), onTap: () { Navigator.pop(context); _openRecentChats(); }),
      ListTile(leading: const Icon(Icons.people_outline), title: const Text('Contacts'), onTap: () => Navigator.pop(context)),
      const Divider(),
      ListTile(leading: const Icon(Icons.person_outline), title: const Text('Profile'), onTap: () { Navigator.pop(context); Navigator.push(context, MaterialPageRoute(builder: (_) => const WebProfilePage())); }),
      ListTile(leading: const Icon(Icons.lock_outline), title: const Text('Privacy and security'), onTap: () { Navigator.pop(context); final store = _store; if (store != null) Navigator.push(context, MaterialPageRoute(builder: (_) => WebPrivacyPage(store: store))); }),
      ListTile(leading: const Icon(Icons.palette_outlined), title: const Text('Settings'), onTap: () { Navigator.pop(context); Navigator.push(context, MaterialPageRoute(builder: (_) => const WebSettingsPage())); }),
      ListTile(leading: const Icon(Icons.tune), title: const Text('Permissions'), onTap: () { Navigator.pop(context); Navigator.push(context, MaterialPageRoute(builder: (_) => const WebPermissionsPage())); }),
    ]))),
    appBar: AppBar(title: const Text('Mickey Chatbox'), actions: [
      IconButton(tooltip: 'Group chats', onPressed: _loading ? null : () => Navigator.push(context, MaterialPageRoute(builder: (_) => const GroupChatsPage())), icon: const Icon(Icons.groups_outlined)),
      IconButton(tooltip: 'Recent chats', onPressed: _loading ? null : _openRecentChats, icon: const Icon(Icons.chat_outlined)),
      IconButton(tooltip: 'Refresh contacts', onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh)),
      IconButton(tooltip: 'Sign out', onPressed: () => Supabase.instance.client.auth.signOut(), icon: const Icon(Icons.logout)),
    ]),
    floatingActionButton: FloatingActionButton.extended(onPressed: _loading ? null : _findPeople, icon: const Icon(Icons.person_add_alt_1), label: const Text('Find people')),
    body: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 720), child: Column(children: [
      const Padding(padding: EdgeInsets.fromLTRB(18, 12, 18, 4), child: Text('iPhone and iPad browser edition', style: TextStyle(fontWeight: FontWeight.w700))),
      const Padding(padding: EdgeInsets.symmetric(horizontal: 22, vertical: 4), child: Text('Messages are end-to-end encrypted. Chat history is encrypted in this browser on this device. Clearing Safari website data can erase the local history and encryption key.', textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: Colors.black54))),
      if (_loading) const Expanded(child: Center(child: CircularProgressIndicator()))
      else if (_error != null) Expanded(child: Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, textAlign: TextAlign.center))))
      else if (_contacts.isEmpty) const Expanded(child: Center(child: Text('No contacts yet. Use Find people to add someone.')))
      else Expanded(child: RefreshIndicator(onRefresh: _load, child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: _contacts.length,
        separatorBuilder: (_, __) => const Divider(height: 1, indent: 72),
        itemBuilder: (context, index) {
          final person = _contacts[index];
          final name = (person['display_name'] as String? ?? 'Chatter user').trim();
          final id = person['id'] as String?;
          return ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
            leading: const CircleAvatar(child: Icon(Icons.person_outline)),
            title: Text(name.isEmpty ? 'Chatter user' : name, softWrap: true),
            subtitle: Text(person['username'] as String? ?? '', softWrap: true),
            trailing: const Icon(Icons.chevron_right),
            onTap: id == null || _store == null ? null : () => _openChat(id, name, _store!),
          );
        },
      ))),
    ]))),
  );
}

class _WebChatPage extends StatefulWidget {
  const _WebChatPage({required this.peerId, required this.peerName, required this.store});
  final String peerId;
  final String peerName;
  final WebChatStore store;
  @override
  State<_WebChatPage> createState() => _WebChatPageState();
}
class _WebChatPageState extends State<_WebChatPage> with WidgetsBindingObserver {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final List<Map<String, dynamic>> _messages = [];
  LiveChatSession? _session;
  WebDirectFileTransfer? _fileTransfer;
  Timer? _offlineSyncTimer;
  bool _offlineSyncInProgress = false;
  WebAttachmentVault? _attachmentVault;
  final List<Map<String, dynamic>> _pendingFileSignals = [];
  bool _connecting = true, _sending = false;
  bool _peerTyping = false;
  bool _blockedByMe = false;
  int _disappearingAfterSeconds = 0;
  Timer? _expiryTimer;
  Timer? _peerTypingTimer;
  Timer? _draftSaveTimer;
  String _status = 'Preparing encrypted chat…';
  String? _peerAvatarUrl;
  String? _peerDisplayName;
  String get _displayPeerName => (_peerDisplayName?.trim().isNotEmpty ?? false) ? _peerDisplayName!.trim() : widget.peerName;
  String _searchQuery = '';
  Future<void> _chatWrite = Future<void>.value();
  final Map<String, String> _pendingReceipts = {};
  final Map<String, List<Map<String, dynamic>>> _pendingReactions = {};
  Map<String, dynamic>? _replyingTo;

  Future<void> _searchMessages() async {
    final controller = TextEditingController(text: _searchQuery);
    final query = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Search this conversation'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textInputAction: TextInputAction.search,
          decoration: const InputDecoration(
            labelText: 'Search message text',
            prefixIcon: Icon(Icons.search),
            border: OutlineInputBorder(),
          ),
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
    setState(() => _searchQuery = query.toLowerCase());
    _scrollToBottom();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadHistory();
    _loadPeerProfile();
    _loadBlockedState();
    _expiryTimer = Timer.periodic(const Duration(minutes: 1), (_) => _expireMessages());
    _connect();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_syncPendingMessages());
    }
  }

  Future<void> _loadPeerProfile() async {
    try {
      final rows = await Supabase.instance.client.rpc('get_contact_profile', params: {'p_user_id': widget.peerId});
      if (!mounted || rows is! List || rows.isEmpty) return;
      final profile = Map<String, dynamic>.from(rows.first as Map);
      final displayName = (profile['display_name'] as String?)?.trim();
      setState(() {
        _peerAvatarUrl = profile['avatar_url'] as String?;
        if (displayName != null && displayName.isNotEmpty) _peerDisplayName = displayName;
      });
    } catch (_) {
      // Profile remains optional; retain the initials fallback.
    }
  }

  Future<void> _loadHistory() async {
    try {
      final chats = await widget.store.loadChats();
      final matches = chats.where((chat) => chat['peer_id'] == widget.peerId);
      if (matches.isEmpty || !mounted) return;
      final record = matches.first;
      _disappearingAfterSeconds = (record['disappearing_after_seconds'] as num?)?.toInt() ?? 0;
      final now = DateTime.now().toUtc();
      final rawMessages = (record['messages'] as List? ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      final stored = rawMessages.where((message) {
        final expiry = DateTime.tryParse(message['expires_at']?.toString() ?? '');
        return expiry == null || expiry.isAfter(now);
      }).toList();
      final removedExpired = stored.length != rawMessages.length;
      final expiredAttachmentIds = rawMessages.where((message) => !stored.contains(message))
          .map((message) => message['attachment_id'])
          .whereType<String>().toList();
      if (expiredAttachmentIds.isNotEmpty) {
        final vault = _attachmentVault ?? await WebAttachmentVault.open(userId: widget.store.userId);
        _attachmentVault = vault;
        for (final id in expiredAttachmentIds) { await vault.delete(id); }
      }
      var migratedAttachments = false;
      for (final message in stored) {
        final legacy = message.remove('attachment_base64');
        if (legacy is String) {
          if (message['mine'] != true) {
            final bytes = base64Decode(legacy);
            final id = message['id'] as String;
            final vault = _attachmentVault ?? await WebAttachmentVault.open(userId: widget.store.userId);
            _attachmentVault = vault;
            await vault.saveStream(id: id, bytes: Stream<List<int>>.value(bytes), expectedSize: bytes.length);
            message['attachment_id'] = id;
            message['attachment_size'] = bytes.length;
          }
          migratedAttachments = true;
        }
      }
      _input.text = record['draft'] as String? ?? '';
      // History loading runs concurrently with the live receive callback. A
      // message (especially a large attachment being saved) can arrive after
      // loadChats() took its snapshot but before this widget finishes opening.
      // Replacing _messages with that older snapshot silently removed the
      // newly received item from the conversation until a later reopen.
      final mergedById = <String, Map<String, dynamic>>{
        for (final message in stored)
          if (message['id'] is String) message['id'] as String: message,
        for (final message in _messages)
          if (message['id'] is String) message['id'] as String: message,
      };
      final mergedHistory = mergedById.values.toList()
        ..sort((a, b) => (DateTime.tryParse(a['sent_at']?.toString() ?? '') ??
                DateTime.fromMillisecondsSinceEpoch(0))
            .compareTo(DateTime.tryParse(b['sent_at']?.toString() ?? '') ??
                DateTime.fromMillisecondsSinceEpoch(0)));
      setState(() { _messages..clear()..addAll(mergedHistory); });
      for (final message in stored) {
        final id = message['id'];
        if (id is String) await _applyPendingReactions(id);
      }
      if (removedExpired || migratedAttachments) await _saveEditedHistory();
      _scrollToBottom();
    } catch (_) {
      if (mounted) setState(() => _status = 'Could not open local chat history.');
    }
  }

  Future<void> _serializeChatWrite(Future<void> Function() operation) {
    final next = _chatWrite.then((_) => operation());
    _chatWrite = next.catchError((Object _) {});
    return next;
  }

  Future<void> _persistMessage(Map<String, dynamic> message) =>
      _serializeChatWrite(() async {
        final chats = await widget.store.loadChats();
        final index = chats.indexWhere((chat) => chat['peer_id'] == widget.peerId);
        final record = index >= 0 ? chats[index] : <String, dynamic>{
          'peer_id': widget.peerId,
          'peer_name': _displayPeerName,
          'messages': <Map<String, dynamic>>[],
        };
        final messages = (record['messages'] as List? ?? const [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        final messageIndex = messages.indexWhere((item) => item['id'] == message['id']);
        if (messageIndex >= 0) {
          messages[messageIndex] = Map<String, dynamic>.from(message);
        } else {
          messages.add(Map<String, dynamic>.from(message));
        }
        record['peer_name'] = _displayPeerName;
        record['disappearing_after_seconds'] = _disappearingAfterSeconds;
        record['preview'] = message['text'] as String? ?? '';
        record['messages'] = messages;
        if (index >= 0) { chats[index] = record; } else { chats.add(record); }
        await widget.store.saveChats(chats);
      });

  Future<void> _persistDraft() async {
    // Drafts are encrypted in a whole-history browser record. Debounce keystrokes
    // so typing does not trigger a full decrypt/serialize/encrypt cycle per key.
    _draftSaveTimer?.cancel();
    final draft = _input.text;
    _draftSaveTimer = Timer(const Duration(milliseconds: 450), () {
      unawaited(_persistDraftValue(draft).catchError((Object _) {
        if (mounted) setState(() => _status = 'Draft could not be saved locally.');
      }));
    });
  }

  Future<void> _persistDraftValue(String draft) =>
      _serializeChatWrite(() async {
        final chats = await widget.store.loadChats();
        final index = chats.indexWhere((chat) => chat['peer_id'] == widget.peerId);
        final record = index >= 0 ? chats[index] : <String, dynamic>{
          'peer_id': widget.peerId,
          'peer_name': _displayPeerName,
          'messages': <Map<String, dynamic>>[],
        };
        record['peer_name'] = _displayPeerName;
        record['disappearing_after_seconds'] = _disappearingAfterSeconds;
        record['draft'] = draft;
        if (index >= 0) { chats[index] = record; } else { chats.add(record); }
        await widget.store.saveChats(chats);
      });

  Future<void> _saveEditedHistory() =>
      _serializeChatWrite(() async {
        final chats = await widget.store.loadChats();
        final index = chats.indexWhere((chat) => chat['peer_id'] == widget.peerId);
        final record = index >= 0 ? chats[index] : <String, dynamic>{
          'peer_id': widget.peerId,
          'peer_name': _displayPeerName,
        };
        record['peer_name'] = _displayPeerName;
        record['disappearing_after_seconds'] = _disappearingAfterSeconds;
        record['messages'] = _messages.map((message) => Map<String, dynamic>.from(message)).toList();
        record['preview'] = _messages.isEmpty ? 'Start a conversation' : _messages.last['text'] ?? '';
        if (index >= 0) { chats[index] = record; } else { chats.add(record); }
        await widget.store.saveChats(chats);
      });

  Future<void> _messageActions(Map<String, dynamic> message) async {
    final isMine = message['mine'] == true;
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        if (isMine && message['attachment_name'] == null) ListTile(leading: const Icon(Icons.edit_outlined), title: const Text('Edit on this device'), onTap: () => Navigator.pop(sheetContext, 'edit')),
        ListTile(leading: const Icon(Icons.reply), title: const Text('Reply'), onTap: () => Navigator.pop(sheetContext, 'reply')),
        ListTile(leading: const Icon(Icons.add_reaction_outlined), title: const Text('React'), onTap: () => Navigator.pop(sheetContext, 'react')),
        ListTile(leading: const Icon(Icons.delete_outline), title: const Text('Delete from this device'), onTap: () => Navigator.pop(sheetContext, 'delete')),
      ])),
    );
    if (action == null || !mounted) return;
    if (action == 'reply') {
      setState(() => _replyingTo = Map<String, dynamic>.from(message));
    } else if (action == 'react') {
      await _chooseReaction(message);
    } else if (action == 'edit' && isMine) {
      final controller = TextEditingController(text: message['text'] as String? ?? '');
      final edited = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Edit local message'),
          content: TextField(controller: controller, autofocus: true, minLines: 1, maxLines: 5, decoration: const InputDecoration(border: OutlineInputBorder())),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, controller.text.trim()), child: const Text('Save')),
          ],
        ),
      );
      controller.dispose();
      if (edited == null || edited.isEmpty || !mounted) return;
      setState(() => message['text'] = edited);
      await _saveEditedHistory();
    } else if (action == 'delete') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Delete from this device?'),
          content: const Text('This removes the message only from this device. It does not delete the copy already delivered to the other person.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Delete')),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      setState(() => _messages.removeWhere((item) => item['id'] == message['id']));
      final attachmentId = message['attachment_id'] as String?;
      if (attachmentId != null) await _attachmentVault?.delete(attachmentId);
      final uploadAttachmentId = message['upload_attachment_id'] as String?;
      if (uploadAttachmentId != null && uploadAttachmentId != attachmentId) {
        await _attachmentVault?.delete(uploadAttachmentId);
      }
      await _saveEditedHistory();
    }
  }

  Future<void> _receive(Map<String, dynamic> message) async {
    final metadata = message['metadata'] is Map
        ? Map<String, dynamic>.from(message['metadata'] as Map)
        : <String, dynamic>{};
    if (metadata['kind'] == 'reaction') {
      await _applyReaction(metadata, message['from'] as String? ?? '');
      return;
    }
    final receivedId = message['id'] as String?;
    if (receivedId != null && _messages.any((item) => item['id'] == receivedId)) return;

    final visible = <String, dynamic>{
      'id': receivedId ?? LiveChatSession.newMessageId(),
      'text': message['text'] as String? ?? '',
      'mine': false,
      'transport_version': 2,
      'sent_at': message['sent_at']?.toString() ?? DateTime.now().toUtc().toIso8601String(),
      if (metadata['kind'] == 'reply') 'reply_to': metadata['reply_to'],
      if (metadata['kind'] == 'reply') 'reply_preview': metadata['reply_preview'],
      if (metadata['expires_at'] is String) 'expires_at': metadata['expires_at'],
    };

    try {
      // Attachments sent by the native app arrive as encrypted cloud metadata.
      // Download and persist them into this browser's own vault before the
      // delivery queue is acknowledged. Never render a filename-only bubble.
      if (metadata['kind'] == 'attachment') {
        final attachmentId = metadata['attachment_id'];
        if (attachmentId is! String || attachmentId.isEmpty) {
          throw const FormatException('Attachment message is missing its identifier.');
        }
        final bytes = await _downloadCloudAttachmentBytes(metadata);
        final vault = _attachmentVault ?? await WebAttachmentVault.open(userId: widget.store.userId);
        _attachmentVault = vault;
        await vault.saveBytes(id: attachmentId, bytes: bytes);
        visible
          ..['text'] = '📎 ${metadata['name'] ?? 'Attachment'}'
          ..['attachment_name'] = metadata['name'] as String? ?? 'Attachment'
          ..['attachment_mime'] = _mimeType(metadata['name'] as String? ?? 'Attachment')
          ..['attachment_id'] = attachmentId
          ..['attachment_size'] = bytes.length;
      }

      // Persist before returning: the offline queue acknowledges only after
      // the message and any attachment bytes have been saved on this device.
      await _persistMessage(visible);
      unawaited(MickeyNotificationSound.play());
      if (!mounted || _messages.any((item) => item['id'] == visible['id'])) return;
      setState(() => _messages.add(visible));
      await _applyPendingReactions(visible['id'] as String);
      final activeSession = _session;
      final preferences = await SharedPreferences.getInstance();
      if (activeSession != null &&
          (preferences.getBool('pref_read_receipts') ?? true)) {
        await activeSession.sendReceipt(messageId: visible['id'] as String, status: 'read');
      }
      _scrollToBottom();
    } catch (error) {
      if (mounted) {
        setState(() => _status = 'Message received but could not be saved locally: $error');
      }
      rethrow;
    }
  }

  Future<void> _loadBlockedState() async {
    try {
      final blocked = await SafetyService().isBlocked(widget.peerId);
      if (mounted) setState(() { _blockedByMe = blocked; if (blocked) _status = 'Blocked by you'; });
    } catch (_) {}
  }

  Future<void> _blockContact() async {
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
      await SafetyService().blockUser(widget.peerId);
      await _fileTransfer?.close();
      await _session?.close();
      _fileTransfer = null;
      _session = null;
      _pendingFileSignals.clear();
      if (mounted) {
        setState(() { _blockedByMe = true; _status = 'Blocked'; });
        Navigator.pop(context);
      }
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not block this contact. Try again.')));
    }
  }

  Future<void> _unblockContact() async {
    try {
      await SafetyService().unblockUser(widget.peerId);
      if (!mounted) return;
      setState(() { _blockedByMe = false; _status = 'Connecting…'; });
      await _connect();
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not unblock this contact. Try again.')));
    }
  }

  Future<void> _reportContact() async {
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
    await Future<void>.delayed(const Duration(milliseconds: 300));
    details.dispose();
    if (report == null) return;
    try {
      await SafetyService().reportUser(reportedUserId: widget.peerId, reason: report['reason']!, details: report['details'] ?? '');
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Report submitted. Thank you.')));
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not submit report: $error')));
    }
  }

  Future<void> _connect() async {
    if (mounted) setState(() { _connecting = true; _status = 'Connecting…'; });
    try {
      final session = await LiveChatSession.connect(
        peerId: widget.peerId,
        autoSyncPending: false,
        onMessage: _receive,
        onSignal: (signal) {
          final transfer = _fileTransfer;
          if (transfer != null) {
            unawaited(transfer.handleSignal(signal));
          } else {
            _pendingFileSignals.add(Map<String, dynamic>.from(signal));
          }
        },
        onReceipt: (messageId, status) {
          if (!mounted) return;
          final index = _messages.indexWhere((message) => message['id'] == messageId);
          if (index < 0) { _pendingReceipts[messageId] = status; return; }
          if (_messages[index]['mine'] != true) return;
          setState(() => _messages[index]['delivery'] = status);
          _persistMessage(_messages[index]).catchError((_) {});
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
        onStatus: _onTransferStatus,
      );
      if (!mounted) { await session.close(); return; }
      try { _attachmentVault = await WebAttachmentVault.open(userId: widget.store.userId); } catch (_) {}
      final transfer = WebDirectFileTransfer(session: session, peerId: widget.peerId, onFileReceived: _receiveFile, onStatus: _onTransferStatus, onFileStatus: _onWebFileStatus);
      _fileTransfer = transfer;
      for (final signal in _pendingFileSignals) {
        unawaited(transfer.handleSignal(signal));
      }
      _pendingFileSignals.clear();
      setState(() { _session = session; _connecting = false; _status = 'End-to-end encrypted'; });
      _offlineSyncTimer?.cancel();
      _offlineSyncTimer = Timer.periodic(
        const Duration(seconds: 4),
        (_) => unawaited(_syncPendingMessages()),
      );
      await _syncPendingMessages();
      await _markStoredMessagesRead(session);
    } catch (error) {
      if (mounted) {
        setState(() {
          _connecting = false;
          _status = _blockedByMe ? 'Blocked by you' : 'Connection interrupted. Messages will retry automatically.';
        });
      }
    }
  }

  Future<void> _syncPendingMessages() async {
    final session = _session;
    if (!mounted || session == null || _connecting || _offlineSyncInProgress) return;
    _offlineSyncInProgress = true;
    try {
      await session.syncPending(
        onMessage: _receive,
        onStatus: (status) {
          if (mounted && status.contains('remains queued')) {
            setState(() => _status = status);
          }
        },
      );
      await _retryFailedAttachmentMessages(session);
      final receipts = await session.fetchSentReceipts();
      final statusByMessage = <String, String>{};
      for (final receipt in receipts) {
        if (receipt['recipient_id'] != widget.peerId) continue;
        final id = receipt['message_id'];
        final status = receipt['status'];
        if (id is! String || status is! String) continue;
        final previous = statusByMessage[id];
        if (status == 'read' || previous == null) statusByMessage[id] = status;
      }
      var changed = false;
      for (final message in _messages) {
        if (message['mine'] != true) continue;
        final id = message['id'];
        final status = id is String ? statusByMessage[id] : null;
        if (status != null && message['delivery'] != status) {
          message['delivery'] = status;
          await _persistMessage(message);
          changed = true;
        }
      }
      if (changed && mounted) setState(() {});
    } finally {
      _offlineSyncInProgress = false;
    }
  }

  Future<void> _retryFailedAttachmentMessages(LiveChatSession session) async {
    if (_sending || _attachmentVault == null) return;
    for (final message in List<Map<String, dynamic>>.from(_messages)) {
      if (message['mine'] != true ||
          message['delivery'] != 'failed' ||
          message['attachment_id'] is! String) continue;
      final originalId = message['attachment_id'] as String;
      final uploadId = message['upload_attachment_id'] as String? ?? originalId;
      try {
        final bytes = await _attachmentVault!.readBytes(uploadId);
        final name = message['attachment_name'] as String? ?? 'Attachment';
        final mime = message['attachment_mime'] as String? ?? _mimeType(name);
        final kind = mime.startsWith('video/')
            ? 'video'
            : mime.startsWith('image/')
                ? 'photo'
                : mime.startsWith('audio/')
                    ? 'audio'
                    : 'file';
        final metadata = await WebCloudAttachmentService().uploadBytes(
          bytes: bytes,
          recipientId: widget.peerId,
          attachmentId: originalId,
          name: name,
          kind: kind,
        );
        final expiry = message['expires_at'];
        if (expiry is String) metadata['expires_at'] = expiry;
        await session.send(
          peerId: widget.peerId,
          messageId: originalId,
          text: message['text'] as String? ?? '📎 $name',
          sentAt: DateTime.tryParse(message['sent_at']?.toString() ?? '') ?? DateTime.now(),
          metadata: metadata,
        );
        message['delivery'] = 'sent';
        await _persistMessage(message);
        if (mounted) setState(() {});
      } catch (_) {
        // Keep the original and compressed local copies for the next retry.
      }
    }
  }

  Future<void> _markStoredMessagesRead(LiveChatSession session) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      if (!(preferences.getBool('pref_read_receipts') ?? true)) return;
      final activeSession = session;
      for (final message in List<Map<String, dynamic>>.from(_messages)) {
        if (message['mine'] == true) continue;
        final receivedId = message['id'] as String?;
        if (receivedId != null && receivedId.isNotEmpty) {
          await activeSession.sendReceipt(messageId: receivedId, status: 'read');
        }
      }
    } catch (_) {
      // Read receipts retry the next time this conversation is opened.
    }
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    final session = _session;
    if (text.isEmpty || session == null || _sending) return;
    setState(() => _sending = true);
    final id = LiveChatSession.newMessageId();
    final reply = _replyingTo;
    final replyText = reply?['text']?.toString() ?? '';
    final replyPreview = replyText.length > 160 ? '${replyText.substring(0, 160)}…' : replyText;
    final metadata = <String, dynamic>{};
    if (reply != null) metadata.addAll({'kind': 'reply', 'reply_to': reply['id'], 'reply_preview': replyPreview});
    final expiresAt = _disappearingAfterSeconds > 0
        ? DateTime.now().toUtc().add(Duration(seconds: _disappearingAfterSeconds)).toIso8601String()
        : null;
    if (expiresAt != null) metadata['expires_at'] = expiresAt;
    final encryptedMetadata = metadata.isEmpty ? null : metadata;
    final message = <String, dynamic>{
      'id': id,
      'text': text,
      'mine': true,
      'sent_at': DateTime.now().toUtc().toIso8601String(),
      'delivery': 'sending',
      if (reply != null) 'reply_to': reply['id'],
      if (reply != null) 'reply_preview': replyPreview,
      if (expiresAt != null) 'expires_at': expiresAt,
    };
    try {
      // Persist and display the sender copy before network delivery begins.
      await _persistMessage(message);
      if (!mounted) return;
      setState(() {
        _messages.add(message);
        _input.clear();
        _replyingTo = null;
      });
      await _persistDraft();
      _scrollToBottom();

      await session.send(
        peerId: widget.peerId,
        messageId: id,
        text: text,
        sentAt: DateTime.now(),
        metadata: encryptedMetadata,
      );
      unawaited(session.sendTyping(active: false));
      message['delivery'] = 'sent';
      await _persistMessage(message);
      if (mounted) {
        final earlyReceipt = _pendingReceipts.remove(id);
        if (earlyReceipt != null) {
          message['delivery'] = earlyReceipt;
          await _persistMessage(message);
        }
        setState(() => _status = 'End-to-end encrypted');
        await _applyPendingReactions(id);
        await _persistDraft();
      }
    } catch (error) {
      message['delivery'] = 'failed';
      try { await _persistMessage(message); } catch (_) {}
      if (mounted) {
        setState(() => _status = 'Message saved here. Delivery will retry automatically when the connection returns.');
        if (!_messages.any((item) => item['id'] == id)) setState(() => _messages.add(message));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  String _mimeType(String name) {
    final extension = name.toLowerCase().split('.').last;
    const types = <String, String>{
      'jpg': 'image/jpeg', 'jpeg': 'image/jpeg', 'png': 'image/png',
      'gif': 'image/gif', 'webp': 'image/webp', 'heic': 'image/heic',
      'mp4': 'video/mp4', 'mov': 'video/quicktime', 'webm': 'video/webm',
      'mp3': 'audio/mpeg', 'm4a': 'audio/mp4', 'wav': 'audio/wav',
      'pdf': 'application/pdf', 'txt': 'text/plain', 'zip': 'application/zip',
    };
    return types[extension] ?? 'application/octet-stream';
  }

  Future<void> _pickAttachment() async {
    final session = _session;
    if (session == null || _connecting || _sending) {
      if (mounted) setState(() => _status = 'Connect to the conversation before sending an attachment.');
      return;
    }
    try {
      final file = await FilePicker.pickFile(type: FileType.any);
      if (file == null || !mounted) return;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) {
        setState(() => _status = 'Choose a non-empty file.');
        return;
      }
      final mime = _mimeType(file.name);
      final kind = mime.startsWith('image/')
          ? 'photo'
          : mime.startsWith('video/')
              ? 'video'
              : mime.startsWith('audio/')
                  ? 'audio'
                  : 'file';
      if (bytes.length >= videoUploadLimitBytes && kind != 'video') {
        setState(() => _status = 'File size is too large. Please choose a smaller video.');
        return;
      }
      if (bytes.length > WebCloudAttachmentService.maxBytes) {
        setState(() => _status = 'File size is too large. Please choose a smaller video.');
        return;
      }

      final attachmentMessageId = LiveChatSession.newMessageId();
      final vault = _attachmentVault ?? await WebAttachmentVault.open(userId: widget.store.userId);
      _attachmentVault = vault;
      await vault.saveBytes(id: attachmentMessageId, bytes: bytes);

      Uint8List uploadBytes = bytes;
      String? uploadAttachmentId;
      if (kind == 'video' && bytes.length >= videoUploadLimitBytes) {
        try {
          uploadBytes = await compressVideoBytes(bytes, file.name);
          if (uploadBytes.isEmpty || uploadBytes.length >= videoUploadLimitBytes) {
            throw StateError('Compression failed.');
          }
          uploadAttachmentId = LiveChatSession.newMessageId();
          await vault.saveBytes(id: uploadAttachmentId, bytes: uploadBytes);
        } catch (_) {
          if (mounted) setState(() => _status = 'File size is too large. Please choose a smaller video.');
          return;
        }
      }

      final attachmentExpiresAt = _disappearingAfterSeconds > 0
          ? DateTime.now().toUtc().add(Duration(seconds: _disappearingAfterSeconds)).toIso8601String()
          : null;
      final message = <String, dynamic>{
        'id': attachmentMessageId,
        'text': '📎 ${file.name}',
        'mine': true,
        'sent_at': DateTime.now().toUtc().toIso8601String(),
        'attachment_name': file.name,
        'attachment_mime': mime,
        'attachment_id': attachmentMessageId,
        'attachment_size': bytes.length,
        if (uploadAttachmentId != null) 'upload_attachment_id': uploadAttachmentId,
        if (attachmentExpiresAt != null) 'expires_at': attachmentExpiresAt,
        'delivery': 'sending',
      };
      await _persistMessage(message);
      if (!mounted) return;
      setState(() { _messages.add(message); _sending = true; _status = 'Uploading ${file.name}…'; });
      try {
        final metadata = await WebCloudAttachmentService().uploadBytes(
          bytes: uploadBytes,
          recipientId: widget.peerId,
          attachmentId: attachmentMessageId,
          name: file.name,
          kind: kind,
        );
        if (attachmentExpiresAt != null) metadata['expires_at'] = attachmentExpiresAt;
        await session.send(
          peerId: widget.peerId,
          messageId: attachmentMessageId,
          text: '📎 ${file.name}',
          sentAt: DateTime.now(),
          metadata: metadata,
        );
        message['delivery'] = 'sent';
        if (mounted) _status = 'Attachment queued for delivery';
      } catch (_) {
        message['delivery'] = 'failed';
        if (mounted) _status = 'Attachment saved on this device. Delivery will retry when the connection returns.';
      }
      await _persistMessage(message);
      if (mounted) setState(() {});
      _scrollToBottom();
    } catch (_) {
      if (mounted) setState(() => _status = 'Could not prepare that attachment. Your chat is unchanged.');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _expireMessages() async {
    final now = DateTime.now().toUtc();
    final before = _messages.length;
    final expired = _messages.where((message) {
      final expiresAt = DateTime.tryParse(message['expires_at']?.toString() ?? '');
      return expiresAt != null && !expiresAt.isAfter(now);
    }).toList();
    _messages.removeWhere((message) => expired.contains(message));
    for (final message in expired) {
      final attachmentId = message['attachment_id'] as String?;
      if (attachmentId != null) await _attachmentVault?.delete(attachmentId);
      final uploadAttachmentId = message['upload_attachment_id'] as String?;
      if (uploadAttachmentId != null && uploadAttachmentId != attachmentId) {
        await _attachmentVault?.delete(uploadAttachmentId);
      }
    }
    if (_messages.length == before || !mounted) return;
    setState(() {});
    await _saveEditedHistory();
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
        const ListTile(title: Text('Disappearing messages'), subtitle: Text('Applies to new messages and attachments.')),
        for (final entry in options.entries)
          ListTile(
            title: Text(entry.value),
            trailing: _disappearingAfterSeconds == entry.key ? const Icon(Icons.check) : null,
            onTap: () => Navigator.pop(sheetContext, entry.key),
          ),
      ])),
    );
    if (selected == null || !mounted) return;
    setState(() => _disappearingAfterSeconds = selected);
    await _saveEditedHistory();
  }

  void _onWebFileStatus(String messageId, String status) {
    if (!mounted) return;
    final index = _messages.indexWhere((message) => message['id'] == messageId);
    if (index < 0) return;
    setState(() => _messages[index]['delivery'] = status);
    _persistMessage(_messages[index]).catchError((_) {});
  }

  void _onTransferStatus(String status) {
    if (!mounted) return;
    setState(() => _status = status);
  }


  Future<void> _receiveFile(Stream<List<int>> bytes, int size, String name, String? transferMessageId, String? expiresAt) async {
    final id = transferMessageId ?? LiveChatSession.newMessageId();
    if (_messages.any((item) => item['id'] == id)) { await for (final _ in bytes) {} return; }
    final vault = _attachmentVault ?? await WebAttachmentVault.open(userId: widget.store.userId);
    _attachmentVault = vault;
    await vault.saveStream(id: id, bytes: bytes, expectedSize: size);
    if (expiresAt != null && !(DateTime.tryParse(expiresAt)?.isAfter(DateTime.now().toUtc()) ?? false)) {
      await vault.delete(id);
      throw StateError('File expired before it could be saved.');
    }
    final message = <String, dynamic>{
      'id': id, 'text': '📎 $name', 'mine': false,
      'sent_at': DateTime.now().toUtc().toIso8601String(),
      'attachment_name': name, 'attachment_mime': _mimeType(name),
      'attachment_id': id, 'attachment_size': size,
      if (expiresAt != null) 'expires_at': expiresAt,
    };
    try { await _persistMessage(message); } catch (_) { await vault.delete(id); rethrow; }
    if (!mounted) { await vault.delete(id); return; }
    setState(() => _messages.add(message));
    final activeSession = _session;
    final preferences = await SharedPreferences.getInstance();
    if (activeSession != null && (preferences.getBool('pref_read_receipts') ?? true)) {
      await activeSession.sendReceipt(messageId: id, status: 'read');
    }
    _scrollToBottom();
  }

  Future<void> _shareAttachment(Map<String, dynamic> message) async {
    final id = message['attachment_id'] as String?;
    final name = message['attachment_name'] as String?;
    if (id == null || name == null || name.isEmpty) return;
    try {
      final vault = _attachmentVault ?? await WebAttachmentVault.open(userId: widget.store.userId);
      _attachmentVault = vault;
      final bytes = await vault.readBytes(id);
      await SharePlus.instance.share(ShareParams(
        files: [XFile.fromData(bytes, name: name, mimeType: message['attachment_mime'] as String?)],
        subject: name,
      ));
    } catch (error) {
      if (mounted) setState(() => _status = 'Could not open the share or save sheet: $error');
    }
  }

  Future<void> _downloadAttachment(Map<String, dynamic> message) async {
    final id = message['attachment_id'] as String?;
    final name = message['attachment_name'] as String? ?? 'attachment';
    if (id == null || id.isEmpty) return;
    try {
      final vault = _attachmentVault ?? await WebAttachmentVault.open(userId: widget.store.userId);
      _attachmentVault = vault;
      final bytes = await vault.readBytes(id);
      await exportBytes(name: name, mimeType: message['attachment_mime'] as String? ?? 'application/octet-stream', bytes: bytes);
    } catch (error) {
      if (mounted) setState(() => _status = 'Could not download attachment: $error');
    }
  }

  Future<void> _forwardAttachment(Map<String, dynamic> message) async {
    final attachmentId = message['attachment_id'] as String?;
    final name = message['attachment_name'] as String? ?? 'Attachment';
    if (attachmentId == null || attachmentId.isEmpty) return;
    LiveChatSession? forwardSession;
    Map<String, dynamic>? forwardedMessage;
    List<Map<String, dynamic>>? targetChats;
    int targetChatIndex = -1;
    Map<String, dynamic>? targetRecord;
    var targetIdForCopy = '';
    var targetNameForCopy = 'Chatter contact';
    Future<void> persistTargetCopy() async {
      final chats = targetChats ?? await widget.store.loadChats();
      targetChats = chats;
      targetChatIndex = chats.indexWhere((chat) => chat['peer_id'] == targetIdForCopy);
      targetRecord = targetChatIndex >= 0
          ? Map<String, dynamic>.from(chats[targetChatIndex])
          : <String, dynamic>{
              'peer_id': targetIdForCopy,
              'peer_name': targetNameForCopy,
              'messages': <Map<String, dynamic>>[],
            };
      final record = targetRecord!;
      final messages = (record['messages'] as List? ?? const [])
          .map((item) => Map<String, dynamic>.from(item as Map)).toList();
      final messageIndex = messages.indexWhere((item) => item['id'] == forwardedMessage!['id']);
      if (messageIndex >= 0) {
        messages[messageIndex] = Map<String, dynamic>.from(forwardedMessage!);
      } else {
        messages.add(Map<String, dynamic>.from(forwardedMessage!));
      }
      messages.sort((a, b) =>
          (DateTime.tryParse(a['sent_at']?.toString() ?? '') ?? DateTime.fromMillisecondsSinceEpoch(0))
              .compareTo(DateTime.tryParse(b['sent_at']?.toString() ?? '') ?? DateTime.fromMillisecondsSinceEpoch(0)));
      record['peer_name'] = targetNameForCopy;
      record['preview'] = forwardedMessage!['text'] as String? ?? '';
      record['messages'] = messages;
      if (targetChatIndex >= 0) {
        chats[targetChatIndex] = record;
      } else {
        chats.add(record);
        targetChatIndex = chats.length - 1;
      }
      await widget.store.saveChats(chats);
    }

    try {
      final rows = await Supabase.instance.client.rpc('list_my_contacts');
      final contacts = (rows as List)
          .map((row) => Map<String, dynamic>.from(row as Map))
          .where((person) => person['id'] is String && person['id'] != widget.peerId)
          .toList();
      if (!mounted || contacts.isEmpty) {
        if (mounted) setState(() => _status = 'No other approved contacts are available to forward this file.');
        return;
      }
      final selected = await showModalBottomSheet<Map<String, dynamic>>(
        context: context,
        showDragHandle: true,
        builder: (sheetContext) => SafeArea(child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('Forward to contact')),
            ...contacts.map((person) => ListTile(
              leading: const CircleAvatar(child: Icon(Icons.person_outline)),
              title: Text(person['display_name']?.toString().trim().isNotEmpty == true
                  ? person['display_name'].toString()
                  : 'Chatter user'),
              onTap: () => Navigator.pop(sheetContext, person),
            )),
          ],
        )),
      );
      if (selected == null || !mounted) return;
      targetIdForCopy = selected['id'] as String;
      targetNameForCopy = selected['display_name']?.toString().trim().isNotEmpty == true
          ? selected['display_name'].toString().trim()
          : 'Chatter contact';
      final vault = _attachmentVault ?? await WebAttachmentVault.open(userId: widget.store.userId);
      _attachmentVault = vault;
      final bytes = await vault.readBytes(attachmentId);
      final id = LiveChatSession.newMessageId();
      final mime = message['attachment_mime'] as String? ?? _mimeType(name);
      final kind = mime.startsWith('image/')
          ? 'photo'
          : mime.startsWith('video/')
              ? 'video'
              : mime.startsWith('audio/')
                  ? 'audio'
                  : 'file';
      if (bytes.length >= videoUploadLimitBytes && kind != 'video') {
        if (mounted) setState(() => _status = 'File size is too large. Please choose a smaller video.');
        return;
      }
      Uint8List uploadBytes = bytes;
      if (kind == 'video' && bytes.length >= videoUploadLimitBytes) {
        try {
          uploadBytes = await compressVideoBytes(bytes, name);
          if (uploadBytes.isEmpty || uploadBytes.length >= videoUploadLimitBytes) {
            throw StateError('Compression failed.');
          }
        } catch (_) {
          if (mounted) setState(() => _status = 'File size is too large. Please choose a smaller video.');
          return;
        }
      }
      final metadata = await WebCloudAttachmentService().uploadBytes(
        bytes: uploadBytes,
        recipientId: targetIdForCopy,
        attachmentId: id,
        name: name,
        kind: kind,
      );
      forwardedMessage = <String, dynamic>{
        'id': id,
        'text': '📎 $name',
        'mine': true,
        'transport_version': 2,
        'sent_at': DateTime.now().toUtc().toIso8601String(),
        'attachment_name': name,
        'attachment_mime': mime,
        // Reuse the existing local bytes; forwarding does not duplicate them.
        'attachment_id': attachmentId,
        'attachment_size': bytes.length,
        'delivery': 'sending',
      };
      // Save the forwarded sender copy in the target conversation before
      // attempting delivery, without duplicating the attachment bytes.
      await persistTargetCopy();

      forwardSession = await LiveChatSession.connect(
        peerId: targetIdForCopy,
        autoSyncPending: false,
        onMessage: (_) async {},
        onSignal: (_) {},
        onStatus: _onTransferStatus,
      );
      await forwardSession.send(
        peerId: targetIdForCopy,
        messageId: id,
        text: '📎 $name',
        sentAt: DateTime.now(),
        metadata: metadata,
      );
      forwardedMessage!['delivery'] = 'sent';
      await persistTargetCopy();
      if (mounted) setState(() => _status = 'Forwarded $name to $targetNameForCopy.');
    } catch (error) {
      if (forwardedMessage != null) {
        forwardedMessage!['delivery'] = 'failed';
        try { await persistTargetCopy(); } catch (_) {}
      }
      if (mounted) setState(() => _status = 'Could not forward attachment: $error. The saved copy remains in the target chat.');
    } finally {
      await forwardSession?.close();
    }
  }

  Widget _attachmentContent(Map<String, dynamic> message) {
    final name = message['attachment_name'] as String? ?? 'Attachment';
    final mime = message['attachment_mime'] as String? ?? '';
    final attachmentId = message['attachment_id'] as String?;
    final isStored = attachmentId != null;
    if (isStored && (mime.startsWith('image/') || mime.startsWith('video/'))) {
      return _WebAttachmentMediaPreview(
        name: name,
        mime: mime,
        loadBytes: () async {
          final vault = _attachmentVault ?? await WebAttachmentVault.open(userId: widget.store.userId);
          _attachmentVault = vault;
          return vault.readBytes(attachmentId);
        },
        onShare: () => _shareAttachment(message),
        onDownload: () => _downloadAttachment(message),
        onForward: () => _forwardAttachment(message),
      );
    }
    return Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.center, children: [
      Column(mainAxisSize: MainAxisSize.min, children: [
        IconButton(tooltip: 'Share attachment', visualDensity: VisualDensity.compact, style: IconButton.styleFrom(backgroundColor: Colors.transparent), onPressed: isStored ? () => _shareAttachment(message) : null, icon: const Icon(Icons.share_outlined)),
        IconButton(tooltip: 'Download attachment', visualDensity: VisualDensity.compact, style: IconButton.styleFrom(backgroundColor: Colors.transparent), onPressed: isStored ? () => _downloadAttachment(message) : null, icon: const Icon(Icons.download_outlined)),
        IconButton(tooltip: 'Forward attachment', visualDensity: VisualDensity.compact, style: IconButton.styleFrom(backgroundColor: Colors.transparent), onPressed: isStored ? () => _forwardAttachment(message) : null, icon: const Icon(Icons.forward_to_inbox_outlined)),
      ]),
      const SizedBox(width: 8),
      Flexible(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.attach_file, size: 18),
          const SizedBox(width: 6),
          Flexible(child: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis)),
        ]),
        if (!isStored && message['mine'] == true) const Padding(padding: EdgeInsets.only(left: 24), child: Text('Original file is not duplicated here. Reselect it to send again.', style: TextStyle(fontSize: 11))),
      ])),
    ]);
  }

  Future<void> _applyReaction(Map<String, dynamic> metadata, String userId) async {
    final targetId = metadata['target_id'];
    final emoji = metadata['emoji'];
    if (targetId is! String || userId.isEmpty || emoji is! String) return;
    final index = _messages.indexWhere((item) => item['id'] == targetId);
    if (index < 0) {
      _pendingReactions.putIfAbsent(targetId, () => []).add({'user_id': userId, 'emoji': emoji});
      return;
    }
    final message = _messages[index];
    final reactions = (message['reactions'] as List? ?? const [])
        .map((item) => Map<String, dynamic>.from(item as Map)).toList();
    reactions.removeWhere((item) => item['user_id'] == userId);
    if (emoji.isNotEmpty) reactions.add({'user_id': userId, 'emoji': emoji});
    message['reactions'] = reactions;
    if (mounted) setState(() {});
    await _persistMessage(message);
  }

  Future<void> _applyPendingReactions(String messageId) async {
    final pending = _pendingReactions.remove(messageId) ?? const <Map<String, dynamic>>[];
    for (final reaction in pending) {
      await _applyReaction(
        {'target_id': messageId, 'emoji': reaction['emoji']},
        reaction['user_id'] as String? ?? '',
      );
    }
  }

  Future<void> _chooseReaction(Map<String, dynamic> message) async {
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
    final userId = Supabase.instance.client.auth.currentUser?.id;
    final session = _session;
    if (userId == null) return;
    if (session == null) {
      setState(() => _status = 'Connect to the conversation before reacting.');
      return;
    }
    Map<String, dynamic>? currentReaction;
    for (final item in (message['reactions'] as List? ?? const [])) {
      if (item is Map && item['user_id'] == userId) {
        currentReaction = Map<String, dynamic>.from(item);
        break;
      }
    }
    final selectedEmoji = currentReaction?['emoji'] == emoji ? '' : emoji;
    await _applyReaction({'target_id': message['id'], 'emoji': selectedEmoji}, userId);
    try {
        await session.send(
          peerId: widget.peerId,
          messageId: LiveChatSession.newMessageId(),
          text: emoji,
          sentAt: DateTime.now(),
          metadata: {'kind': 'reaction', 'target_id': message['id'], 'emoji': selectedEmoji},
        );
    } catch (error) {
      if (mounted) setState(() => _status = 'Reaction saved here but could not be sent: $error');
    }
  }

  Future<void> _chooseEmoji() async {
    const emojis = ['😀','😃','😄','😁','😆','😅','😂','🤣','😊','🙂','😉','😍','🥰','😘','😎','🤔','🤗','😭','😢','😡','👍','👎','👏','🙏','❤️','💕','🔥','🎉','✨','💯','👋','🤝','💪','🍀','☕','🎂','🐱','🐶'];
    final selected = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: SizedBox(
          height: 260,
          child: GridView.builder(
            padding: const EdgeInsets.all(12),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 7,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
            ),
            itemCount: emojis.length,
            itemBuilder: (context, index) => InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => Navigator.pop(sheetContext, emojis[index]),
              child: Center(child: Text(emojis[index], style: const TextStyle(fontSize: 26))),
            ),
          ),
        ),
      ),
    );
    if (selected == null || !mounted) return;
    final value = _input.value;
    final text = value.text;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : text.length;
    final updated = text.replaceRange(start, end, selected);
    _input.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: start + selected.length),
    );
  }

  Future<void> _startCall(String mediaType) async {
    try {
      final roomId = await GroupCallService().createDirectCall(
        peerId: widget.peerId,
        mediaType: mediaType,
      );
      if (!mounted) return;
      await Navigator.push(context, MaterialPageRoute(builder: (_) => MickeyCallScreen(
        roomId: roomId,
        participantIds: [widget.peerId],
        mediaType: mediaType,
        initiator: true,
      )));
    } catch (error) {
      if (mounted) setState(() => _status = 'Could not start call: $error');
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.animateTo(_scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 180), curve: Curves.easeOut);
    });
  }

  @override
  void dispose() {
    _draftSaveTimer?.cancel();
    final finalDraft = _input.text;
    unawaited(_persistDraftValue(finalDraft).catchError((Object _) {}));
    _input.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _peerTypingTimer?.cancel();
    _expiryTimer?.cancel();
    _offlineSyncTimer?.cancel();
    unawaited(_fileTransfer?.close());
    _scroll.dispose();
    unawaited(_session?.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    resizeToAvoidBottomInset: true,
    appBar: AppBar(
      titleSpacing: 0,
      title: Row(children: [
        CircleAvatar(
          radius: 18,
          backgroundImage: _peerAvatarUrl == null || _peerAvatarUrl!.isEmpty ? null : NetworkImage(_peerAvatarUrl!),
          child: _peerAvatarUrl == null || _peerAvatarUrl!.isEmpty
              ? Text(_displayPeerName.trim().isEmpty ? '?' : _displayPeerName.trim().characters.first.toUpperCase())
              : null,
        ),
        const SizedBox(width: 8),
        Expanded(child: Text(_displayPeerName, maxLines: 1, softWrap: false, overflow: TextOverflow.ellipsis)),
      ]),
      actions: [
        IconButton(tooltip: 'Audio call', onPressed: _connecting ? null : () => _startCall('audio'), icon: const Icon(Icons.call_outlined)),
        IconButton(tooltip: 'Video call', onPressed: _connecting ? null : () => _startCall('video'), icon: const Icon(Icons.videocam_outlined)),
        PopupMenuButton<String>(
          tooltip: 'Chat safety options',
          onSelected: (value) {
            if (value == 'expiry') _setDisappearingMessages();
            if (value == 'block') _blockContact();
            if (value == 'unblock') _unblockContact();
            if (value == 'report') _reportContact();
          },
          itemBuilder: (context) => [
            const PopupMenuItem(value: 'expiry', child: Text('Disappearing messages')),
            if (_blockedByMe) const PopupMenuItem(value: 'unblock', child: Text('Unblock contact'))
            else const PopupMenuItem(value: 'block', child: Text('Block contact')),
            const PopupMenuItem(value: 'report', child: Text('Report contact')),
          ],
        ),
        IconButton(
          tooltip: 'Search messages in this conversation',
          onPressed: _messages.isEmpty ? null : _searchMessages,
          icon: const Icon(Icons.search),
        ),
      ],
      bottom: PreferredSize(preferredSize: const Size.fromHeight(42), child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 2, 12, 7),
        child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          Icon(Icons.lock, size: 12, color: Theme.of(context).colorScheme.primary),
          const SizedBox(width: 6),
          Expanded(child: Text(
            _peerTyping ? 'Typing…' : _status,
            style: Theme.of(context).textTheme.labelSmall,
            maxLines: 2,
            softWrap: true,
            overflow: TextOverflow.visible,
            textAlign: TextAlign.center,
          )),
        ]),
      )),
    ),
    body: Column(children: [
      if (_connecting) const LinearProgressIndicator(),
      Expanded(child: CustomPaint(
        painter: _MickeyChatWallpaperPainter(
          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.045),
        ),
        child: _messages.isEmpty
        ? Center(child: Text(_connecting ? 'Establishing encrypted session…' : 'No messages yet. Send your first message.'))
        : Builder(builder: (context) {
          final visibleMessages = _searchQuery.isEmpty
              ? _messages
              : _messages.where((message) => (message['text'] as String? ?? '').toLowerCase().contains(_searchQuery)).toList();
          return Column(children: [
            if (_searchQuery.isNotEmpty)
              Material(color: Theme.of(context).colorScheme.secondaryContainer, child: ListTile(
                dense: true,
                title: Text('${visibleMessages.length} matching message${visibleMessages.length == 1 ? '' : 's'}'),
                subtitle: Text('Search: $_searchQuery', maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: IconButton(tooltip: 'Clear search', onPressed: () => setState(() => _searchQuery = ''), icon: const Icon(Icons.close)),
              )),
            Expanded(child: visibleMessages.isEmpty
              ? const Center(child: Text('No messages match this search.'))
              : ListView.builder(
          controller: _scroll,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          physics: const ClampingScrollPhysics(),
          padding: const EdgeInsets.all(14),
          itemCount: visibleMessages.length,
          itemBuilder: (context, index) {
            final message = visibleMessages[index];
            final mine = message['mine'] == true;
            final sentAt = DateTime.tryParse(message['sent_at']?.toString() ?? '');
            final timeLabel = sentAt == null ? '' : sentAt.toLocal().hour.toString().padLeft(2, '0') + ':' + sentAt.toLocal().minute.toString().padLeft(2, '0');
            final isAttachment = message['attachment_name'] is String;
            return Align(
              alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
              child: GestureDetector(
                onLongPress: () => _messageActions(message),
                child: Column(
                  crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: EdgeInsets.only(
                        left: mine ? 0 : 5,
                        right: mine ? 5 : 0,
                        bottom: 2,
                      ),
                      child: Text(
                        mine ? 'You' : _displayPeerName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Container(
                      margin: const EdgeInsets.symmetric(vertical: 2),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .78),
                      decoration: isAttachment ? null : BoxDecoration(color: mine ? Theme.of(context).colorScheme.primaryContainer : Theme.of(context).colorScheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(17)),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                        if (message['reply_preview'] is String) Container(alignment: Alignment.centerLeft, margin: const EdgeInsets.only(bottom: 6), padding: const EdgeInsets.all(7), decoration: BoxDecoration(color: Theme.of(context).colorScheme.surface.withValues(alpha: .65), borderRadius: BorderRadius.circular(8)), child: Text('Replying to: ${message['reply_preview']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.labelSmall)),
                        Align(alignment: Alignment.centerLeft, child: message['attachment_name'] is String ? _attachmentContent(message) : Text(message['text'] as String? ?? '')),
                        if ((message['reactions'] as List? ?? const []).isNotEmpty) Wrap(spacing: 4, children: (message['reactions'] as List).map((item) => Map<String, dynamic>.from(item as Map)).map((reaction) => Chip(label: Text(reaction['emoji'] as String? ?? ''), visualDensity: VisualDensity.compact, padding: EdgeInsets.zero)).toList()),
                        if (timeLabel.isNotEmpty && !mine) Padding(padding: const EdgeInsets.only(top: 4), child: Text(timeLabel, style: Theme.of(context).textTheme.labelSmall)),
                      ]),
                    ),
                    if (mine) Padding(padding: const EdgeInsets.only(right: 5, top: 8), child: _WebMickeyReceipt(status: message['delivery']?.toString() ?? 'sent', color: Theme.of(context).colorScheme.onSurfaceVariant)),
                    if (timeLabel.isNotEmpty && mine) Padding(padding: const EdgeInsets.only(right: 3), child: Text(timeLabel, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant))),
                  ],
                ),
              ),
            );
          },
        )),
          ]);
        }))),
      if (_replyingTo != null) Material(color: Theme.of(context).colorScheme.secondaryContainer, child: ListTile(dense: true, title: const Text('Replying to'), subtitle: Text(_replyingTo!['text'] as String? ?? '', maxLines: 1, overflow: TextOverflow.ellipsis), trailing: IconButton(tooltip: 'Cancel reply', onPressed: () => setState(() => _replyingTo = null), icon: const Icon(Icons.close)))),
      SafeArea(top: false, child: Padding(padding: const EdgeInsets.fromLTRB(10, 8, 10, 10), child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          IconButton(
            tooltip: 'Attach file (100 MB maximum)',
            onPressed: _session == null || _sending ? null : _pickAttachment,
            icon: const Icon(Icons.attach_file),
          ),
          IconButton(
            tooltip: 'Choose emoji',
            onPressed: _session == null ? null : _chooseEmoji,
            icon: const Icon(Icons.emoji_emotions_outlined),
          ),
          Expanded(child: TextField(controller: _input, minLines: 1, maxLines: 5, textInputAction: TextInputAction.send, onChanged: (_) { _persistDraft().catchError((_) { if (mounted) setState(() => _status = 'Draft could not be saved locally.'); }); final session = _session; if (session != null) unawaited(session.sendTyping(active: _input.text.trim().isNotEmpty)); }, onSubmitted: (_) => _send(), decoration: const InputDecoration(hintText: 'Message', border: OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(24))), contentPadding: EdgeInsets.symmetric(horizontal: 17, vertical: 12)))),
          const SizedBox(width: 8),
          IconButton.filled(tooltip: 'Send message', onPressed: _sending || _session == null ? null : _send, icon: _sending ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.send)),
        ],
      ))),
    ]),
  );
}


class _WebAttachmentMediaPreview extends StatefulWidget {
  const _WebAttachmentMediaPreview({
    required this.name,
    required this.mime,
    required this.loadBytes,
    required this.onShare,
    required this.onDownload,
    required this.onForward,
  });

  final String name;
  final String mime;
  final Future<Uint8List> Function() loadBytes;
  final VoidCallback onShare;
  final VoidCallback onDownload;
  final VoidCallback onForward;

  @override
  State<_WebAttachmentMediaPreview> createState() => _WebAttachmentMediaPreviewState();
}

class _WebAttachmentMediaPreviewState extends State<_WebAttachmentMediaPreview> {
  Uint8List? _bytes;
  VideoPlayerController? _video;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final bytes = await widget.loadBytes();
      if (widget.mime.startsWith('video/')) {
        final controller = VideoPlayerController.networkUrl(Uri.dataFromBytes(bytes, mimeType: widget.mime));
        _video = controller;
        await controller.initialize();
      }
      if (!mounted) return;
      setState(() { _bytes = bytes; _loading = false; });
    } catch (_) {
      if (mounted) setState(() { _error = 'Preview unavailable'; _loading = false; });
    }
  }

  @override
  void dispose() {
    _video?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final actions = Column(mainAxisSize: MainAxisSize.min, children: [
      IconButton(tooltip: 'Share attachment', visualDensity: VisualDensity.compact, onPressed: widget.onShare, icon: const Icon(Icons.share_outlined)),
      IconButton(tooltip: 'Download attachment', visualDensity: VisualDensity.compact, onPressed: widget.onDownload, icon: const Icon(Icons.download_outlined)),
      IconButton(tooltip: 'Forward attachment', visualDensity: VisualDensity.compact, onPressed: widget.onForward, icon: const Icon(Icons.forward_to_inbox_outlined)),
    ]);
    Widget preview;
    if (_loading) {
      preview = const SizedBox(width: 220, height: 160, child: Center(child: CircularProgressIndicator()));
    } else if (_error != null || _bytes == null) {
      preview = SizedBox(width: 220, height: 120, child: Center(child: Text(_error ?? 'Preview unavailable')));
    } else if (widget.mime.startsWith('image/')) {
      preview = ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Image.memory(_bytes!, width: 220, height: 220, fit: BoxFit.contain,
          errorBuilder: (_, __, ___) => const SizedBox(width: 220, height: 140, child: Center(child: Icon(Icons.broken_image_outlined, size: 40)))),
      );
    } else {
      final controller = _video!;
      preview = ClipRRect(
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
                  if (controller.value.isPlaying) { await controller.pause(); } else { await controller.play(); }
                  if (mounted) setState(() {});
                },
                icon: Icon(controller.value.isPlaying ? Icons.pause_circle_filled : Icons.play_circle_fill),
              ),
            ]),
          ),
        ),
      );
    }
    return Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.center, children: [
      actions,
      const SizedBox(width: 8),
      Flexible(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        preview,
        const SizedBox(height: 5),
        SizedBox(width: 220, child: Text(widget.name, maxLines: 1, overflow: TextOverflow.ellipsis)),
      ])),
    ]);
  }
}
