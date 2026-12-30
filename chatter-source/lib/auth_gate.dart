import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'chatter_shell.dart';
import 'chat_store.dart';
import 'chat_store_factory.dart';
import 'push_notification_service.dart';
import 'supabase_config.dart';

bool chatterPasswordRecoveryPending = false;

class AuthGate extends StatelessWidget {
  const AuthGate({super.key, this.themeMode = ThemeMode.system, this.onThemeModeChanged});

  final ThemeMode themeMode;
  final ValueChanged<ThemeMode>? onThemeModeChanged;

  // Supabase URL and publishable key are public client configuration, not secrets.
  // Build-time values may still override these defaults for staging or rotation.
  static const supabaseUrl = SupabaseConfig.url;
  static const authRedirectUrl = String.fromEnvironment(
    'CHATTER_AUTH_REDIRECT_URL',
    defaultValue: 'https://mickeychatbox-oss.github.io/Chatter-Android-Build/',
  );
  static const supabaseAnonKey = SupabaseConfig.publishableKey;
  static bool get isConfigured =>
      supabaseUrl.startsWith('https://') && supabaseAnonKey.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    if (!isConfigured) {
      return const _SetupRequired();
    }
    return StreamBuilder<AuthState>(
      stream: Supabase.instance.client.auth.onAuthStateChange,
      builder: (context, snapshot) {
        if (chatterPasswordRecoveryPending || snapshot.data?.event == AuthChangeEvent.passwordRecovery) return const _PasswordRecoveryPage();
        final user = Supabase.instance.client.auth.currentUser;
        if (user == null) return const _EmailAuthPage();
        return _AccountHome(key: ValueKey(user.id), userId: user.id, themeMode: themeMode, onThemeModeChanged: onThemeModeChanged);
      },
    );
  }
}


class _PasswordRecoveryPage extends StatefulWidget {
  const _PasswordRecoveryPage();
  @override
  State<_PasswordRecoveryPage> createState() => _PasswordRecoveryPageState();
}
class _PasswordRecoveryPageState extends State<_PasswordRecoveryPage> {
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false;
  bool _obscurePassword = true;
  bool _obscureConfirm = true;
  String? _error;
  @override
  void dispose() { _password.dispose(); _confirm.dispose(); super.dispose(); }
  Future<void> _save() async {
    if (_password.text.length < 8 || !RegExp(r'[a-z]').hasMatch(_password.text) || !RegExp(r'[A-Z]').hasMatch(_password.text) || !RegExp(r'[0-9]').hasMatch(_password.text) || !RegExp(r'[^A-Za-z0-9]').hasMatch(_password.text) || _password.text != _confirm.text) {
      setState(() => _error = _password.text != _confirm.text ? 'The passwords do not match.' : 'Use 8+ characters with uppercase, lowercase, a number and a symbol.');
      return;
    }
    setState(() { _busy = true; _error = null; });
    try {
      await Supabase.instance.client.auth.updateUser(UserAttributes(password: _password.text));
      await Supabase.instance.client.auth.signOut();
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not update your password. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(child: Center(child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 430),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Icon(Icons.lock_reset_rounded, size: 48, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: 16),
          Text('Choose a new password', textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 20),
          TextField(
            controller: _password,
            obscureText: _obscurePassword,
            decoration: InputDecoration(
              labelText: 'New password (8+ characters, number and symbol)',
              suffixIcon: IconButton(
                tooltip: _obscurePassword ? 'Show password' : 'Hide password',
                onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                icon: Icon(_obscurePassword ? Icons.visibility_outlined : Icons.visibility_off_outlined),
              ),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _confirm,
            obscureText: _obscureConfirm,
            decoration: InputDecoration(
              labelText: 'Confirm new password',
              suffixIcon: IconButton(
                tooltip: _obscureConfirm ? 'Show password' : 'Hide password',
                onPressed: () => setState(() => _obscureConfirm = !_obscureConfirm),
                icon: Icon(_obscureConfirm ? Icons.visibility_outlined : Icons.visibility_off_outlined),
              ),
            ),
          ),
          const SizedBox(height: 18),
          FilledButton(onPressed: _busy ? null : _save, child: Text(_busy ? 'Updating…' : 'Update password')),
          if (_error != null) ...[const SizedBox(height: 12), Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.red))],
        ]),
      ),
    ))),
  );
}

