import 'dart:async';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'group_message_crypto.dart';

/// Database operations for group conversations. The caller must encrypt each
/// message envelope on-device before calling sendEncryptedEnvelope().
class GroupChatService {
  GroupChatService({SupabaseClient? client}) : _client = client ?? Supabase.instance.client;
  final SupabaseClient _client;

  String get _userId {
    final id = _client.auth.currentUser?.id;
    if (id == null) throw StateError('Sign in before using group chats.');
    return id;
  }

  Future<Map<String, dynamic>> createGroup({
    required String title,
    required List<String> memberIds,
  }) async {
    final normalized = title.trim();
    if (normalized.isEmpty || normalized.length > 80) {
      throw ArgumentError.value(title, 'title', 'Group name must contain 1–80 characters.');
    }
    final members = memberIds.toSet()..remove(_userId);
    if (members.length > 99) throw ArgumentError('A group can contain at most 100 members.');
    final groupId = await _client.rpc('create_chat_group', params: {
      'p_title': normalized,
      'p_member_ids': members.toList(),
    });
    final group = await _client.from('chat_groups').select().eq('id', groupId).single();
    return Map<String, dynamic>.from(group);
  }

  Future<List<Map<String, dynamic>>> myGroups() async {
    final rows = await _client.from('chat_group_members')
        .select('group_id, role, joined_at, chat_groups(id,title,created_by,created_at)')
        .eq('user_id', _userId)
        .isFilter('left_at', null)
        .order('joined_at', ascending: false);
    return rows.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  Future<List<Map<String, dynamic>>> members(String groupId) async {
    final rows = await _client.rpc('list_chat_group_members', params: {'p_group_id': groupId}) as List;
    return rows.map((row) => Map<String, dynamic>.from(row as Map)).toList();
  }

  Future<void> addMembers(String groupId, List<String> userIds) async {
    final ids = userIds.toSet()..removeWhere((id) => id.isEmpty);
    if (ids.isEmpty) return;
    await _client.rpc('add_chat_group_members', params: {
      'p_group_id': groupId,
      'p_member_ids': ids.toList(),
    });
    // The guarded RPC triggers rekey-required on every new or rejoined member.
    // Only the owner can create recipient key envelopes; admins can add people,
    // then the owner rotates the key the next time they open this group.
    final group = await _client.from('chat_groups')
        .select('created_by').eq('id', groupId).single();
    if (group['created_by'] == _userId) {
      await GroupMessageCrypto.open(
        client: _client,
        groupId: groupId,
        initializeIfOwner: true,
      );
    }
  }

  Future<void> leaveGroup(String groupId) async {
    await _client.rpc('leave_chat_group', params: {'p_group_id': groupId});
  }

  Future<void> sendEncryptedEnvelope({
    required String groupId,
    required String messageId,
    required Map<String, dynamic> encryptedEnvelope,
    DateTime? sentAt,
  }) async {
    await _client.from('chat_group_messages').insert({
      'id': messageId,
      'group_id': groupId,
      'sender_id': _userId,
      'encrypted_envelope': encryptedEnvelope,
      if (sentAt != null) 'sent_at': sentAt.toUtc().toIso8601String(),
    });
  }

  Stream<List<Map<String, dynamic>>> watchEncryptedMessages(String groupId) {
    return _client.from('chat_group_messages')
        .stream(primaryKey: ['id'])
        .eq('group_id', groupId)
        .order('sent_at')
        .map((rows) => rows.map((row) => Map<String, dynamic>.from(row)).toList());
  }

  Future<void> recordReceipt({
    required String messageId,
    required String status,
  }) async {
    if (!const {'delivered', 'read'}.contains(status)) {
      throw ArgumentError.value(status, 'status');
    }
    await _client.from('chat_group_message_receipts').upsert({
      'message_id': messageId,
      'user_id': _userId,
      'status': status,
    }, onConflict: 'message_id,user_id,status');
  }

  Future<List<Map<String,dynamic>>> reactions(String messageId) async {
    final rows=await _client.from('chat_group_message_reactions')
      .select('message_id,user_id,emoji,created_at').eq('message_id',messageId);
    return rows.map((r)=>Map<String,dynamic>.from(r)).toList();
  }

  Stream<List<Map<String,dynamic>>> watchReactions(String messageId) {
    return _client.from('chat_group_message_reactions')
      .stream(primaryKey:['message_id','user_id','emoji'])
      .eq('message_id',messageId)
      .map((rows)=>rows.map((r)=>Map<String,dynamic>.from(r)).toList());
  }

  Future<void> toggleReaction(String messageId,String emoji) async {
    final existing=await _client.from('chat_group_message_reactions').select('message_id')
      .eq('message_id',messageId).eq('user_id',_userId).eq('emoji',emoji).maybeSingle();
    if(existing!=null) {
      await _client.from('chat_group_message_reactions').delete()
        .eq('message_id',messageId).eq('user_id',_userId).eq('emoji',emoji);
    } else {
      await _client.from('chat_group_message_reactions').insert({'message_id':messageId,'user_id':_userId,'emoji':emoji});
    }
  }

  Future<List<Map<String,dynamic>>> pinnedMessages(String groupId) async {
    final rows=await _client.from('chat_group_pins')
      .select('group_id,message_id,pinned_by,created_at,chat_group_messages(id,sender_id,sent_at,encrypted_envelope)')
      .eq('group_id',groupId).order('created_at',ascending:false);
    return rows.map((r)=>Map<String,dynamic>.from(r)).toList();
  }

  Future<void> togglePin(String groupId,String messageId) async {
    final existing=await _client.from('chat_group_pins').select('message_id')
      .eq('group_id',groupId).eq('message_id',messageId).maybeSingle();
    if(existing!=null) {
      await _client.from('chat_group_pins').delete().eq('group_id',groupId).eq('message_id',messageId);
    } else {
      await _client.from('chat_group_pins').insert({'group_id':groupId,'message_id':messageId,'pinned_by':_userId});
    }
  }

  Future<List<Map<String, dynamic>>> receipts(String messageId) async {
    final rows = await _client.from('chat_group_message_receipts')
        .select('message_id,user_id,status,occurred_at')
        .eq('message_id', messageId)
        .order('occurred_at');
    return rows.map((row) => Map<String, dynamic>.from(row)).toList();
  }
}
