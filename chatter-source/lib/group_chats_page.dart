import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:file_picker/file_picker.dart';
import 'package:share_plus/share_plus.dart';
import 'group_chat_service.dart';
import 'group_call_service.dart';
import 'group_message_crypto.dart';
import 'mickey_call_screen.dart';
import 'live_chat_session.dart';
import 'group_chat_details_page.dart';
import 'group_attachment_service.dart';

class GroupChatsPage extends StatefulWidget {
  const GroupChatsPage({super.key});
  @override
  State<GroupChatsPage> createState() => _GroupChatsPageState();
}

class _GroupChatsPageState extends State<GroupChatsPage> {
  final _service = GroupChatService();
  List<Map<String, dynamic>> _groups = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final groups = await _service.myGroups();
      if (mounted) setState(() { _groups = groups; _loading = false; });
    } catch (error) {
      if (mounted) setState(() { _error = 'Could not load groups: $error'; _loading = false; });
    }
  }

  Future<void> _createGroup() async {
    final contacts = await Supabase.instance.client.rpc('list_my_contacts') as List;
    final people = contacts.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final title = TextEditingController();
    final selected = <String>{};
    final memberIds = await showDialog<List<String>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(builder: (context, refresh) => AlertDialog(
        title: const Text('Create group'),
        content: SizedBox(width: 420, height: 420, child: Column(children: [
          TextField(controller: title, autofocus: true, maxLength: 80, decoration: const InputDecoration(labelText: 'Group name', border: OutlineInputBorder())),
          const SizedBox(height: 8),
          const Align(alignment: Alignment.centerLeft, child: Text('Add members')),
          Expanded(child: people.isEmpty
            ? const Center(child: Text('Add contacts before creating a group.'))
            : ListView(children: [for (final person in people)
                CheckboxListTile(
                  value: selected.contains(person['id']),
                  title: Text((person['display_name'] as String? ?? 'Mickey user').trim(), softWrap: true),
                  onChanged: (value) => refresh(() {
                    final id = person['id'] as String;
                    if (value == true) selected.add(id); else selected.remove(id);
                  }),
                ),
              ])),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(onPressed: () {
            if (title.text.trim().isEmpty || selected.isEmpty) return;
            Navigator.pop(dialogContext, selected.toList());
          }, child: const Text('Create')),
        ],
      )),
    );
    final groupTitle = title.text.trim();
    title.dispose();
    if (memberIds == null || !mounted) return;
    try {
      final client = Supabase.instance.client;
      await GroupMessageCrypto.ensureIdentity(client);
      await GroupMessageCrypto.verifyMemberKeys(client, memberIds);
      final group = await _service.createGroup(title: groupTitle, memberIds: memberIds);
      final groupId = group['id'] as String;
      final crypto = await GroupMessageCrypto.open(client: Supabase.instance.client, groupId: groupId, initializeIfOwner: true);
      if (!mounted) return;
      await Navigator.push(context, MaterialPageRoute(builder: (_) => GroupConversationPage(
        groupId: groupId, title: groupTitle, crypto: crypto,
      )));
      await _load();
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Group creation failed: $error')));
    }
  }

  Future<void> _openGroup(Map<String, dynamic> row) async {
    final group = Map<String, dynamic>.from(row['chat_groups'] as Map);
    try {
      final crypto = await GroupMessageCrypto.open(client: Supabase.instance.client, groupId: group['id'] as String, initializeIfOwner: true);
      if (!mounted) return;
      await Navigator.push(context, MaterialPageRoute(builder: (_) => GroupConversationPage(
        groupId: group['id'] as String, title: group['title'] as String, crypto: crypto,
      )));
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not open group securely: $error')));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Group chats'), actions: [
      IconButton(tooltip: 'Refresh groups', onPressed: _load, icon: const Icon(Icons.refresh)),
      IconButton(tooltip: 'Create group', onPressed: _createGroup, icon: const Icon(Icons.group_add)),
    ]),
    floatingActionButton: FloatingActionButton.extended(onPressed: _createGroup, icon: const Icon(Icons.group_add), label: const Text('New group')),
    body: _loading ? const Center(child: CircularProgressIndicator())
      : _error != null ? Center(child: Text(_error!))
      : _groups.isEmpty ? const Center(child: Text('No groups yet. Create a group to start chatting.'))
      : RefreshIndicator(onRefresh: _load, child: ListView.separated(
          itemCount: _groups.length,
          separatorBuilder: (_, __) => const Divider(height: 1),
          itemBuilder: (context, index) {
            final row = _groups[index];
            final group = Map<String, dynamic>.from(row['chat_groups'] as Map);
            return ListTile(
              leading: const CircleAvatar(child: Icon(Icons.groups)),
              title: Text(group['title'] as String? ?? 'Group', softWrap: true),
              subtitle: Text('Role: ${row['role'] ?? 'member'} · End-to-end encrypted', maxLines: 2, overflow: TextOverflow.ellipsis),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _openGroup(row),
            );
          },
        )),
  );
}