class _AccountHome extends StatefulWidget {
  const _AccountHome({super.key, required this.userId, required this.themeMode, required this.onThemeModeChanged});
  final String userId;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode>? onThemeModeChanged;

  @override
  State<_AccountHome> createState() => _AccountHomeState();
}

class _AccountHomeState extends State<_AccountHome> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(PushNotificationService.instance.registerForCurrentUser());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(PushNotificationService.instance.registerForCurrentUser());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  late final Future<ChatStore> _store = openPlatformChatStore(userId: widget.userId);

  @override
  Widget build(BuildContext context) => FutureBuilder<ChatStore>(
    future: _store,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text('Could not open this account’s private data. Existing data was not erased.\n\n${snapshot.error}', textAlign: TextAlign.center),
            ),
          ),
        );
      }
      if (!snapshot.hasData) return const Scaffold(body: Center(child: CircularProgressIndicator()));
      return ChatterShell(store: snapshot.data!, themeMode: widget.themeMode, onThemeModeChanged: widget.onThemeModeChanged);
    },
  );
}

class _SetupRequired extends StatelessWidget {
  const _SetupRequired();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: const [
            Icon(Icons.mark_email_unread_outlined, size: 52),
            SizedBox(height: 16),
            Text('Email registration is ready in the app source, but the authentication service is not connected yet.', textAlign: TextAlign.center),
            SizedBox(height: 8),
            Text('A Supabase project, public app key and email OTP delivery configuration are required before accounts can be created.', textAlign: TextAlign.center),
          ],
        ),
      ),
    ),
  );
}

class _EmailAuthPage extends StatefulWidget {
  const _EmailAuthPage();

  @override
  State<_EmailAuthPage> createState() => _EmailAuthPageState();
}

