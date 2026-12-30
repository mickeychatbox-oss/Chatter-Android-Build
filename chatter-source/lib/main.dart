// ignore: deprecated_member_use
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'auth_gate.dart';
import 'brand_theme.dart';
import 'chatter_shell.dart';
import 'chat_store.dart';
import 'push_notification_service.dart';
import 'terms_view.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (AuthGate.isConfigured) {
    await Supabase.initialize(
      url: AuthGate.supabaseUrl,
      publishableKey: AuthGate.supabaseAnonKey,
    );
    Supabase.instance.client.auth.onAuthStateChange.listen((state) {
      if (state.event == AuthChangeEvent.passwordRecovery) {
        chatterPasswordRecoveryPending = true;
      } else if (state.event == AuthChangeEvent.signedOut) {
        chatterPasswordRecoveryPending = false;
      }
    }, onError: (Object error, StackTrace stackTrace) {
      debugPrint('Authentication event stream error: $error');
    });
  }
  try {
    await Firebase.initializeApp();
    await PushNotificationService.instance.initialize();
  } catch (error, stack) {
    // Keep local chat usable, but make missing/broken push configuration visible in release diagnostics.
    debugPrint('Firebase Messaging initialization failed: $error\\n$stack');
  }
  runApp(const ChatterApp());
}

class ChatterApp extends StatefulWidget {
  const ChatterApp({super.key, this.store});

  final ChatStore? store;

  @override
  State<ChatterApp> createState() => _ChatterAppState();
}

class _ChatterAppState extends State<ChatterApp> {
  late final GlobalKey<ScaffoldMessengerState> _messengerKey;
  static const _settingsStorage = FlutterSecureStorage();
  ThemeMode _themeMode = ThemeMode.system;

  @override
  void initState() {
    super.initState();
    _messengerKey = GlobalKey<ScaffoldMessengerState>();
    chatterScaffoldMessengerKey = _messengerKey;
    _loadThemeMode();
  }

  Future<void> _loadThemeMode() async {
    try {
      final saved = kIsWeb
          ? (await SharedPreferences.getInstance()).getString('mickey_chatbox_theme_mode')
          : await _settingsStorage.read(key: 'mickey_chatbox_theme_mode');
      if (!mounted || saved == null) return;
      setState(() => _themeMode = switch (saved) { 'light' => ThemeMode.light, 'dark' => ThemeMode.dark, _ => ThemeMode.system });
    } catch (_) {
      // Keep the system theme if secure preferences are unavailable.
    }
  }

  Future<void> _setThemeMode(ThemeMode mode) async {
    setState(() => _themeMode = mode);
    try {
      final value = switch (mode) { ThemeMode.light => 'light', ThemeMode.dark => 'dark', _ => 'system' };
      if (kIsWeb) {
        await (await SharedPreferences.getInstance()).setString('mickey_chatbox_theme_mode', value);
      } else {
        await _settingsStorage.write(key: 'mickey_chatbox_theme_mode', value: value);
      }
    } catch (_) {
      if (mounted) _messengerKey.currentState?.showSnackBar(const SnackBar(content: Text('Theme changed for this session, but could not be saved.')));
    }
  }

  @override
  void dispose() {
    if (identical(chatterScaffoldMessengerKey, _messengerKey)) {
      chatterScaffoldMessengerKey = null;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Mickey Chatbox',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: _messengerKey,
      navigatorKey: chatterNavigatorKey,
      theme: BrandTheme.light(),
      darkTheme: BrandTheme.dark(),
      themeMode: _themeMode,
      home: widget.store == null
          ? TermsAcceptanceGate(child: AuthGate(themeMode: _themeMode, onThemeModeChanged: _setThemeMode))
          : ChatterShell(store: widget.store!, themeMode: _themeMode, onThemeModeChanged: _setThemeMode),
    );
  }
}
