import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'attachment_vault.dart';
import 'cloud_attachment_service.dart';

/// Shares preview files across message-widget lifetimes.
///
/// Preview files live in the app's temporary directory and can be regenerated
/// from either the selected source file or a received encrypted vault copy.
/// They are deliberately not deleted when a ListView recycles a message row.
class AttachmentPreviewCache {
  AttachmentPreviewCache._();

  static final AttachmentPreviewCache instance = AttachmentPreviewCache._();

  final Map<String, Future<File>> _pending = <String, Future<File>>{};
  final Map<String, File> _ready = <String, File>{};

  String _key(Map<String, dynamic> attachment) {
    final id = attachment['id'];
    final path = attachment['path'];
    final stable = id is String && id.isNotEmpty
        ? id
        : path is String && path.isNotEmpty
            ? path
            : '';
    if (stable.isEmpty) {
      throw const FormatException('Attachment has no stable local identifier.');
    }
    return stable;
  }

  String _safeName(String value) {
    final safe = value.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return safe.length > 100 ? safe.substring(0, 100) : safe;
  }

  Future<File> resolve(Map<String, dynamic> attachment) async {
    final key = _key(attachment);
    final cached = _ready[key];
    if (cached != null && await cached.exists()) {
      final expected = (attachment['size'] as num?)?.toInt();
      if (expected == null || await cached.length() == expected) return cached;
      _ready.remove(key);
      try { await cached.delete(); } catch (_) {}
    }

    final pending = _pending[key];
    if (pending != null) return pending;

    final future = _create(key, attachment);
    _pending[key] = future;
    try {
      final file = await future;
      _ready[key] = file;
      return file;
    } finally {
      _pending.remove(key);
    }
  }

  Future<File> _create(String key, Map<String, dynamic> attachment) async {
    final directory = await getTemporaryDirectory();
    final folder = Directory('${directory.path}/mickey-attachment-previews');
    await folder.create(recursive: true);
    final target = File('${folder.path}/${_safeName(key)}.preview');
    final expected = (attachment['size'] as num?)?.toInt();

    if (await target.exists()) {
      final actual = await target.length();
      if (expected == null || actual == expected) return target;
      await target.delete();
    }

    File? decrypted;
    try {
      // Prefer the original picker path or the existing encrypted local vault.
      // This avoids making another persistent copy when the source is still
      // available on the sender's device.
      try {
        decrypted = await AttachmentVault.decryptToTemporary(attachment);
      } catch (_) {
        // FilePicker paths can be temporary and may disappear after the send.
        // The sent message already carries an encrypted cloud locator; recover
        // a disposable plaintext preview from it rather than losing the bubble.
        final rawCloud = attachment['cloud_metadata'];
        if (rawCloud is! Map) rethrow;
        final cloudMetadata = Map<String, dynamic>.from(rawCloud);
        decrypted = await CloudAttachmentService().download(cloudMetadata);
      }
      if (expected != null && await decrypted.length() != expected) {
        throw StateError('Decrypted preview size does not match the attachment record.');
      }
      if (await target.exists()) await target.delete();
      return await decrypted.rename(target.path);
    } catch (_) {
      if (decrypted != null) {
        try { if (await decrypted.exists()) await decrypted.delete(); } catch (_) {}
      }
      rethrow;
    }
  }

  Future<void> evict(Map<String, dynamic> attachment) async {
    String key;
    try { key = _key(attachment); } catch (_) { return; }
    _ready.remove(key);
    final directory = await getTemporaryDirectory();
    final file = File('${directory.path}/mickey-attachment-previews/${_safeName(key)}.preview');
    try { if (await file.exists()) await file.delete(); } catch (_) {}
  }

  /// Removes cached plaintext previews. The encrypted originals are untouched.
  Future<void> clear() async {
    final files = <File>{..._ready.values};
    _ready.clear();
    _pending.clear();
    for (final file in files) {
      try { if (await file.exists()) await file.delete(); } catch (_) {}
    }
    try {
      final directory = await getTemporaryDirectory();
      final folder = Directory('${directory.path}/mickey-attachment-previews');
      if (await folder.exists()) await folder.delete(recursive: true);
    } catch (_) {}
  }
}
