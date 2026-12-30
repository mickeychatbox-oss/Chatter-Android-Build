import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'group_chat_service.dart';
import 'group_message_crypto.dart';

class GroupChatDetailsPage extends StatefulWidget {
  const GroupChatDetailsPage({super.key, required this.groupId, required this.initialTitle, required this.onOpenSharedFiles});
  final String groupId;
  final String initialTitle;
  final VoidCallback onOpenSharedFiles;
  @override
  State<GroupChatDetailsPage> createState() => _GroupChatDetailsPageState();
}

class _GroupChatDetailsPageState extends State<GroupChatDetailsPage> {
  final _service = GroupChatService();
  List<Map<String,dynamic>> _members = [];
  bool _loading = true;
  String? _error;
  String _title = '';
  String? _myRole;
  String? get _me => Supabase.instance.client.auth.currentUser?.id;
  bool get _isAdmin => _myRole == 'owner' || _myRole == 'admin';

  @override
  void initState() { super.initState(); _title=widget.initialTitle; _load(); }

  Future<void> _load() async {
    setState(() { _loading=true; _error=null; });
    try {
      final members=await _service.members(widget.groupId);
      final enriched=members;
      final mine=enriched.where((m)=>m['user_id']==_me).toList();
      final me=mine.isEmpty?null:mine.first;
      if(mounted) setState(() { _members=enriched; _myRole=me?['role'] as String?; _loading=false; });
    } catch(e) { if(mounted) setState(() {_error='Could not load group details: $e';_loading=false;}); }
  }