class GroupConversationPage extends StatefulWidget {
  const GroupConversationPage({super.key, required this.groupId, required this.title, required this.crypto});
  final String groupId;
  final String title;
  final GroupMessageCrypto crypto;
  @override
  State<GroupConversationPage> createState() => _GroupConversationPageState();
}

class _GroupConversationPageState extends State<GroupConversationPage> {
  final _service = GroupChatService();
  final _calls = GroupCallService();
  final _attachments = GroupAttachmentService();
  late GroupMessageCrypto _crypto;
  final _text = TextEditingController();
  late final Stream<List<Map<String, dynamic>>> _messages;
  final Set<String> _receiptedMessageIds = {};
  bool _sending = false;
  String? _error;
  StreamSubscription<List<Map<String, dynamic>>>? _incomingCalls;
  final Set<String> _handledCalls = {};
  late String _groupTitle;
  final Map<String,String> _memberNames = {};
  String? _myRole;
  bool get _canPin => _myRole == 'owner' || _myRole == 'admin';

  @override
  void initState() {
    super.initState();
    _groupTitle = widget.title;
    _crypto = widget.crypto;
    unawaited(_loadMemberNames());
    _messages = _service.watchEncryptedMessages(widget.groupId);
    _incomingCalls = Supabase.instance.client.from('call_rooms')
        .stream(primaryKey: ['id'])
        .eq('group_id', widget.groupId)
        .listen((rows) {
      for (final row in rows) {
        final id = row['id']?.toString();
        if (id == null || !const {'ringing', 'active'}.contains(row['status']) || row['created_by'] == Supabase.instance.client.auth.currentUser?.id || !_handledCalls.add(id)) continue;
        unawaited(_showIncomingGroupCall(row));
      }
    }, onError: (Object _) {});
  }

  Future<void> _loadMemberNames() async {
    try {
      final members=await _service.members(widget.groupId);
      for(final m in members) {
        final nickname=(m['nickname'] as String?)?.trim();
        final id=m['user_id'] as String;
        _memberNames[id]=(nickname!=null&&nickname.isNotEmpty?nickname:(m['display_name'] as String? ?? 'Member'));
        if(id==Supabase.instance.client.auth.currentUser?.id) _myRole=m['role'] as String?;
      }
      if(mounted) setState((){});
    } catch(_) {}
  }

