import 'dart:async';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'backup_service.dart';
import 'web_chat_store.dart';

class WebProfilePage extends StatefulWidget {
  const WebProfilePage({super.key});
  @override
  State<WebProfilePage> createState() => _WebProfilePageState();
}

class _WebProfilePageState extends State<WebProfilePage> {
  final _name = TextEditingController();
  final _username = TextEditingController();
  final _phone = TextEditingController();
  final _bio = TextEditingController();
  final _city = TextEditingController();
  final _country = TextEditingController();
  final _website = TextEditingController();
  bool _loading = true, _saving = false;
  String? _avatarUrl, _publicToken;

  @override
  void initState() { super.initState(); _load(); }
  @override
  void dispose() {
    _name.dispose(); _username.dispose(); _phone.dispose(); _bio.dispose();
    _city.dispose(); _country.dispose(); _website.dispose(); super.dispose();
  }

  Future<void> _load() async {
    try {
      final rows = await Supabase.instance.client.rpc('get_my_profile');
      final data = rows.isEmpty ? <String, dynamic>{} : Map<String, dynamic>.from(rows.first as Map);
      _name.text = data['display_name'] as String? ?? '';
      _username.text = data['username'] as String? ?? '';
      _phone.text = data['phone_number'] as String? ?? '';
      _bio.text = data['bio'] as String? ?? '';
      _city.text = data['city'] as String? ?? '';
      _country.text = data['country'] as String? ?? '';
      _website.text = data['website'] as String? ?? '';
      _avatarUrl = data['avatar_url'] as String?;
      _publicToken = data['public_token'] as String?;
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not load profile details.')));
    } finally { if (mounted) setState(() => _loading = false); }
  }

