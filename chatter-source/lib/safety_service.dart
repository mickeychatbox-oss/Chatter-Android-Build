import 'package:supabase_flutter/supabase_flutter.dart';

/// Account-level blocking and user reporting, enforced by Supabase RLS/RPCs.
class SafetyService {
  SafetyService({SupabaseClient? client})
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;

  String get _userId {
    final id = _client.auth.currentUser?.id;
    if (id == null) throw StateError('Sign in before changing safety settings.');
    return id;
  }

  Future<void> blockUser(String userId) async {
    if (userId.isEmpty || userId == _userId) {
      throw ArgumentError.value(userId, 'userId', 'Choose another account.');
    }
    await _client.rpc('block_user', params: {'target_user_id': userId});
  }

  Future<void> unblockUser(String userId) async {
    if (userId.isEmpty || userId == _userId) {
      throw ArgumentError.value(userId, 'userId', 'Invalid account.');
    }
    await _client.rpc('unblock_user', params: {'target_user_id': userId});
  }

  Future<bool> isBlocked(String userId) async {
    if (userId.isEmpty || userId == _userId) return false;
    final rows = await _client
        .from('user_blocks')
        .select('blocked_id')
        .eq('blocker_id', _userId)
        .eq('blocked_id', userId)
        .limit(1);
    return (rows as List).isNotEmpty;
  }

  Future<Set<String>> blockedUserIds() async {
    final rows = await _client
        .from('user_blocks')
        .select('blocked_id')
        .eq('blocker_id', _userId);
    return (rows as List)
        .map((row) => (row as Map<String, dynamic>)['blocked_id'] as String)
        .toSet();
  }

  Future<void> reportUser({
    required String reportedUserId,
    required String reason,
    String details = '',
  }) async {
    const reasons = {
      'spam',
      'harassment',
      'impersonation',
      'inappropriate_content',
      'other',
    };
    if (reportedUserId.isEmpty || reportedUserId == _userId) {
      throw ArgumentError.value(reportedUserId, 'reportedUserId', 'Invalid account.');
    }
    if (!reasons.contains(reason)) {
      throw ArgumentError.value(reason, 'reason', 'Choose a supported report reason.');
    }
    if (details.length > 1000) {
      throw ArgumentError.value(details.length, 'details', 'Report details must be 1,000 characters or fewer.');
    }
    await _client.from('user_reports').insert({
      'reporter_id': _userId,
      'reported_user_id': reportedUserId,
      'reason': reason,
      'details': details.trim(),
    });
  }
}