  Future<void> _rename() async {
    final c=TextEditingController(text:_title);
    final value=await showDialog<String>(context:context,builder:(ctx)=>AlertDialog(
      title:const Text('Group name'),content:TextField(controller:c,maxLength:80,autofocus:true),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Cancel')),
        FilledButton(onPressed:()=>Navigator.pop(ctx,c.text.trim()),child:const Text('Save'))]));
    c.dispose();
    if(value==null || value.trim().isEmpty || value==_title) return;
    try { await Supabase.instance.client.rpc('update_chat_group_title',params:{'p_group_id':widget.groupId,'p_title':value});
      if(mounted) { setState(()=>_title=value); Navigator.pop(context,value); }
    } catch(e) { _notice('Could not rename group: $e'); }
  }

  Future<void> _nickname() async {
    final mineRows=_members.where((m)=>m['user_id']==_me).toList();
    final mine=mineRows.isEmpty?null:mineRows.first;
    final c=TextEditingController(text:mine?['nickname'] as String? ?? '');
    final value=await showDialog<String>(context:context,builder:(ctx)=>AlertDialog(
      title:const Text('Your group nickname'),content:TextField(controller:c,maxLength:40,autofocus:true,decoration:const InputDecoration(hintText:'Nickname shown in this group')),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Cancel')),
        FilledButton(onPressed:()=>Navigator.pop(ctx,c.text.trim()),child:const Text('Save'))]));
    c.dispose(); if(value==null) return;
    try { await Supabase.instance.client.rpc('set_group_member_nickname',params:{'p_group_id':widget.groupId,'p_nickname':value});
      await _load();
    } catch(e) { _notice('Could not save nickname: $e'); }
  }

  Future<void> _addMembers() async {
    try {
      final raw=await Supabase.instance.client.rpc('list_my_contacts') as List;
      final contacts=raw.map((e)=>Map<String,dynamic>.from(e as Map)).where((p)=>!_members.any((m)=>m['user_id']==p['id'])).toList();
      final selected=<String>{};
      final ids=await showDialog<List<String>>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,refresh)=>AlertDialog(
        title:const Text('Add people'),content:SizedBox(width:420,height:420,child:contacts.isEmpty?const Center(child:Text('No eligible contacts to add.')):ListView(children:[
          for(final p in contacts) CheckboxListTile(value:selected.contains(p['id']),title:Text(p['display_name']??'Mickey user'),
            onChanged:(v)=>refresh(()=>v==true?selected.add(p['id'] as String):selected.remove(p['id'] as String)))
        ])),
        actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Cancel')),
          FilledButton(onPressed:()=>Navigator.pop(ctx,selected.toList()),child:const Text('Add'))])));
      if(ids==null || ids.isEmpty) return;
      if (!_isAdmin) throw StateError('Only group admins can add members.');
      await GroupMessageCrypto.ensureIdentity(Supabase.instance.client);
      await GroupMessageCrypto.verifyMemberKeys(Supabase.instance.client,ids);
      await _service.addMembers(widget.groupId,ids);
      if (_myRole != 'owner') _notice('Members added. The group owner must reopen this group to rotate its encryption key before messaging resumes.');
      await _load();
    } catch(e) { _notice('Could not add members: $e'); }
  }

  Future<void> _remove(String id) async {
    if(!await _confirm('Remove this member from the group?')) return;
    try { await Supabase.instance.client.rpc('remove_chat_group_member',params:{'p_group_id':widget.groupId,'p_member_id':id}); await _load(); }
    catch(e) { _notice('Could not remove member: $e'); }
  }

  Future<void> _setAdmin(String id,bool value) async {
    try { await Supabase.instance.client.rpc('set_chat_group_admin',params:{'p_group_id':widget.groupId,'p_member_id':id,'p_make_admin':value}); await _load(); }
    catch(e) { _notice('Could not update admin role: $e'); }
  }

  Future<bool> _confirm(String message) async => await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
    content:Text(message),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Cancel')),
      FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Confirm'))])) ?? false;

  Future<void> _transferOwner(String id) async {
    if(!await _confirm('Make this member the group owner? You will become an admin.')) return;
    try { await Supabase.instance.client.rpc('transfer_chat_group_ownership',params:{'p_group_id':widget.groupId,'p_new_owner':id}); await _load(); }
    catch(e) { _notice('Could not transfer ownership: $e'); }
  }

  Future<void> _leave() async {
    if (_myRole == 'owner') {
      _notice('Transfer ownership before leaving this group.');
      return;
    }
    if(!await _confirm('Leave this group? You will no longer receive new messages.')) return;
    try { await _service.leaveGroup(widget.groupId); if(mounted) Navigator.pop(context,'__left__'); }
    catch(e) { _notice('Could not leave group: $e'); }
  }

  void _notice(String text) { if(mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(text))); }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar:AppBar(title:const Text('Group details')),
    body:_loading?const Center(child:CircularProgressIndicator()):_error!=null?Center(child:Text(_error!)):ListView(
      children:[
        const SizedBox(height:18),
        const Center(child:CircleAvatar(radius:38,child:Icon(Icons.groups,size:38))),
        const SizedBox(height:8),
        Center(child:Text(_title,style:Theme.of(context).textTheme.titleLarge)),
        Center(child:Text('${_members.length} members')),
        if(_isAdmin) Center(child:TextButton.icon(onPressed:_rename,icon:const Icon(Icons.edit),label:const Text('Edit group name'))),
        const Divider(height:28),
        ListTile(leading:const Icon(Icons.badge_outlined),title:const Text('Set your nickname'),subtitle:const Text('Your name as shown to this group'),onTap:_nickname),
        ListTile(leading:const Icon(Icons.person_add_alt_1),title:const Text('Add people'),onTap:_isAdmin?_addMembers:null),
        ListTile(leading:const Icon(Icons.folder_shared_outlined),title:const Text('Shared media and files'),subtitle:const Text('Browse photos, videos and documents shared in this group.'),onTap:widget.onOpenSharedFiles),
        const Divider(height:28),
        Padding(padding:const EdgeInsets.fromLTRB(16,4,16,8),child:Row(children:[
          Expanded(child:Text('Members',style:Theme.of(context).textTheme.titleMedium)),
          Text('${_members.length}')
        ])),
        for(final member in _members) ListTile(
          leading:CircleAvatar(child:Text(((member['nickname'] as String?)?.isNotEmpty==true?member['nickname'] as String:member['display_name'] as String).substring(0,1).toUpperCase())),
          title:Text((member['nickname'] as String?)?.isNotEmpty==true?member['nickname'] as String:member['display_name'] as String),
          subtitle:Text(member['role']=='owner'?'Group creator':member['role']=='admin'?'Admin':'Member'),
          trailing:member['user_id']==_me?const Text('You'):PopupMenuButton<String>(
            enabled:_isAdmin && member['role']!='owner',
            onSelected:(v){ if(v=='remove') _remove(member['user_id'] as String); if(v=='promote') _setAdmin(member['user_id'] as String,true); if(v=='demote') _setAdmin(member['user_id'] as String,false); if(v=='owner') _transferOwner(member['user_id'] as String); },
            itemBuilder:(ctx)=>[
              if(_myRole=='owner') const PopupMenuItem(value:'owner',child:Text('Transfer ownership')),
              if(_myRole=='owner' && member['role']!='admin') const PopupMenuItem(value:'promote',child:Text('Make admin')),
              if(_myRole=='owner' && member['role']=='admin') const PopupMenuItem(value:'demote',child:Text('Remove admin')),
              const PopupMenuItem(value:'remove',child:Text('Remove from group'))
            ]),
        ),
        const Divider(height:28),
        ListTile(leading:const Icon(Icons.exit_to_app,color:Colors.red),title:const Text('Leave group',style:TextStyle(color:Colors.red)),onTap:_leave),
        const SizedBox(height:30)
      ])
  );
}