  Future<void> _pickPhoto() async {
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Profile photo visibility'),
      content: const Text('Profile photos are stored in a public-read image store. Anyone with the photo URL can view it. Continue only if you are comfortable sharing this photo publicly.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Continue')),
      ],
    ));
    if (confirmed != true || !mounted) return;
    try {
      final file = await FilePicker.pickFile(type: FileType.image);
      if (file == null) return;
      final Uint8List bytes = await file.readAsBytes();
      if (bytes.isEmpty || bytes.length > 5 * 1024 * 1024) {
        throw Exception('Choose an image smaller than 5 MB.');
      }
      final client = Supabase.instance.client;
      final uid = client.auth.currentUser?.id;
      if (uid == null) return;
      final ext = (file.extension ?? 'jpg').toLowerCase();
      final mime = ext == 'png' ? 'image/png' : (ext == 'webp' ? 'image/webp' : 'image/jpeg');
      final path = '$uid/avatar-${DateTime.now().millisecondsSinceEpoch}.$ext';
      await client.storage.from('profile-photos').uploadBinary(path, bytes, fileOptions: FileOptions(contentType: mime, upsert: true));
      if (mounted) setState(() => _avatarUrl = client.storage.from('profile-photos').getPublicUrl(path));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not upload photo: $e')));
    }
  }

  Future<void> _showContactQr() async {
    final token = _publicToken?.trim() ?? '';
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
    final current = TextEditingController();
    final next = TextEditingController();
    final confirm = TextEditingController();
    final values = await showDialog<List<String>>(context: context, builder: (dialogContext) => AlertDialog(
      title: const Text('Change password'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: current, obscureText: true, decoration: const InputDecoration(labelText: 'Current password')),
        const SizedBox(height: 10),
        TextField(controller: next, obscureText: true, decoration: const InputDecoration(labelText: 'New password')),
        const SizedBox(height: 10),
        TextField(controller: confirm, obscureText: true, decoration: const InputDecoration(labelText: 'Confirm new password')),
        const SizedBox(height: 8),
        const Text('Use 8+ characters with uppercase, lowercase, a number and a symbol.', style: TextStyle(fontSize: 12)),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
        FilledButton(onPressed: () {
          final p = next.text;
          final strong = p.length >= 8 && RegExp(r'[a-z]').hasMatch(p) && RegExp(r'[A-Z]').hasMatch(p) && RegExp(r'[0-9]').hasMatch(p) && RegExp(r'[^A-Za-z0-9]').hasMatch(p);
          if (current.text.isNotEmpty && strong && p == confirm.text) Navigator.pop(dialogContext, [current.text, p]);
        }, child: const Text('Update password')),
      ],
    ));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    current.dispose(); next.dispose(); confirm.dispose();
    if (values == null || !mounted) return;
    final auth = Supabase.instance.client.auth;
    final email = auth.currentUser?.email;
    if (email == null || email.isEmpty) return;
    try {
      await auth.signInWithPassword(email: email, password: values[0]);
      await auth.updateUser(UserAttributes(password: values[1]));
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Password changed successfully.')));
    } on AuthException catch (e) {
      final message = e.message.toLowerCase().contains('invalid login credentials') ? 'Current password is incorrect.' : 'Could not change password. Try again.';
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not change password. Check your connection and try again.')));
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await Supabase.instance.client.rpc('save_my_profile', params: {
        'p_display_name': _name.text.trim(), 'p_username': _username.text.trim(),
        'p_phone_number': _phone.text.trim().isEmpty ? null : _phone.text.trim(),
        'p_avatar_url': _avatarUrl, 'p_bio': _bio.text.trim(),
        'p_city': _city.text.trim(), 'p_country': _country.text.trim(), 'p_website': _website.text.trim(),
      });
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Profile saved.')));
    } on PostgrestException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not save profile. Try again.')));
    } finally { if (mounted) setState(() => _saving = false); }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    return Scaffold(
      appBar: AppBar(title: const Text('Profile')),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        Center(child: InkWell(
          onTap: _pickPhoto,
          borderRadius: BorderRadius.circular(60),
          child: CircleAvatar(radius: 48, backgroundImage: _avatarUrl == null ? null : NetworkImage(_avatarUrl!), child: _avatarUrl == null ? const Icon(Icons.person, size: 48) : null),
        )),
        const SizedBox(height: 8),
        const Text('Tap to change profile photo. Anyone with its public link can view it.', textAlign: TextAlign.center),
        const SizedBox(height: 20),
        TextField(controller: _name, decoration: const InputDecoration(labelText: 'Display name')),
        const SizedBox(height: 12),
        TextField(controller: _username, decoration: const InputDecoration(labelText: 'Username')),
        const SizedBox(height: 12),
        OutlinedButton.icon(onPressed: _showContactQr, icon: const Icon(Icons.qr_code_2), label: const Text('Share contact QR')),
        const SizedBox(height: 12),
        TextField(controller: _phone, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'Phone number')),
        const SizedBox(height: 12),
        TextField(controller: _bio, maxLines: 3, decoration: const InputDecoration(labelText: 'Bio')),
        const SizedBox(height: 12),
        TextField(controller: _city, decoration: const InputDecoration(labelText: 'City')),
        const SizedBox(height: 12),
        TextField(controller: _country, decoration: const InputDecoration(labelText: 'Country')),
        const SizedBox(height: 12),
        TextField(controller: _website, keyboardType: TextInputType.url, decoration: const InputDecoration(labelText: 'Website')),
        const SizedBox(height: 20),
        FilledButton(onPressed: _saving ? null : _save, child: Text(_saving ? 'Saving…' : 'Save profile')),
        const SizedBox(height: 8),
        OutlinedButton.icon(onPressed: _changePassword, icon: const Icon(Icons.password_outlined), label: const Text('Change password')),
      ]),
    );
  }
}

class WebPrivacyPage extends StatefulWidget {
  const WebPrivacyPage({required this.store, super.key});
  final WebChatStore store;
  @override
  State<WebPrivacyPage> createState() => _WebPrivacyPageState();
}

class _WebPrivacyPageState extends State<WebPrivacyPage> {
  bool _busy = false;