  Future<void> _showIncomingGroupCall(Map<String, dynamic> call) async {
    if (!mounted) return;
    final roomId = call['id'] as String;
    final mediaType = call['media_type'] as String? ?? 'audio';
    final accept = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: Text(mediaType == 'video' ? 'Incoming group video call' : 'Incoming group audio call'),
        content: Text('A member started a call in $_groupTitle.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Decline')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Join')),
        ],
      ),
    );
    if (!mounted) return;
    if (accept == true) {
      final members = await _service.members(widget.groupId);
      final ids = members.map((m) => m['user_id'] as String).where((id) => id != Supabase.instance.client.auth.currentUser?.id).toList();
      await Navigator.push(context, MaterialPageRoute(builder: (_) => MickeyCallScreen(
        roomId: roomId, participantIds: ids, mediaType: mediaType, initiator: false,
      )));
    } else {
      try { await _calls.leave(roomId); } catch (_) {}
    }
  }

  @override
  void dispose() { unawaited(_incomingCalls?.cancel()); _text.dispose(); super.dispose(); }

  Future<void> _shareFile() async {
    if (_sending) return;
    try {
      final file = await FilePicker.pickFile();
      if (file == null) return;
      final bytes = await file.readAsBytes();
      setState(() { _sending = true; _error = null; });
      final extension = file.name.contains('.') ? file.name.split('.').last : 'file';
      final metadata = await _attachments.upload(
        sourceBytes: bytes, groupId: widget.groupId, name: file.name,
        kind: extension,
      );
      final id = LiveChatSession.newMessageId();
      final encrypted = await _crypto.encrypt(id, jsonEncode(metadata));
      await _service.sendEncryptedEnvelope(groupId: widget.groupId, messageId: id, encryptedEnvelope: encrypted);
    } catch (error) {
      if (mounted) setState(() => _error = 'Attachment was not shared: $error');
    } finally { if (mounted) setState(() => _sending = false); }
  }

  Future<void> _openSharedFiles() async {
    try {
      final rows = await _service.watchEncryptedMessages(widget.groupId).first;
      final files = <Map<String,dynamic>>[];
      for (final row in rows) {
        try {
          final clear = await _decrypt(row);
          final value = jsonDecode(clear);
          if (value is Map && value['kind'] == 'group_attachment') files.add(Map<String,dynamic>.from(value));
        } catch (_) {}
      }
      if (!mounted) return;
      await showModalBottomSheet<void>(context: context, isScrollControlled: true, builder: (ctx) => SafeArea(
        child: SizedBox(height: MediaQuery.of(ctx).size.height * .65, child: Column(children: [
          ListTile(title: const Text('Shared media and files'),subtitle: Text('${files.length} items'),trailing: IconButton(icon: const Icon(Icons.close),onPressed:()=>Navigator.pop(ctx))),
          const Divider(height: 1),
          Expanded(child: files.isEmpty ? const Center(child: Text('No shared files yet.')) : ListView.builder(
            itemCount: files.length, itemBuilder: (ctx,i) { final file=files[i]; return ListTile(
              leading: const Icon(Icons.insert_drive_file_outlined),
              title: Text(file['name'] as String? ?? 'Attachment',maxLines:1,overflow:TextOverflow.ellipsis),
              subtitle: Text('${((file['size'] as num? ?? 0)/1024/1024).toStringAsFixed(1)} MB'),
              trailing: IconButton(icon: const Icon(Icons.download),onPressed:() async {
                try { final bytes=await _attachments.downloadBytes(file,groupId:widget.groupId); await SharePlus.instance.share(ShareParams(
                  files: [XFile.fromData(bytes)],
                  fileNameOverrides: [file['name'] as String? ?? 'attachment'],
                  text: file['name'] as String?,
                )); }
                catch(e) { if(mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Download failed: $e'))); }
              }),
            ); },
          ))
        ])),
      ));
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not load shared files: $error')));
    }
  }

  Future<void> _searchGroup() async {
    final controller=TextEditingController();
    final query=await showDialog<String>(context:context,builder:(ctx)=>AlertDialog(
      title:const Text('Search this group'),
      content:TextField(controller:controller,autofocus:true,decoration:const InputDecoration(hintText:'Search messages')),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Cancel')),
        FilledButton(onPressed:()=>Navigator.pop(ctx,controller.text.trim()),child:const Text('Search'))]));
    controller.dispose();
    if(query==null||query.isEmpty) return;
    try {
      final rows=await _service.watchEncryptedMessages(widget.groupId).first;
      final matches=<Map<String,dynamic>>[];
      for(final row in rows) {
        try { final clear=await _decrypt(row); if(clear.toLowerCase().contains(query.toLowerCase())) matches.add({...row,'clear_text':clear}); } catch(_){}
      }
      if(!mounted) return;
      await showModalBottomSheet<void>(context:context,isScrollControlled:true,builder:(ctx)=>SafeArea(
        child:SizedBox(height:MediaQuery.of(ctx).size.height*.65,child:Column(children:[
          ListTile(title:Text('Search results for “$query”'),subtitle:Text('${matches.length} matches'),trailing:IconButton(icon:const Icon(Icons.close),onPressed:()=>Navigator.pop(ctx))),
          const Divider(height:1),
          Expanded(child:matches.isEmpty?const Center(child:Text('No matching messages.')):ListView.builder(
            itemCount:matches.length,itemBuilder:(ctx,i)=>ListTile(
              title:Text(matches[i]['clear_text'] as String,maxLines:3,overflow:TextOverflow.ellipsis),
              subtitle:Text((matches[i]['sent_at']??'').toString()),
            ))),
        ]))));
    } catch(e) { if(mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Search failed: $e'))); }
  }

  Future<void> _openGroupDetails() async {
    final result = await Navigator.push<String>(context, MaterialPageRoute(builder: (_) =>
      GroupChatDetailsPage(groupId: widget.groupId, initialTitle: _groupTitle, onOpenSharedFiles: _openSharedFiles)));
    if (result == '__left__' && mounted) { Navigator.pop(context); return; }
    if (result != null && mounted) setState(() => _groupTitle = result);
    if (!mounted) return;
    await _loadMemberNames();
    try {
      final refreshed = await GroupMessageCrypto.open(
        client: Supabase.instance.client,
        groupId: widget.groupId,
        initializeIfOwner: true,
      );
      if (mounted) setState(() { _crypto = refreshed; _error = null; });
    } catch (error) {
      if (mounted) setState(() => _error = 'Group membership changed. The owner must reopen this group to refresh encryption keys: $error');
    }
  }

  Future<void> _send() async {
    final text = _text.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() { _sending = true; _error = null; });
    try {
      final id = LiveChatSession.newMessageId();
      final encrypted = await _crypto.encrypt(id, text);
      await _service.sendEncryptedEnvelope(groupId: widget.groupId, messageId: id, encryptedEnvelope: encrypted);
      _text.clear();
    } catch (error) {
      if (mounted) setState(() => _error = 'Message was not sent: $error');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _startGroupCall(String mediaType) async {
    try {
      final members = await _service.members(widget.groupId);
      final self = Supabase.instance.client.auth.currentUser?.id;
      final ids = members.map((m) => m['user_id'] as String).where((id) => id != self).toList();
      if (ids.isEmpty) throw StateError('Add at least one other member before calling.');
      final roomId = await _calls.createGroupCall(groupId: widget.groupId, mediaType: mediaType, memberIds: ids);
      if (!mounted) return;
      await Navigator.push(context, MaterialPageRoute(builder: (_) => MickeyCallScreen(
        roomId: roomId, participantIds: ids, mediaType: mediaType, initiator: true,
      )));
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not start group call: $error')));
    }
  }

  Future<String> _decrypt(Map<String, dynamic> row) async {
    final envelope = Map<String, dynamic>.from(row['encrypted_envelope'] as Map);
    return _crypto.decrypt(envelope);
  }

  Future<void> _showMessageActions(Map<String,dynamic> row) async {
    final action=await showModalBottomSheet<String>(context:context,builder:(ctx)=>SafeArea(child:Column(
      mainAxisSize:MainAxisSize.min,children:[
        ListTile(leading:const Icon(Icons.add_reaction_outlined),title:const Text('Add reaction'),onTap:()=>Navigator.pop(ctx,'react')),
        if(_canPin) ListTile(leading:const Icon(Icons.push_pin_outlined),title:const Text('Pin or unpin message'),onTap:()=>Navigator.pop(ctx,'pin')),
      ])));
    if(action=='react') {
      final emoji=await showModalBottomSheet<String>(context:context,builder:(ctx)=>SafeArea(child:Padding(
        padding:const EdgeInsets.all(16),child:Wrap(spacing:12,children:[
          for(final e in ['👍','❤️','😂','😮','😢','🙏','🎉','🔥']) InkWell(onTap:()=>Navigator.pop(ctx,e),child:Padding(padding:const EdgeInsets.all(8),child:Text(e,style:const TextStyle(fontSize:28))))
        ]))));
      if(emoji!=null) { try { await _service.toggleReaction(row['id'] as String,emoji); if(mounted) setState((){}); } catch(e) { if(mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Reaction failed: $e'))); } }
    }
    if(action=='pin') {
      try { await _service.togglePin(widget.groupId,row['id'] as String); if(mounted) { setState((){}); ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Pinned messages updated'))); } }
      catch(e) { if(mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Could not pin message: $e'))); }
    }
  }

  Widget _reactionBar(String messageId) => StreamBuilder<List<Map<String,dynamic>>>(
    stream:_service.watchReactions(messageId),
    builder:(context,snapshot) {
      final rows=snapshot.data??const <Map<String,dynamic>>[];
      if(rows.isEmpty) return const SizedBox.shrink();
      final grouped=<String,List<Map<String,dynamic>>>{};
      for(final r in rows) { (grouped[r['emoji'] as String]??= <Map<String,dynamic>>[]).add(r); }
      return Padding(padding:const EdgeInsets.only(top:6),child:Wrap(spacing:4,runSpacing:2,children:[
        for(final entry in grouped.entries) ActionChip(
          visualDensity:VisualDensity.compact,
          label:Text('${entry.key} ${entry.value.length}'),
          onPressed:() async { try { await _service.toggleReaction(messageId,entry.key); } catch(_){} },
        )
      ]));
    },
  );

  Future<void> _showPinnedMessages() async {
    try {
      final rows=await _service.pinnedMessages(widget.groupId);
      if(!mounted) return;
      final items=<Map<String,dynamic>>[];
      for(final row in rows) {
        final raw=row['chat_group_messages'];
        if(raw is Map) {
          try { items.add({...row,'clear_text':await _decrypt(Map<String,dynamic>.from(raw))}); } catch(_) {}
        }
      }
      if(!mounted) return;
      await showModalBottomSheet<void>(context:context,isScrollControlled:true,builder:(ctx)=>SafeArea(
        child:SizedBox(height:MediaQuery.of(ctx).size.height*.6,child:Column(children:[
          ListTile(title:const Text('Pinned messages'),subtitle:Text('${items.length} pinned'),trailing:IconButton(icon:const Icon(Icons.close),onPressed:()=>Navigator.pop(ctx))),
          const Divider(height:1),
          Expanded(child:items.isEmpty?const Center(child:Text('No pinned messages.')):ListView(children:[
            for(final item in items) ListTile(leading:const Icon(Icons.push_pin),title:Text(item['clear_text'] as String,maxLines:3,overflow:TextOverflow.ellipsis),subtitle:Text((item['created_at']??'').toString()))
          ]))
        ]))));
    } catch(e) { if(mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Could not load pinned messages: $e'))); }
  }

  Widget _messageContent(String clear) {
    try {
      final value = jsonDecode(clear);
      if (value is Map && value['kind'] == 'group_attachment') {
        final file = Map<String,dynamic>.from(value);
        return ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.insert_drive_file_outlined),
          title: Text(file['name'] as String? ?? 'Shared file', maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text('${((file['size'] as num? ?? 0)/1024/1024).toStringAsFixed(1)} MB · Encrypted'),
          trailing: const Icon(Icons.download),
          onTap: () async {
            try { final bytes=await _attachments.downloadBytes(file,groupId:widget.groupId); await SharePlus.instance.share(ShareParams(
                files: [XFile.fromData(bytes)],
                fileNameOverrides: [file['name'] as String? ?? 'attachment'],
                text: file['name'] as String?,
              )); }
            catch(e) { if(mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Download failed: $e'))); }
          },
        );
      }
    } catch (_) {}
    return Text(clear);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(_groupTitle, maxLines: 1, overflow: TextOverflow.ellipsis), actions: [
      IconButton(tooltip: 'Group audio call', onPressed: () => _startGroupCall('audio'), icon: const Icon(Icons.call_outlined)),
      IconButton(tooltip: 'Group video call', onPressed: () => _startGroupCall('video'), icon: const Icon(Icons.videocam_outlined)),
      PopupMenuButton<String>(tooltip: 'Group menu', onSelected: (value) {
        if (value == 'details') _openGroupDetails();
        if (value == 'shared') _openSharedFiles();
        if (value == 'search') _searchGroup();
        if (value == 'pinned') _showPinnedMessages();
      }, itemBuilder: (_) => const [
        PopupMenuItem(value: 'details', child: ListTile(leading: Icon(Icons.groups_outlined), title: Text('Group members and settings'))),
        PopupMenuItem(value: 'shared', child: ListTile(leading: Icon(Icons.folder_shared_outlined), title: Text('Shared media and files'))),
        PopupMenuItem(value: 'search', child: ListTile(leading: Icon(Icons.search), title: Text('Search messages'))),
        PopupMenuItem(value: 'pinned', child: ListTile(leading: Icon(Icons.push_pin_outlined), title: Text('Pinned messages'))),
      ]),
    ]),
    body: Column(children: [
      Expanded(child: StreamBuilder<List<Map<String, dynamic>>>(
        stream: _messages,
        builder: (context, snapshot) {
          if (snapshot.hasError) return Center(child: Text('Could not load group messages: ${snapshot.error}'));
          if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
          final rows = snapshot.data!;
          final selfId = Supabase.instance.client.auth.currentUser?.id;
          for (final row in rows) {
            final id = row['id']?.toString();
            if (id != null && row['sender_id'] != selfId && _receiptedMessageIds.add(id)) {
              unawaited(_service.recordReceipt(messageId: id, status: 'delivered').catchError((_) {}));
              unawaited(_service.recordReceipt(messageId: id, status: 'read').catchError((_) {}));
            }
          }
          if (rows.isEmpty) return const Center(child: Text('This group is ready. Send the first message.'));
          return ListView.builder(
            padding: const EdgeInsets.all(12),
            itemCount: rows.length,
            itemBuilder: (context, index) {
              final row = rows[index];
              return FutureBuilder<String>(
                future: _decrypt(row),
                builder: (context, message) => Align(
                  alignment: row['sender_id'] == Supabase.instance.client.auth.currentUser?.id ? Alignment.centerRight : Alignment.centerLeft,
                  child: GestureDetector(onLongPress: () => _showMessageActions(row), child: Card(child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      if (row['sender_id'] != selfId) Padding(padding: const EdgeInsets.only(bottom: 4), child: Text(_memberNames[row['sender_id']] ?? 'Member', style: Theme.of(context).textTheme.labelSmall)),
                      message.hasError ? const Text('Unable to decrypt this message on this device.')
                        : message.hasData ? _messageContent(message.data!)
                        : const SizedBox(width: 90, child: LinearProgressIndicator()),
                      _reactionBar(row['id'] as String),
                      if (row['sender_id'] == selfId)
                        FutureBuilder<List<Map<String, dynamic>>>(
                          future: _service.receipts(row['id'] as String),
                          builder: (context, receiptSnapshot) {
                            final seen = receiptSnapshot.data?.where((r) => r['status'] == 'read').length ?? 0;
                            return Padding(padding: const EdgeInsets.only(top: 4), child: Text(seen > 0 ? 'Seen by $seen' : 'Sent', style: Theme.of(context).textTheme.labelSmall));
                          },
                        ),
                    ]),
                  ))),
                ),
              );
            },
          );
        },
      )),
      if (_error != null) Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
      SafeArea(top: false, child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
        child: Row(children: [
          IconButton(tooltip: 'Attach file', onPressed: _sending ? null : _shareFile, icon: const Icon(Icons.attach_file)),
          Expanded(child: TextField(controller: _text, minLines: 1, maxLines: 4, textInputAction: TextInputAction.send, onSubmitted: (_) => _send(), decoration: const InputDecoration(hintText: 'Encrypted group message', border: OutlineInputBorder()))),
          const SizedBox(width: 8),
          IconButton.filled(onPressed: _sending ? null : _send, icon: _sending ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.send)),
        ]),
      )),
    ]),
  );
}
