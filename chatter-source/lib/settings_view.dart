import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const supportedChatLanguages = <String, String>{
  'en': 'English', 'ko': '한국어 (Korean)', 'ja': '日本語 (Japanese)',
  'zh': '中文 (Chinese)', 'es': 'Español (Spanish)', 'fr': 'Français (French)',
  'de': 'Deutsch (German)', 'it': 'Italiano (Italian)', 'pt': 'Português (Portuguese)',
  'ru': 'Русский (Russian)', 'ar': 'العربية (Arabic)', 'hi': 'हिन्दी (Hindi)',
  'nl': 'Nederlands (Dutch)', 'pl': 'Polski (Polish)', 'tr': 'Türkçe (Turkish)',
  'th': 'ไทย (Thai)', 'vi': 'Tiếng Việt (Vietnamese)', 'id': 'Bahasa Indonesia',
};

/// Device-local preferences. Values survive app restarts on Android and web.
class SettingsView extends StatefulWidget {
  const SettingsView({required this.themeMode, required this.onThemeModeChanged, super.key});

  final ThemeMode themeMode;
  final ValueChanged<ThemeMode>? onThemeModeChanged;

  @override
  State<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends State<SettingsView> {
  bool _loading = true;
  bool _readReceipts = true;
  bool _typingIndicators = true;
  bool _messageNotifications = true;
  bool _notificationSound = true;

  static const _defaults = <String, Object>{
    'pref_read_receipts': true,
    'pref_typing_indicators': true,
    'pref_message_notifications': true,
    'pref_notification_sound': true,
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    var messageNotifications = prefs.getBool('pref_message_notifications') ?? true;
    var notificationSound = prefs.getBool('pref_notification_sound') ?? true;
    final userId = Supabase.instance.client.auth.currentUser?.id;
    if (userId != null) {
      try {
        final remote = await Supabase.instance.client.from('user_preferences')
            .select('message_notifications,notification_sound')
            .eq('user_id', userId)
            .maybeSingle();
        if (remote != null) {
          messageNotifications = remote['message_notifications'] as bool? ?? true;
          notificationSound = remote['notification_sound'] as bool? ?? true;
          await prefs.setBool('pref_message_notifications', messageNotifications);
          await prefs.setBool('pref_notification_sound', notificationSound);
        }
      } catch (_) {
        // Local preferences remain available while the account service is offline.
      }
    }
    if (!mounted) return;
    setState(() {
      _readReceipts = prefs.getBool('pref_read_receipts') ?? true;
      _typingIndicators = prefs.getBool('pref_typing_indicators') ?? true;
      _messageNotifications = messageNotifications;
      _notificationSound = notificationSound;
      _loading = false;
    });
  }

  Future<void> _save(String key, Object value) async {
    final prefs = await SharedPreferences.getInstance();
    if (value is bool) await prefs.setBool(key, value);
    if (value is String) await prefs.setString(key, value);
    final userId = Supabase.instance.client.auth.currentUser?.id;
    if (userId != null && const {'pref_message_notifications', 'pref_notification_sound'}.contains(key)) {
      try {
        await Supabase.instance.client.from('user_preferences').upsert({
          'user_id': userId,
          key.replaceFirst('pref_', ''): value,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        }, onConflict: 'user_id');
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Saved on this device. Account sync is temporarily unavailable.')),
          );
        }
      }
    }
  }

  Widget _section(BuildContext context, String title, IconData icon, List<Widget> children) {
    final colors = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 15, 16, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [Icon(icon, color: colors.primary), const SizedBox(width: 10),
            Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16))]),
          const SizedBox(height: 8),
          ...children,
        ]),
      ),
    );
  }

  Widget _toggle(String title, String subtitle, bool value, String key, ValueChanged<bool> update) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title, softWrap: true),
      subtitle: Text(subtitle, softWrap: true),
      value: value,
      onChanged: (next) {
        setState(() => update(next));
        _save(key, next);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    if (_loading) return const Center(child: CircularProgressIndicator());
    Widget appearanceOption(String title, ThemeMode value, String description) {
      final selected = widget.themeMode == value;
      return ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(value == ThemeMode.system ? Icons.brightness_auto_rounded :
          value == ThemeMode.light ? Icons.light_mode_rounded : Icons.dark_mode_rounded,
          color: selected ? colors.primary : colors.onSurfaceVariant),
        title: Text(title, softWrap: true, style: TextStyle(fontWeight: selected ? FontWeight.w700 : FontWeight.w500)),
        subtitle: description.isEmpty ? null : Text(description, softWrap: true),
        trailing: selected ? Icon(Icons.check_circle_rounded, color: colors.primary) : const Icon(Icons.circle_outlined),
        onTap: widget.onThemeModeChanged == null ? null : () => widget.onThemeModeChanged!(value),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 32),
      children: [
        Text('Settings', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
        const SizedBox(height: 6),
        Text('Control read receipts, typing indicators and message alerts. Notification choices sync to your account.',
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant)),
        const SizedBox(height: 18),
        _section(context, 'Appearance', Icons.palette_outlined, [
          appearanceOption('System default', ThemeMode.system, 'Follow your device appearance'),
          const Divider(height: 1),
          appearanceOption('Light mode', ThemeMode.light, ''),
          const Divider(height: 1),
          appearanceOption('Dark mode', ThemeMode.dark, ''),
        ]),
        _section(context, 'Privacy and visibility', Icons.shield_outlined, [
          _toggle('Read receipts', 'Allow contacts to know when you have viewed their messages.',
            _readReceipts, 'pref_read_receipts', (v) => _readReceipts = v),
          _toggle('Typing indicators', 'Show when you are composing a message.',
            _typingIndicators, 'pref_typing_indicators', (v) => _typingIndicators = v),
        ]),
        _section(context, 'Notifications', Icons.notifications_outlined, [
          _toggle('Message notifications', 'Receive alerts for incoming messages.',
            _messageNotifications, 'pref_message_notifications', (v) => _messageNotifications = v),
          _toggle('Notification sounds', 'Play a sound when a message notification arrives.',
            _notificationSound, 'pref_notification_sound', (v) => _notificationSound = v),
        ]),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () async {
            final prefs = await SharedPreferences.getInstance();
            for (final entry in _defaults.entries) {
              final value = entry.value;
              if (value is bool) await prefs.setBool(entry.key, value);
              if (value is String) await prefs.setString(entry.key, value);
            }
            await _save('pref_message_notifications', true);
            await _save('pref_notification_sound', true);
            if (!mounted) return;
            setState(() {
              _readReceipts = true; _typingIndicators = true;
              _messageNotifications = true; _notificationSound = true;
            });
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Settings restored to defaults.')));
          },
          icon: const Icon(Icons.restart_alt),
          label: const Text('Restore default settings'),
        ),
      ],
    );
  }
}
