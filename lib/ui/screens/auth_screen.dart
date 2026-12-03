import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show TextInput;
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/auth_provider.dart';
import '../layout/breakpoints.dart';
import '../navigation/app_nav.dart';
import '../navigation/app_routes.dart';
import '../theme/colors.dart';
import '../widgets/app_title.dart';
import '../widgets/dot_mesh_background.dart';
import '../widgets/flap.dart';
import '../widgets/glass_container.dart';
import '../widgets/password_manager_fill.dart';

/// Email/password sign-in and sign-up (Supabase auth). Pushed from Settings
/// or from any locked feature's "sign in" prompt.
class AuthScreen extends ConsumerStatefulWidget {
  const AuthScreen({super.key});

  @override
  ConsumerState<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends ConsumerState<AuthScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _emailFocus = FocusNode();
  final _passwordFocus = FocusNode();
  bool _signUpMode = false;
  bool _showPassword = false;
  bool _busy = false;
  String? _message;
  bool _messageIsError = true;
  late final VoidCallback _stopFillListener;

  @override
  void initState() {
    super.initState();
    _stopFillListener = PasswordManagerFill.listen(_onPasswordManagerFill);
  }

  @override
  void dispose() {
    _stopFillListener();
    _email.dispose();
    _password.dispose();
    _emailFocus.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  /// A password manager wrote into the form while Flutter wasn't listening
  /// (see [PasswordManagerFill]): put the value in the field it belongs to.
  /// A field Flutter is editing right now is fed by its own text input, so
  /// it is left alone — this path never fights typing.
  void _onPasswordManagerFill(String autocomplete, String value) {
    if (!mounted || value.isEmpty) return;
    final (controller, focus) = switch (autocomplete) {
      'username' || 'email' => (_email, _emailFocus),
      'current-password' || 'new-password' => (_password, _passwordFocus),
      _ => (null, null),
    };
    if (controller == null || focus!.hasFocus || controller.text == value) {
      return;
    }
    controller.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
  }

  Future<void> _submit() async {
    final email = _email.text.trim();
    final password = _password.text;
    if (email.isEmpty || !email.contains('@')) {
      setState(() {
        _message = 'Enter a valid email address.';
        _messageIsError = true;
      });
      return;
    }
    if (password.length < 6) {
      setState(() {
        _message = 'Password must be at least 6 characters.';
        _messageIsError = true;
      });
      return;
    }

    setState(() {
      _busy = true;
      _message = null;
    });
    final auth = ref.read(authControllerProvider);
    final error = _signUpMode
        ? await auth.signUp(email, password)
        : await auth.signIn(email, password);
    if (!mounted) return;

    // The credentials were accepted (a pending email confirmation counts: the
    // account exists). Tell the browser or OS the form was really submitted,
    // so the password manager offers to save them. Only here — a rejected
    // password must never be offered for saving, and the group cancels
    // instead of committing if the screen is left any other way.
    if (error == null || error.startsWith('CONFIRM:')) {
      TextInput.finishAutofillContext();
    }

    if (error == null) {
      AppNav.back(context);
      return;
    }
    setState(() {
      _busy = false;
      if (error.startsWith('CONFIRM:')) {
        _message = error.substring('CONFIRM:'.length);
        _messageIsError = false;
        _signUpMode = false;
      } else {
        _message = error;
        _messageIsError = true;
      }
    });
  }

  /// Enter in the email field. With the password already there (a password
  /// manager filled both) that submits the form, as Enter does in any login
  /// form; with it empty, Enter moves on to the password instead of failing
  /// validation on a field the user hasn't reached.
  void _onEmailSubmitted() {
    if (_busy) return;
    if (_password.text.isNotEmpty) {
      _submit();
    } else {
      _passwordFocus.requestFocus();
    }
  }

  /// A clearly outlined field. The old fields were borderless text with a
  /// divider underneath — nothing said "type here", and the password hint's
  /// dots looked like a pre-filled value.
  InputDecoration _decoration(
    BuildContext context,
    String label,
    IconData icon, {
    Widget? suffix,
  }) {
    final glass = GlassPalette.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    final edge = Color.lerp(glass.border, glass.textSecondary, 0.45)!;
    OutlineInputBorder border(Color c, double w) => OutlineInputBorder(
          borderRadius: BorderRadius.circular(4),
          borderSide: BorderSide(color: c, width: w),
        );
    return InputDecoration(
      labelText: label,
      labelStyle: TextStyle(color: glass.textSecondary),
      floatingLabelStyle: TextStyle(color: glass.textSecondary),
      prefixIcon: Icon(icon, size: 20, color: glass.textSecondary),
      suffixIcon: suffix,
      border: border(edge, 1),
      enabledBorder: border(edge, 1),
      focusedBorder: border(primary, 1.8),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);

    return AppTitle(
      title: AppPaths.titled(_signUpMode ? 'Create Account' : 'Sign In'),
      child: DotMeshBackground(
        child: Scaffold(
          appBar:
              AppBar(title: Text(_signUpMode ? 'Create Account' : 'Sign In')),
          body: SafeArea(
            bottom: false,
            // A form, not a feed: a comfortable width, centred on desktop.
            child: Center(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context, 32)),
                child: ContentCap(
                  maxWidth: 460,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // The board's wordmark, on flaps — the same mark as
                      // the top bar, not the retired eddy logo.
                      const Center(child: FlapText('VEX VORTEX', size: 22)),
                      const SizedBox(height: 16),
                      Text(
                        _signUpMode ? 'Create your account' : 'Welcome back',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineSmall
                            ?.copyWith(fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _signUpMode
                            ? 'One account per teammate — saving and live '
                                'tournament tools sync to it.'
                            // The web has no notifications or Dynamic Island
                            // and watches Tournament Mode without an account.
                            : kIsWeb
                                ? 'Sign in to save teams & events to your '
                                    'account.'
                                : 'Sign in to save teams & events and unlock '
                                    'Tournament Mode, notifications, and the '
                                    'Dynamic Island.',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium
                            ?.copyWith(color: glass.textSecondary),
                      ),
                      const SizedBox(height: 20),
                      GlassContainer(
                        padding: const EdgeInsets.all(20),
                        // On the web an AutofillGroup becomes a real `<form>`
                        // with one `<input autocomplete=…>` per field and a
                        // hidden submit button, so 1Password, Bitwarden and
                        // Chrome see a login (or sign-up) form. A group per
                        // mode — the keys — keeps those two forms distinct.
                        //
                        // The engine builds that DOM when a field first
                        // takes focus, so on a desktop browser the email
                        // field focuses itself: the form is in the page as
                        // soon as it renders, not after the first click.
                        // (Not on a phone: that would raise the keyboard.)
                        child: AutofillGroup(
                          key: ValueKey(_signUpMode ? 'sign-up' : 'sign-in'),
                          // Leaving without a successful submit saves nothing
                          // (_submit commits explicitly on success).
                          onDisposeAction: AutofillContextAction.cancel,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              TextField(
                                controller: _email,
                                focusNode: _emailFocus,
                                autofocus:
                                    kIsWeb && context.layoutSize.hasRail,
                                keyboardType: TextInputType.emailAddress,
                                textInputAction: TextInputAction.next,
                                // The browser reads only the first hint
                                // (`autocomplete="username"`); iOS and
                                // Android take both.
                                autofillHints: const [
                                  AutofillHints.username,
                                  AutofillHints.email,
                                ],
                                autocorrect: false,
                                enableSuggestions: false,
                                enabled: !_busy,
                                style: theme.textTheme.bodyLarge,
                                onSubmitted: (_) => _onEmailSubmitted(),
                                decoration: _decoration(context, 'Email',
                                    Icons.alternate_email_rounded),
                              ),
                              const SizedBox(height: 14),
                              TextField(
                                controller: _password,
                                focusNode: _passwordFocus,
                                obscureText: !_showPassword,
                                textInputAction: TextInputAction.done,
                                // `current-password` to sign in,
                                // `new-password` to register (which is what
                                // lets a manager offer a generated one).
                                autofillHints: [
                                  _signUpMode
                                      ? AutofillHints.newPassword
                                      : AutofillHints.password,
                                ],
                                autocorrect: false,
                                enableSuggestions: false,
                                enabled: !_busy,
                                style: theme.textTheme.bodyLarge,
                                onSubmitted: (_) => _busy ? null : _submit(),
                                decoration: _decoration(
                                  context,
                                  'Password',
                                  Icons.lock_outline_rounded,
                                  suffix: IconButton(
                                    tooltip: _showPassword
                                        ? 'Hide password'
                                        : 'Show password',
                                    icon: Icon(
                                      _showPassword
                                          ? Icons.visibility_off_outlined
                                          : Icons.visibility_outlined,
                                      size: 20,
                                      color: glass.textSecondary,
                                    ),
                                    onPressed: () => setState(
                                        () => _showPassword = !_showPassword),
                                  ),
                                ),
                              ),
                              if (_signUpMode)
                                Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: Text(
                                    'At least 6 characters.',
                                    style: theme.textTheme.labelSmall
                                        ?.copyWith(color: glass.textSecondary),
                                  ),
                                ),
                              if (_message != null) ...[
                                const SizedBox(height: 12),
                                Text(
                                  _message!,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: _messageIsError
                                        ? VortexColors.onTint(
                                            context, VortexColors.alertRed)
                                        : VortexColors.onTint(
                                            context, VortexColors.live),
                                  ),
                                ),
                              ],
                              const SizedBox(height: 18),
                              FilledButton(
                                onPressed: _busy ? null : _submit,
                                style: FilledButton.styleFrom(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 14),
                                ),
                                child: _busy
                                    ? const SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                            strokeWidth: 2),
                                      )
                                    : Text(_signUpMode
                                        ? 'Create Account'
                                        : 'Sign In'),
                              ),
                              const SizedBox(height: 6),
                              TextButton(
                                onPressed: _busy
                                    ? null
                                    : () => setState(() {
                                          _signUpMode = !_signUpMode;
                                          _message = null;
                                        }),
                                child: Text(
                                  _signUpMode
                                      ? 'Have an account? Sign in'
                                      : 'New here? Create an account',
                                  style: theme.textTheme.bodyMedium
                                      ?.copyWith(color: glass.textSecondary),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ).animate().fadeIn(duration: 300.ms).slideY(begin: 0.04),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Snackbar prompt for a signed-out user who reaches a feature that needs an
/// account. [feature] is a short noun ("saving", "Tournament Mode"); the
/// action opens the sign-in screen.
void promptSignIn(BuildContext context, String feature) {
  final messenger = ScaffoldMessenger.of(context);
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(feature == 'saving'
            ? 'Sign in to save teams and events.'
            : 'Sign in to use $feature.'),
        action: SnackBarAction(
          label: 'Sign in',
          onPressed: () => AppNav.openAuth(context),
        ),
      ),
    );
}