class _EmailAuthPageState extends State<_EmailAuthPage> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _code = TextEditingController();
  bool _passwordRecovery = false;
  bool _register = true;
  bool _awaitingCode = false;
  bool _busy = false;
  bool _obscurePassword = true;
  bool _useOtp = false;
  int _resendCooldownSeconds = 0;
  Timer? _resendCooldownTimer;
  String? _message;
  String? _error;

  SupabaseClient get _client => Supabase.instance.client;
  String get _normalizedEmail => _email.text.trim().toLowerCase();

  bool _isPasswordStrong(String value) =>
      value.length >= 8 &&
      RegExp(r'[a-z]').hasMatch(value) &&
      RegExp(r'[A-Z]').hasMatch(value) &&
      RegExp(r'[0-9]').hasMatch(value) &&
      RegExp(r'[^A-Za-z0-9]').hasMatch(value);


  @override
  void dispose() {
    _resendCooldownTimer?.cancel();
    _name.dispose();
    _email.dispose();
    _password.dispose();
    _code.dispose();
    super.dispose();
  }

  void _startResendCooldown() {
    _resendCooldownTimer?.cancel();
    if (!mounted) return;
    setState(() => _resendCooldownSeconds = 60);
    _resendCooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) { timer.cancel(); return; }
      if (_resendCooldownSeconds <= 1) {
        timer.cancel();
        setState(() => _resendCooldownSeconds = 0);
      } else {
        setState(() => _resendCooldownSeconds--);
      }
    });
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() { _busy = true; _error = null; _message = null; });
    try {
      if (_useOtp) {
        // On the Create account screen, email-code mode must create the first
        // account. On the Sign in screen, it must only authenticate an
        // existing account and never create a duplicate.
        await _client.auth.signInWithOtp(
          email: _normalizedEmail,
          shouldCreateUser: _register,
          data: _register ? {'display_name': _name.text.trim()} : null,
          emailRedirectTo: AuthGate.authRedirectUrl,
        );
      } else if (_register) {
        if (!_isPasswordStrong(_password.text)) {
          setState(() => _error = 'Use at least 8 characters with uppercase, lowercase, a number and a symbol.');
          return;
        }
        await _client.auth.signUp(
          email: _normalizedEmail,
          password: _password.text,
          data: {'display_name': _name.text.trim()},
          emailRedirectTo: AuthGate.authRedirectUrl,
        );
      } else {
        // A password login is already authenticated. OTP is only required
        // during initial signup, password recovery, and account deletion.
        await _client.auth.signInWithPassword(
          email: _normalizedEmail,
          password: _password.text,
        );
        return;
      }
      if (!mounted) return;
      _startResendCooldown();
      setState(() {
        _awaitingCode = true;
        _message = _useOtp
            ? (_register
                ? 'Check $_normalizedEmail for a link or 6-digit code to verify and create your account.'
                : 'Check $_normalizedEmail for a sign-in link or 6-digit code.')
            : 'Check $_normalizedEmail for a verification link or 6-digit code to activate your account.';
      });
    } on AuthException catch (e) {
      if (!mounted) return;
      if (e.message.toLowerCase().contains('rate limit')) _startResendCooldown();
      setState(() => _error = _safeAuthMessage(e));
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = 'Could not contact the registration service. Check your connection and try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _forgotPassword() async {
    if (_normalizedEmail.isEmpty) {
      setState(() => _error = 'Enter your email address first.');
      return;
    }
    setState(() { _busy = true; _error = null; _message = null; });
    try {
      await _client.auth.resetPasswordForEmail(_normalizedEmail, redirectTo: AuthGate.authRedirectUrl);
      if (mounted) {
        _startResendCooldown();
        setState(() {
          _passwordRecovery = true;
          _awaitingCode = true;
          _message = 'A 6-digit password-reset code was sent to $_normalizedEmail. Enter it here to choose a new password.';
        });
      }
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = _safeAuthMessage(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _safeAuthMessage(AuthException error) {
    final message = error.message.toLowerCase();
    if (message.contains('already registered') || message.contains('already been registered') || message.contains('user already')) {
      return 'This email may already have an account. Try signing in instead.';
    }
    if (message.contains('invalid login credentials')) return 'Email or password is incorrect.';
    if (message.contains('email_address_not_authorized') || message.contains('email address not authorized')) return 'Email delivery is not enabled for this address yet. Configure a custom SMTP provider.';
    if (message.contains('over_email_send_rate_limit') || message.contains('email rate limit')) return 'Too many verification emails were requested. Wait before requesting another code.';
    if (message.contains('otp_disabled') || message.contains('signups not allowed for otp')) return 'No Chatter account was found for this email. Create an account first, then verify your email before using code login.';
    if (message.contains('otp_expired') || message.contains('token has expired') || message.contains('invalid token')) return 'That email code has expired or is invalid. Request a fresh code and use the newest email.';
    if (message.contains('email not confirmed')) return 'Verify your email address before signing in.';
    if (message.contains('password')) return 'Password must meet the account security requirements.';
    return 'Registration or sign-in failed. Check your details and try again.';
  }

  Future<void> _verify() async {
    final token = _code.text.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(token)) {
      setState(() => _error = 'Enter the 6-digit code from your email.');
      return;
    }
    setState(() { _busy = true; _error = null; });
    try {
      await _client.auth.verifyOTP(
        email: _normalizedEmail,
        token: token,
        type: _passwordRecovery
            ? OtpType.recovery
            : OtpType.email,
      );
      // Recovery links and recovery OTPs both emit passwordRecovery.
      // AuthGate routes both to the same dedicated new-password screen.
    } on AuthException {
      if (mounted) setState(() => _error = 'That code is invalid or expired. Request a new code and try again.');
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not verify the code. Check your connection and try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resend() async {
    if (_resendCooldownSeconds > 0 || _busy) return;
    setState(() { _busy = true; _error = null; _message = null; });
    try {
      if (_passwordRecovery) {
        await _client.auth.resetPasswordForEmail(_normalizedEmail, redirectTo: AuthGate.authRedirectUrl);
      } else if (_useOtp) {
        await _client.auth.signInWithOtp(
          email: _normalizedEmail,
          shouldCreateUser: _register,
          data: _register ? {'display_name': _name.text.trim()} : null,
          emailRedirectTo: AuthGate.authRedirectUrl,
        );
      } else {
        await _client.auth.resend(type: OtpType.signup, email: _normalizedEmail, emailRedirectTo: AuthGate.authRedirectUrl);
      }
      if (mounted) {
        _startResendCooldown();
        setState(() => _message = _passwordRecovery
            ? 'A new password-reset code has been sent.'
            : 'A new verification code has been requested.');
      }
    } on AuthException catch (e) {
      if (mounted) {
        if (e.message.toLowerCase().contains('rate limit')) _startResendCooldown();
        setState(() => _error = _safeAuthMessage(e));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = _awaitingCode ? (_passwordRecovery ? 'Reset your password' : 'Verify your email') : (_register ? 'Create your account' : (_useOtp ? 'Sign in with a code' : 'Welcome back'));
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 430),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Icon(Icons.chat_bubble_rounded, size: 48, color: Theme.of(context).colorScheme.primary),
                    const SizedBox(height: 14),
                    Text('Mickey Chatbox', textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    Text(title, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(height: 24),
                    if (!_awaitingCode) ...[
                      if (_register) ...[
                        TextFormField(
                          controller: _name,
                          textCapitalization: TextCapitalization.words,
                          decoration: const InputDecoration(labelText: 'Your name'),
                          validator: (v) => (v == null || v.trim().isEmpty) ? 'Enter your name.' : null,
                        ),
                        const SizedBox(height: 12),
                      ],
                      TextFormField(
                        controller: _email,
                        keyboardType: TextInputType.emailAddress,
                        autocorrect: false,
                        decoration: const InputDecoration(labelText: 'Email address'),
                        validator: (v) {
                          final value = (v ?? '').trim();
                          return RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(value) ? null : 'Enter a valid email address.';
                        },
                      ),
                      const SizedBox(height: 12),
                      if (!_useOtp) ...[
                        TextFormField(
                          controller: _password,
                          obscureText: _obscurePassword,
                          decoration: InputDecoration(
                            labelText: _register ? 'Create password (8+ characters)' : 'Password',
                            suffixIcon: IconButton(
                              onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                              icon: Icon(_obscurePassword ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                            ),
                          ),
                          validator: (v) => (_useOtp || _isPasswordStrong(v ?? '')) ? null : 'Use 8+ characters with uppercase, lowercase, a number and a symbol.',
                        ),
                        const SizedBox(height: 12),
                      ],
                      const SizedBox(height: 18),
                      FilledButton(
                        onPressed: _busy ? null : _submit,
                        child: Text(_busy ? 'Please wait…' : (_useOtp ? 'Send email code' : (_register ? 'Create account' : 'Sign in'))),
                      ),
                      TextButton(
                        onPressed: _busy ? null : () => setState(() { _register = !_register; _useOtp = false; _error = null; _message = null; }),
                        child: Text(_register ? 'Already registered? Sign in' : 'New to Mickey Chatbox? Create an account'),
                      ),
                      if (!_register)
                        TextButton(onPressed: _busy ? null : _forgotPassword, child: const Text('Forgot password?')),
                      TextButton(
                        onPressed: _busy ? null : () => setState(() { _useOtp = !_useOtp; _error = null; _message = null; }),
                        child: Text(_useOtp ? 'Use password instead' : 'Use email code instead'),
                      ),
                      if (_register)
                        const Text('Any valid email domain is accepted. One account is allowed per email address.', textAlign: TextAlign.center, style: TextStyle(color: Colors.black54, fontSize: 12)),
                    ] else ...[
                      Text(_message ?? 'Enter the 6-digit verification code sent to your email.', textAlign: TextAlign.center),
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: _code,
                        keyboardType: TextInputType.number,
                        maxLength: 6,
                        decoration: const InputDecoration(labelText: '6-digit email code'),
                      ),
                      FilledButton(
                        onPressed: _busy ? null : _verify,
                        child: Text(_busy
                            ? 'Please wait…'
                            : (_passwordRecovery
                                ? 'Verify code and reset password'
                                : (_useOtp && !_register
                                    ? 'Verify and sign in'
                                    : 'Verify and create account'))),
                      ),
                      TextButton(
                        onPressed: (_busy || _resendCooldownSeconds > 0) ? null : _resend,
                        child: Text(_resendCooldownSeconds > 0 ? 'Resend code in ${_resendCooldownSeconds}s' : 'Resend code'),
                      ),
                      TextButton(onPressed: _busy ? null : () => setState(() { _awaitingCode = false; _passwordRecovery = false; _code.clear(); _error = null; }), child: const Text('Back to sign in')),
                    ],
                    if (_message != null && !_awaitingCode) ...[
                      const SizedBox(height: 10),
                      Text(_message!, textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).colorScheme.primary)),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 10),
                      Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.red)),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