  Future<String?> _passphrase({required bool confirm}) async {
    final first = TextEditingController();
    final second = TextEditingController();
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(confirm ? 'Protect your backup' : 'Unlock your backup'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: first, obscureText: true, decoration: const InputDecoration(labelText: 'Backup passphrase')),
          if (confirm) TextField(controller: second, obscureText: true, decoration: const InputDecoration(labelText: 'Confirm passphrase')),
          const SizedBox(height: 8),
          const Text('Use at least 12 characters. Mickey Chatbox cannot recover a forgotten backup passphrase.'),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () {
            if (first.text.trim().length < 12 || (confirm && first.text != second.text)) return;
            Navigator.pop(context, first.text);
          }, child: Text(confirm ? 'Create backup' : 'Unlock')),
        ],
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));
    first.dispose();
    second.dispose();
    return value;
  }

  Future<void> _export() async {
    final pass = await _passphrase(confirm: true);
    if (pass == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final bytes = await EncryptedBackupService.encrypt(
        contacts: await widget.store.loadContacts(),
        chats: await widget.store.loadChats(),
        passphrase: pass,
      );
      await SharePlus.instance.share(ShareParams(
        files: [XFile.fromData(bytes, name: 'mickey-chatbox-backup.chatterbackup', mimeType: 'application/octet-stream')],
        subject: 'Mickey Chatbox encrypted backup',
        text: 'Keep your backup passphrase separate from this file.',
      ));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Backup export failed: ' + e.toString())));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _import() async {
    final picked = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['chatterbackup']);
    if (picked == null || !mounted) return;
    final bytes = await picked.readAsBytes();
    if (bytes.length > EncryptedBackupService.maxBackupBytes) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not read this backup or it exceeds the size limit.')));
      return;
    }
    final pass = await _passphrase(confirm: false);
    if (pass == null || !mounted) return;
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Restore this backup?'),
      content: const Text('Restoring replaces the contacts and chat history stored in this browser. This cannot be undone.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Replace local data')),
      ],
    ));
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final backup = await EncryptedBackupService.decrypt(bytes: bytes, passphrase: pass);
      await widget.store.replaceAll(contacts: backup.contacts, chats: backup.chats);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Encrypted backup restored in this browser.')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Backup restore failed. Existing browser data was kept: ' + e.toString())));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clear() async {
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Clear browser chat data?'),
      content: const Text('This permanently deletes contacts and chat history stored by Mickey Chatbox in this browser. It does not delete your account or messages on another device.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Clear local data')),
      ],
    ));
    if (confirmed != true || !mounted) return;
    try {
      await widget.store.clearAllData();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Browser chat data cleared.')));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not clear browser data.')));
    }
  }

  Future<void> _deleteAccount() async {
    final client = Supabase.instance.client;
    final email = client.auth.currentUser?.email;
    if (email == null || email.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Sign in with a verified email address to delete your account.')));
      return;
    }
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Permanently delete your account?'),
      content: const Text('This deletes your Mickey Chatbox account and account-directory profile. Browser contacts and chat history will be cleared after server deletion succeeds. This cannot be undone.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error), onPressed: () => Navigator.pop(context, true), child: const Text('Continue')),
      ],
    ));
    if (confirmed != true || !mounted) return;
    try {
      await client.auth.resetPasswordForEmail(email);
    } on AuthException {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not send the verification email. Try again shortly.')));
      return;
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not request email verification. Check your connection.')));
      return;
    }
    if (!mounted) return;
    final codeController = TextEditingController();
    final code = await showDialog<String>(context: context, barrierDismissible: false, builder: (dialogContext) => AlertDialog(
      title: const Text('Verify account deletion'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('A six-digit verification code was requested for ' + email + '. Enter it to permanently delete this account.'),
        const SizedBox(height: 12),
        TextField(controller: codeController, autofocus: true, keyboardType: TextInputType.number, maxLength: 6, decoration: const InputDecoration(labelText: 'Email verification code')),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
        FilledButton(onPressed: () {
          final value = codeController.text.trim();
          if (RegExp(r'^[0-9]{6}$').hasMatch(value)) Navigator.pop(dialogContext, value);
        }, child: const Text('Verify and delete')),
      ],
    ));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    codeController.dispose();
    if (code == null || !mounted) return;
    try {
      await client.auth.verifyOTP(email: email, token: code, type: OtpType.recovery);
      final response = await client.functions.invoke('delete-account', body: <String, dynamic>{});
      final data = response.data;
      if (response.status < 200 || response.status >= 300 || data is! Map || data['deleted'] != true) {
        throw Exception('The server did not confirm account deletion.');
      }
      await widget.store.clearAllData();
      await client.auth.signOut();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Your account was deleted and browser chat data was cleared.')));
    } on AuthException {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('The verification code is invalid or expired. Request a new code and try again.')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Account deletion failed: ' + e.toString())));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Privacy and security')),
    body: ListView(padding: const EdgeInsets.all(18), children: [
      const ListTile(leading: Icon(Icons.lock_outline), title: Text('Encrypted local history'), subtitle: Text('Chat history and contacts are encrypted in this browser. This storage is separate from the Android vault and is not automatically synced between devices.')),
      const ListTile(leading: Icon(Icons.warning_amber_outlined), title: Text('Browser storage warning'), subtitle: Text('Clearing Safari website data or losing the browser-held encryption key can make local history unrecoverable. Export a backup before clearing browser data.')),
      const SizedBox(height: 12),
      FilledButton.icon(onPressed: _busy ? null : _export, icon: const Icon(Icons.download_outlined), label: const Text('Export encrypted backup')),
      const SizedBox(height: 8),
      OutlinedButton.icon(onPressed: _busy ? null : _import, icon: const Icon(Icons.restore_outlined), label: const Text('Import encrypted backup')),
      const SizedBox(height: 8),
      OutlinedButton.icon(onPressed: _busy ? null : _clear, icon: const Icon(Icons.delete_outline), label: const Text('Clear browser chat data')),
      const SizedBox(height: 8),
      OutlinedButton.icon(onPressed: _busy ? null : _deleteAccount, icon: const Icon(Icons.person_remove_outlined), label: const Text('Delete Mickey Chatbox account')),
      if (_busy) const Padding(padding: EdgeInsets.only(top: 16), child: LinearProgressIndicator()),
      const SizedBox(height: 16),
      const Text('Browser backup currently includes contacts and text conversations. Android-only attachment files are not included.', style: TextStyle(fontSize: 12)),
    ]),
  );
}

