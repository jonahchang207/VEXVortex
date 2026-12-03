import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../utils/logger.dart';
import 'app_providers.dart';

/// Supabase auth session stream. Emits the current session immediately
/// (supabase_flutter fires an initialSession event on subscribe) and then on
/// every sign-in/out. Always null when Supabase isn't configured/reachable.
final authStateProvider = StreamProvider<Session?>((ref) {
  if (!ref.watch(supabaseEnabledProvider)) {
    return Stream<Session?>.value(null);
  }
  return Supabase.instance.client.auth.onAuthStateChange
      .map((state) => state.session);
});

/// Whether a user is signed in right now. Saving and advanced features
/// (Tournament Mode, notifications, Live Activities) are gated on this.
final signedInProvider = Provider<bool>(
  (ref) => ref.watch(authStateProvider).value != null,
);

/// The signed-in user's email, for the Settings account card.
final userEmailProvider = Provider<String?>(
  (ref) => ref.watch(authStateProvider).value?.user.email,
);

/// Thin wrapper over Supabase auth with human-readable error messages.
class AuthController {
  final bool enabled;
  AuthController({required this.enabled});

  GoTrueClient get _auth => Supabase.instance.client.auth;

  /// What to show a person for an auth server error.
  ///
  /// The server sometimes hands back its raw JSON body as the message — a
  /// failed confirmation email reached the screen as
  /// `{"code":"unexpected_failure","message":"Error sending confirmation
  /// email"}` — and a few of its sentences don't say what to do next.
  @visibleForTesting
  static String friendlyError(String raw) {
    var message = raw.trim();
    if (message.startsWith('{')) {
      try {
        final body = jsonDecode(message);
        if (body is Map) {
          message = '${body['message'] ?? body['msg'] ?? body['error_description'] ?? body['error'] ?? message}';
        }
      } catch (_) {/* not JSON after all; show it as it is */}
    }
    final lower = message.toLowerCase();
    if (lower.contains('sending confirmation email')) {
      return 'Sign-up didn\'t go through: the server couldn\'t send its '
          'confirmation email. That\'s a server problem, not your details — '
          'try again later.';
    }
    if (lower.contains('invalid login credentials')) {
      return 'That email and password don\'t match an account.';
    }
    if (lower.contains('already registered')) {
      return 'An account with that email already exists. Sign in instead.';
    }
    if (lower.contains('email not confirmed')) {
      return 'Confirm your email first — the link is in your inbox.';
    }
    if (lower.contains('rate limit')) {
      return 'Too many attempts. Wait a minute and try again.';
    }
    if (lower.contains('signups not allowed')) {
      return 'New accounts are switched off on this server.';
    }
    return message;
  }

  /// Returns null on success, an error message otherwise.
  Future<String?> signIn(String email, String password) async {
    if (!enabled) return 'Supabase isn\'t reachable — try again later.';
    try {
      await _auth.signInWithPassword(email: email.trim(), password: password);
      return null;
    } on AuthException catch (e) {
      return friendlyError(e.message);
    } catch (e) {
      log.w('signIn failed: $e');
      return 'Sign-in failed. Check your connection and try again.';
    }
  }

  /// Returns null on success. A non-null return that starts with "CONFIRM:"
  /// means the account was created but email confirmation is pending.
  Future<String?> signUp(String email, String password) async {
    if (!enabled) return 'Supabase isn\'t reachable — try again later.';
    try {
      final res =
          await _auth.signUp(email: email.trim(), password: password);
      if (res.session == null) {
        return 'CONFIRM:Account created — check your email to confirm, '
            'then sign in.';
      }
      return null;
    } on AuthException catch (e) {
      return friendlyError(e.message);
    } catch (e) {
      log.w('signUp failed: $e');
      return 'Sign-up failed. Check your connection and try again.';
    }
  }

  Future<void> signOut() async {
    if (!enabled) return;
    try {
      await _auth.signOut();
    } catch (e) {
      log.w('signOut failed: $e');
    }
  }
}

final authControllerProvider = Provider<AuthController>(
  (ref) => AuthController(enabled: ref.watch(supabaseEnabledProvider)),
);
