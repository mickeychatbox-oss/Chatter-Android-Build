import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String chatterTermsVersion = '2026-12-14';

const String chatterTermsText = '''
1. Acceptance
By creating an account, signing in, or using Mickey Chatbox, you agree to these Terms and Conditions. If you do not agree, do not use the service. New users must accept these terms before they can continue to registration or sign-in. You can review these terms at any time from the app menu.

2. The service
Mickey Chatbox provides messaging and related features. Features may change, be interrupted, or become unavailable. We do not guarantee uninterrupted, error-free, or permanent availability. Keep independent copies of information you cannot afford to lose.

3. Your account and security
You are responsible for activity carried out through your account, keeping your sign-in credentials secure, and providing accurate account information. Tell us promptly if you believe your account has been accessed without permission. Do not impersonate another person or attempt to access another user's account.

4. Acceptable use
You must comply with applicable laws and respect other users. Do not use the service to threaten, harass, defraud, exploit, distribute unlawful material, violate another person's rights, interfere with the service, or distribute malware. Do not probe, disrupt, reverse engineer, or attempt unauthorized access to systems or accounts.

5. Messages, files and backups
You are responsible for the messages and files you send, receive, store, or back up. Only share material you have the right to share. Recipients may save, copy, or disclose content you send. Encrypted backups are protected by the passphrase you choose; keep that passphrase safe. We cannot recover a forgotten backup passphrase.

6. Privacy and device processing
Some information is stored locally on your device and some account or service information may be processed by service providers needed to operate the app. Translation features are designed to process messages on your device when supported language models are available. Device loss, compromise, screenshots, recipient copies, and third-party systems may affect confidentiality. Review the Privacy information available in the app for further details.

7. Intellectual property
The app, its design, and associated materials are protected by applicable intellectual-property laws. These terms do not transfer ownership of the app or grant rights beyond personal use of the service. You retain rights in content you create, subject to the permissions needed to transmit and display it as part of the service.

8. Suspension and termination
We may restrict or suspend access where reasonably necessary to protect users, comply with law, address abuse, or protect the service. You may stop using the service and use the account controls provided in the app to request account deletion. Deletion may not remove copies already held by other users or retained where law requires.

9. Disclaimers and liability
To the extent permitted by law, the service is provided on an “as available” basis without warranties that it will always be secure, uninterrupted, or suitable for a particular purpose. Nothing in these terms excludes rights or liability that cannot legally be excluded. To the extent permitted by law, we are not liable for indirect or consequential loss arising from use or inability to use the service.

10. Changes to these terms
We may update these terms as the service changes or for legal, security, or operational reasons. The current version and its effective date will be available in the app. If a material change requires renewed acceptance, the app will ask you to accept the updated terms before continuing.

11. Contact
For questions or support, use the Support contact linked from the official Mickey Chatbox website.
''';

class TermsAndConditionsPage extends StatelessWidget {
  const TermsAndConditionsPage({super.key, this.showAccept = false, this.onAccepted});
  final bool showAccept;
  final VoidCallback? onAccepted;

  @override
  Widget build(BuildContext context) {
    final paragraphs = chatterTermsText.trim().split(RegExp(r'\n\s*\n'));
    return Scaffold(
      appBar: AppBar(title: const Text('Terms and Conditions')),
      body: SafeArea(child: Column(children: [
        Expanded(child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          children: [
            Text('Mickey Chatbox', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            Text('Effective date: 14 December 2026', style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 18),
            for (final paragraph in paragraphs) Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Text(paragraph, style: Theme.of(context).textTheme.bodyMedium?.copyWith(height: 1.5)),
            ),
          ],
        )),
        if (showAccept) Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: SizedBox(width: double.infinity, child: FilledButton(
            onPressed: onAccepted,
            child: const Text('I agree and continue'),
          )),
        ),
      ])),
    );
  }
}

class TermsAcceptanceGate extends StatefulWidget {
  const TermsAcceptanceGate({super.key, required this.child});
  final Widget child;

  @override
  State<TermsAcceptanceGate> createState() => _TermsAcceptanceGateState();
}

class _TermsAcceptanceGateState extends State<TermsAcceptanceGate> {
  static const _storage = FlutterSecureStorage();
  bool? _accepted;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadAcceptance();
  }

  Future<String?> _readAcceptance() async {
    if (kIsWeb) {
      final preferences = await SharedPreferences.getInstance();
      return preferences.getString('mickey_terms_accepted_version');
    }
    return _storage.read(key: 'mickey_terms_accepted_version');
  }

  Future<void> _saveAcceptance() async {
    if (kIsWeb) {
      final preferences = await SharedPreferences.getInstance();
      final saved = await preferences.setString('mickey_terms_accepted_version', chatterTermsVersion);
      if (!saved) throw StateError('Browser preferences did not save the terms acceptance.');
      return;
    }
    await _storage.write(key: 'mickey_terms_accepted_version', value: chatterTermsVersion);
  }

  Future<void> _loadAcceptance() async {
    try {
      final value = await _readAcceptance();
      if (mounted) setState(() => _accepted = value == chatterTermsVersion);
    } catch (_) {
      if (mounted) setState(() { _accepted = false; _error = 'Could not verify your acceptance. Please try again.'; });
    }
  }

  Future<void> _accept() async {
    setState(() { _saving = true; _error = null; });
    try {
      await _saveAcceptance();
      if (mounted) setState(() { _accepted = true; _saving = false; });
    } catch (_) {
      if (mounted) setState(() { _saving = false; _error = 'Your acceptance could not be saved. Please retry.'; });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_accepted == null) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    if (_accepted == true) return widget.child;
    return Stack(children: [
      TermsAndConditionsPage(showAccept: true, onAccepted: _saving ? null : _accept),
      if (_saving) const Positioned.fill(child: ColoredBox(color: Color(0x55000000), child: Center(child: CircularProgressIndicator()))),
      if (_error != null) Positioned(left: 16, right: 16, bottom: 88, child: Material(
        color: Theme.of(context).colorScheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
        child: Padding(padding: const EdgeInsets.all(12), child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.onErrorContainer))),
      )),
    ]);
  }
}