class WebSettingsPage extends StatelessWidget {
  const WebSettingsPage({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Settings')),
    body: ListView(padding: const EdgeInsets.all(18), children: [
      const ListTile(leading: Icon(Icons.palette_outlined), title: Text('Appearance'), subtitle: Text('Mickey Chatbox follows the iPhone or iPad system light/dark appearance.')),
      const ListTile(leading: Icon(Icons.install_mobile_outlined), title: Text('Install on Home Screen'), subtitle: Text('In Safari, tap Share, then Add to Home Screen. The browser edition opens as a standalone web app.')),
      const ListTile(leading: Icon(Icons.info_outline), title: Text('About Mickey Chatbox'), subtitle: Text('iPhone and iPad browser edition. Android remains the native APK app.')),
      ListTile(leading: const Icon(Icons.logout), title: const Text('Sign out'), onTap: () => Supabase.instance.client.auth.signOut()),
    ]),
  );
}

class WebPermissionsPage extends StatelessWidget {
  const WebPermissionsPage({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Permissions')),
    body: ListView(padding: const EdgeInsets.all(18), children: const [
      ListTile(leading: Icon(Icons.photo_library_outlined), title: Text('Photos and files'), subtitle: Text('Safari asks for access when you choose a file. Manage site access in iPhone or iPad Settings → Safari.')),
      ListTile(leading: Icon(Icons.camera_alt_outlined), title: Text('Camera and microphone'), subtitle: Text('Browser access is controlled by Safari and iOS. The current browser edition does not yet use camera or microphone features.')),
      ListTile(leading: Icon(Icons.notifications_outlined), title: Text('Notifications'), subtitle: Text('Web push notifications are not implemented in this browser release.')),
    ]),
  );
}
