import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'main.dart' show ChatterApp;
import 'supabase_config.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    debugPrint('Mickey Chatbox web Flutter error: ${details.exceptionAsString()}');
  };
  ErrorWidget.builder = (details) => Material(
        color: const Color(0xFFF4F6FA),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: SelectableText(
              'Mickey Chatbox could not load this screen.\n\n'
              'Exception: ${details.exception}\n\n'
              'Stack trace:\n${details.stack ?? 'No stack trace was provided.'}',
              textAlign: TextAlign.left,
              style: const TextStyle(color: Color(0xFF18213A), fontSize: 13),
            ),
          ),
        ),
      );
  PlatformDispatcher.instance.onError = (error, stack) {
    debugPrint('Mickey Chatbox web uncaught error: $error');
    debugPrintStack(stackTrace: stack);
    return true;
  };

  // Paint a real Flutter startup screen immediately. Previously main() awaited
  // Supabase before runApp(), so a stalled auth initialization left only the
  // empty Flutter glass pane and a completely white page.
  runApp(const _WebBootstrap());
}

class _WebBootstrap extends StatefulWidget {
  const _WebBootstrap();

  @override
  State<_WebBootstrap> createState() => _WebBootstrapState();
}

class _WebBootstrapState extends State<_WebBootstrap> {
  late Future<void> _initialization;

  @override
  void initState() {
    super.initState();
    _initialization = _initializeSupabase();
  }

  void _retry() {
    setState(() => _initialization = _initializeSupabase());
  }

  Future<void> _initializeSupabase() async {
    try {
      await Supabase.initialize(
        url: SupabaseConfig.url,
        publishableKey: SupabaseConfig.publishableKey,
        authOptions: const FlutterAuthClientOptions(
          authFlowType: AuthFlowType.pkce,
        ),
      ).timeout(const Duration(seconds: 25));
    } catch (error, stack) {
      debugPrint('Mickey Chatbox web Supabase initialization failed: $error');
      debugPrintStack(stackTrace: stack);
      rethrow;
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<void>(
      future: _initialization,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.done &&
            snapshot.hasData == false &&
            snapshot.hasError == false) {
          return const ChatterApp();
        }
        if (snapshot.hasError) {
          return MaterialApp(
            debugShowCheckedModeBanner: false,
            home: Scaffold(
              backgroundColor: const Color(0xFFF4F6FA),
              body: SafeArea(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.cloud_off, size: 42, color: Colors.redAccent),
                        const SizedBox(height: 16),
                        const Text(
                          'Mickey Chatbox could not connect.',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Check your internet connection and reload this page. '
                          'If the problem continues, the authentication service may be unavailable.',
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 16),
                        SelectableText(
                          'Startup error: ${snapshot.error}',
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 12, color: Colors.black54),
                        ),
                        const SizedBox(height: 16),
                        FilledButton(
                          onPressed: _retry,
                          child: const Text('Retry'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        }
        return const MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Scaffold(
            backgroundColor: Color(0xFFF4F6FA),
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 18),
                  Text('Connecting to Mickey Chatbox…'),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
