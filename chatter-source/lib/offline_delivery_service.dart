import 'package:supabase_flutter/supabase_flutter.dart';

import 'backend_retry.dart';
import 'single_flight_future_cache.dart';

/// Client API for the temporary offline queue.
///
/// IMPORTANT: [ciphertext] must be produced by the app's reviewed end-to-end
/// encryption layer before this service is called. This class deliberately
/// accepts no plaintext message field and never encrypts or decrypts content.
class OfflineDeliveryService {
  OfflineDeliveryService({SupabaseClient? client})
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;

  // A live conversation session and the shell's background inbox sync can
  // target the same recipient/sender pair. Share the in-flight operation so
  // the same envelope is never persisted twice by two session instances.
  static final SingleFlightFutureCache<String, int> _deliveryRuns =
      SingleFlightFutureCache<String, int>();

  String get _userId {
    final id = _client.auth.currentUser?.id;
    if (id == null) throw StateError('Sign in before using offline delivery.');
    return id;
  }

  /// Queue a client-encrypted message for one contact.
  /// A push is best-effort: a notification failure never loses the queued
  /// envelope. The push function sends a generic alert, never message text.
  Future<String> enqueue({
    required String recipientId,
    required String clientMessageId,
    required String ciphertext,
    required String nonce,
    required int protocolVersion,
  }) async {
    final senderId = _userId;
    if (recipientId == senderId) {
      throw ArgumentError('A message cannot be sent to the same account.');
    }
    if (ciphertext.trim().isEmpty || ciphertext.length > 65536) {
      throw ArgumentError.value(
        ciphertext.length,
        'ciphertext',
        'invalid encrypted payload size',
      );
    }
    if (nonce.length < 16 || nonce.length > 128) {
      throw ArgumentError.value(nonce.length, 'nonce', 'invalid nonce length');
    }
    if (protocolVersion < 1) {
      throw ArgumentError.value(protocolVersion, 'protocolVersion');
    }

    // Use the narrowly scoped RPC instead of a direct table INSERT. The
    // database derives sender_id from auth.uid() and validates contact access.
    final params = {
      'target_recipient_id': recipientId,
      'target_client_message_id': clientMessageId,
      'target_ciphertext': ciphertext,
      'target_nonce': nonce,
      'target_protocol_version': protocolVersion,
    };
    // The RPC is idempotent on (sender_id, client_message_id). If the server
    // committed but the response was lost, a retry returns the original ID.
    final inserted = await BackendRetry.run(
      () => _client.rpc('enqueue_message_envelope', params: params),
    );
    final envelopeId = inserted as String;
    try {
      await notifyRecipient(envelopeId);
    } catch (_) {
      // The envelope remains queued. The recipient will fetch it on next sync.
    }
    return envelopeId;
  }

  /// Read unexpired encrypted envelopes addressed to the signed-in account.
  Future<List<Map<String, dynamic>>> fetchPending({int limit = 100, int offset = 0, String? senderId}) async {
    if (limit < 1 || limit > 100) {
      throw ArgumentError.value(limit, 'limit', 'must be between 1 and 100');
    }
    if (offset < 0 || offset > 100000) {
      throw ArgumentError.value(offset, 'offset', 'must be between 0 and 100000');
    }
    final userId = _userId;
    // Expiry is enforced in the SELECT below and by database cleanup. Do not
    // make inbox reads depend on a separate purge RPC succeeding first.
    final rows = await BackendRetry.run(() {
      var query = _client
          .from('message_envelopes')
          .select(
            'id,sender_id,client_message_id,ciphertext,nonce,protocol_version,created_at,expires_at',
          )
          .eq('recipient_id', userId);
      if (senderId != null) query = query.eq('sender_id', senderId);
      return query
          .gt('expires_at', DateTime.now().toUtc().toIso8601String())
          .order('created_at')
          .order('id')
          .range(offset, offset + limit - 1);
    });
    return List<Map<String, dynamic>>.from(rows);
  }

  /// Acknowledge only after decryption and durable local persistence succeed.
  Future<void> acknowledge(String envelopeId) async {
    final userId = _userId;
    await BackendRetry.run(() => _client
        .from('message_envelopes')
        .delete()
        .eq('id', envelopeId)
        .eq('recipient_id', userId));
  }

  /// Process pending envelopes in order. The callback must decrypt and save
  /// each message locally; failed items remain queued for the next sync.
  Future<int> deliverPending({
    required Future<void> Function(Map<String, dynamic> envelope)
        decryptAndPersistLocally,
    int limit = 100,
    String? senderId,
    void Function(Object error, Map<String, dynamic> envelope)? onError,
  }) {
    final recipientId = _userId;
    final lockKey = '$recipientId:${senderId ?? '*'}';
    return _deliveryRuns.run(
      lockKey,
      () => _deliverPendingUnlocked(
        decryptAndPersistLocally: decryptAndPersistLocally,
        limit: limit,
        senderId: senderId,
        onError: onError,
      ),
    );
  }

  Future<int> _deliverPendingUnlocked({
    required Future<void> Function(Map<String, dynamic> envelope)
        decryptAndPersistLocally,
    required int limit,
    required String? senderId,
    required void Function(Object error, Map<String, dynamic> envelope)? onError,
  }) async {
    // Snapshot every page before processing. A fixed first-page fetch can
    // permanently starve later messages when the first 100 envelopes remain
    // queued because one of them repeatedly fails decryption or local save.
    // Fetching the snapshot first also keeps offsets stable while successful
    // envelopes are acknowledged (and removed) below.
    final pending = <Map<String, dynamic>>[];
    var offset = 0;
    while (true) {
      final page = await fetchPending(
        limit: limit,
        offset: offset,
        senderId: senderId,
      );
      pending.addAll(page);
      if (page.length < limit || offset >= 100000) break;
      offset += page.length;
    }
    var delivered = 0;
    for (final envelope in pending) {
      try {
        await decryptAndPersistLocally(envelope);
        await acknowledge(envelope['id'] as String);
        delivered += 1;
      } catch (error) {
        // Do not delete an envelope that could not be saved locally.
        onError?.call(error, envelope);
      }
    }
    return delivered;
  }

  /// Register this installation's FCM token after Firebase Messaging has
  /// initialized and the user has granted notification permission.
  Future<String> registerPushToken({
    required String token,
    required String platform,
    String deviceLabel = 'Mickey Chatbox',
  }) async {
    final result = await BackendRetry.run(() => _client.rpc('register_push_device', params: {
      'target_fcm_token': token,
      'target_platform': platform,
      'target_device_label': deviceLabel,
    }));
    return result as String;
  }

  /// Remove this installation's token on sign-out or notification opt-out.
  Future<void> unregisterPushToken(String token) async {
    final userId = _userId;
    await _client
        .from('push_devices')
        .delete()
        .eq('user_id', userId)
        .eq('fcm_token', token);
  }

  /// Ask the server to send a generic push alert. Message text is never sent
  /// to FCM. A missing FCM service-account secret returns a configuration error.
  Future<void> notifyRecipient(String envelopeId) async {
    await BackendRetry.run(() => _client.functions.invoke(
      'send-message-push',
      body: {'envelope_id': envelopeId},
    ));
  }
}
