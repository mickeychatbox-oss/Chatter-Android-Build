import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Group attachment transport. Storage only receives authenticated ciphertext;
/// the per-file key travels inside the end-to-end encrypted group message.
/// Binary APIs keep this implementation compatible with mobile and web builds.
class GroupAttachmentService {
  GroupAttachmentService({SupabaseClient? client}) : _client=client??Supabase.instance.client;
  final SupabaseClient _client;
  static const _bucket='chat-attachments';
  static const _maxBytes=99*1024*1024;
  static const _chunk=64*1024;
  static final _aes=AesGcm.with256bits();
  static String _aad(String id,int index)=>'chatter-group-attachment-v1:$id:$index';
  static String _b64(List<int> b)=>base64UrlEncode(b);

  Future<Map<String,dynamic>> upload({required Uint8List sourceBytes,required String groupId,required String name,required String kind}) async {
    final sender=_client.auth.currentUser?.id;
    if(sender==null) throw StateError('Sign in before sharing files.');
    final size=sourceBytes.length;
    if(size<1||size>_maxBytes) throw StateError('Files must be between 1 byte and 100 MB.');
    final id='${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1<<32)}';
    final key=List<int>.generate(32,(_)=>Random.secure().nextInt(256));
    final encrypted=BytesBuilder(copy:false)..add(ascii.encode('MCGX1'));
    var index=0;
    for(var offset=0;offset<size;offset+=_chunk) {
      final end=(offset+_chunk).clamp(0,size);
      final clear=sourceBytes.sublist(offset,end);
      final nonce=List<int>.generate(12,(_)=>Random.secure().nextInt(256));
      final box=await _aes.encrypt(clear,secretKey:SecretKey(key),nonce:nonce,aad:utf8.encode(_aad(id,index++)));
      final header=ByteData(4)..setUint32(0,clear.length,Endian.big);
      encrypted.add(header.buffer.asUint8List()); encrypted.add(box.nonce); encrypted.add(box.mac.bytes); encrypted.add(box.cipherText);
    }
    final path='$sender/$groupId/$id.mcbx';
    await _client.storage.from(_bucket).uploadBinary(path,encrypted.takeBytes(),fileOptions:const FileOptions(contentType:'application/octet-stream',upsert:false));
    return {'kind':'group_attachment','attachment_id':id,'storage_path':path,'name':name,'size':size,'media_kind':kind,'key':_b64(key),'format_version':1};
  }

  Future<Uint8List> downloadBytes(Map<String,dynamic> metadata,{required String groupId}) async {
    final path=metadata['storage_path']; final id=metadata['attachment_id']; final encoded=metadata['key'];
    if(path is! String||id is! String||encoded is! String||!path.endsWith('.mcbx')) throw const FormatException('Invalid group attachment reference.');
    final pathParts=path.split('/');
    if(pathParts.length!=3||pathParts[1]!=groupId||pathParts[2]!='$id.mcbx') throw const FormatException('Attachment does not belong to this group.');
    final key=base64Url.decode(base64Url.normalize(encoded));
    if(key.length!=32) throw const FormatException('Invalid group attachment key.');
    final bytes=await _client.storage.from(_bucket).download(path);
    if(bytes.length<5||ascii.decode(bytes.sublist(0,5),allowInvalid:true)!='MCGX1') throw const FormatException('Unsupported group attachment format.');
    final clear=BytesBuilder(copy:false);
    var offset=5; var index=0; var total=0;
    while(offset<bytes.length) {
      if(bytes.length-offset<32) throw const FormatException('Incomplete encrypted file.');
      final length=ByteData.sublistView(bytes.sublist(offset,offset+4)).getUint32(0,Endian.big); offset+=4;
      if(length<1||length>_chunk||bytes.length-offset<28+length) throw const FormatException('Invalid encrypted chunk.');
      final nonce=bytes.sublist(offset,offset+12); offset+=12;
      final mac=bytes.sublist(offset,offset+16); offset+=16;
      final cipher=bytes.sublist(offset,offset+length); offset+=length;
      final plain=await _aes.decrypt(SecretBox(cipher,nonce:nonce,mac:Mac(mac)),secretKey:SecretKey(key),aad:utf8.encode(_aad(id,index++)));
      total+=plain.length; if(total>_maxBytes) throw const FormatException('File exceeds size limit.');
      clear.add(plain);
    }
    if(total!=(metadata['size'] as num?)?.toInt()) throw const FormatException('Decrypted file size mismatch.');
    return clear.takeBytes();
  }
}
