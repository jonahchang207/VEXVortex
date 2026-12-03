import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:vex_vortex/providers/auth_provider.dart';
import 'package:vex_vortex/ui/screens/auth_screen.dart';
import 'package:vex_vortex/ui/theme/app_theme.dart';
import 'package:vex_vortex/ui/widgets/password_manager_fill.dart';

/// Stands in for Supabase: answers with whatever the test dictates and
/// remembers what it was asked.
class _FakeAuth extends AuthController {
  final String? signInResult;
  final String? signUpResult;
  final signIns = <(String, String)>[];
  final signUps = <(String, String)>[];

  _FakeAuth({this.signInResult, this.signUpResult}) : super(enabled: true);

  @override
  Future<String?> signIn(String email, String password) async {
    signIns.add((email, password));
    return signInResult;
  }

  @override
  Future<String?> signUp(String email, String password) async {
    signUps.add((email, password));
    return signUpResult;
  }
}

/// Mounts the auth screen at `/auth` (home is `/`, where a successful sign-in
/// lands). A desktop-width window, so the form is laid out as on the web.
Future<GoRouter> _open(WidgetTester tester, _FakeAuth auth) async {
  tester.view.physicalSize = const Size(1200, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final router = GoRouter(initialLocation: '/auth', routes: [
    GoRoute(path: '/', builder: (_, _) => const Scaffold(body: Text('home'))),
    GoRoute(path: '/auth', builder: (_, _) => const AuthScreen()),
  ]);
  addTearDown(router.dispose);
  await tester.pumpWidget(ProviderScope(
    overrides: [authControllerProvider.overrideWithValue(auth)],
    child: MaterialApp.router(routerConfig: router, theme: AppTheme.dark()),
  ));
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 600)); // entrance animation
  return router;
}

Finder get _email => find.byType(TextField).at(0);
Finder get _password => find.byType(TextField).at(1);

/// What the platform is told when a field takes focus: for each member of the
/// autofill group, its hints in order. On the web the engine builds the
/// browser `<form>` (one `<input autocomplete=…>` per member) from this.
List<List<String>> _groupHints(WidgetTester tester) {
  final setClient = tester.testTextInput.log
      .lastWhere((c) => c.method == 'TextInput.setClient');
  final config = (setClient.arguments as List)[1] as Map;
  return [
    for (final f in config['fields'] as List)
      [for (final h in (f as Map)['autofill']['hints'] as List) h as String],
  ];
}

/// Every `TextInput.finishAutofillContext` so far: true = commit (the browser
/// is told the form was submitted), false = cancel.
List<bool> _finishCalls(WidgetTester tester) => [
      for (final c in tester.testTextInput.log)
        if (c.method == 'TextInput.finishAutofillContext') c.arguments as bool,
    ];

void main() {
  group('autofill wiring', () {
    testWidgets('sign-in is a username + current-password form', (tester) async {
      await _open(tester, _FakeAuth());
      await tester.tap(_email);
      await tester.pump();

      expect(_groupHints(tester), [
        ['username', 'email'], // the browser reads the first: "username"
        ['password'], // → autocomplete="current-password"
      ]);
      // Both fields travel in ONE group, so the browser sees a whole form.
      expect(tester.widget<TextField>(_password).obscureText, isTrue);
    });

    testWidgets('sign-up asks for a new-password instead', (tester) async {
      await _open(tester, _FakeAuth());
      await tester.tap(find.text('New here? Create an account'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(_email);
      await tester.pump();

      expect(_groupHints(tester), [
        ['username', 'email'],
        ['newPassword'], // → autocomplete="new-password"
      ]);
    });

    testWidgets('switching modes drops the old form without saving it',
        (tester) async {
      await _open(tester, _FakeAuth());
      await tester.tap(_email);
      await tester.pump();
      await tester.tap(find.text('New here? Create an account'));
      await tester.pump(const Duration(milliseconds: 100));

      expect(_finishCalls(tester), [false]);
    });
  });

  group('submitting', () {
    testWidgets('a successful sign-in tells the browser to save the form',
        (tester) async {
      final auth = _FakeAuth();
      await _open(tester, auth);
      await tester.enterText(_email, 'ada@example.com');
      await tester.enterText(_password, 'hunter22');
      await tester.tap(find.byType(FilledButton));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 600));

      expect(auth.signIns, [('ada@example.com', 'hunter22')]);
      // Committed exactly once, and the screen left afterwards.
      expect(_finishCalls(tester).where((shouldSave) => shouldSave), hasLength(1));
      expect(find.text('home'), findsOneWidget);
    });

    testWidgets('a rejected password is never offered for saving',
        (tester) async {
      final auth = _FakeAuth(signInResult: 'Invalid login credentials');
      final router = await _open(tester, auth);
      await tester.enterText(_email, 'ada@example.com');
      await tester.enterText(_password, 'wrong-guess');
      await tester.tap(find.byType(FilledButton));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Invalid login credentials'), findsOneWidget);
      expect(_finishCalls(tester), isEmpty); // nothing committed

      // Backing out of the screen cancels the group rather than committing it.
      router.go('/');
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 600));
      expect(_finishCalls(tester), [false]);
    });

    testWidgets('a pending email confirmation still saves the new account',
        (tester) async {
      final auth = _FakeAuth(
          signUpResult: 'CONFIRM:Account created — check your email to confirm, '
              'then sign in.');
      await _open(tester, auth);
      await tester.tap(find.text('New here? Create an account'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.enterText(_email, 'ada@example.com');
      await tester.enterText(_password, 'hunter22');
      await tester.tap(find.byType(FilledButton));
      await tester.pump(const Duration(milliseconds: 100));

      expect(auth.signUps, hasLength(1));
      expect(_finishCalls(tester).where((shouldSave) => shouldSave), hasLength(1));
      // Still here, now in sign-in mode, with the instruction shown.
      expect(find.textContaining('check your email'), findsOneWidget);
      expect(find.text('Welcome back'), findsOneWidget);
    });
  });

  // What the browser reports when an in-page password manager (Bitwarden's
  // inline menu) fills the form after its flyout took focus off the field —
  // the case that used to leave the form empty.
  group('password manager fills', () {
    PasswordManagerFillHandler? fill;
    var listening = false;

    setUp(() {
      fill = null;
      listening = false;
      PasswordManagerFill.debugListen = (onFill) {
        fill = onFill;
        listening = true;
        return () => listening = false;
      };
    });
    tearDown(() => PasswordManagerFill.debugListen = null);

    testWidgets('land in both fields while neither is focused, and sign in',
        (tester) async {
      final auth = _FakeAuth();
      await _open(tester, auth);
      expect(listening, isTrue);

      fill!('username', 'ada@example.com');
      fill!('current-password', 'hunter22');
      await tester.pump();

      expect(find.text('ada@example.com'), findsOneWidget);
      expect(tester.widget<TextField>(_password).controller!.text, 'hunter22');

      await tester.tap(find.byType(FilledButton));
      await tester.pump(const Duration(milliseconds: 100));
      expect(auth.signIns, [('ada@example.com', 'hunter22')]);
    });

    testWidgets('leave the field being typed in to Flutter', (tester) async {
      await _open(tester, _FakeAuth());
      await tester.tap(_email);
      await tester.pump();

      fill!('username', 'someone-else@example.com'); // the focused field
      fill!('current-password', 'hunter22'); // not focused: filled
      await tester.pump();

      expect(tester.widget<TextField>(_email).controller!.text, isEmpty);
      expect(tester.widget<TextField>(_password).controller!.text, 'hunter22');
    });

    testWidgets('fill the password on the sign-up form too', (tester) async {
      await _open(tester, _FakeAuth());
      await tester.tap(find.text('New here? Create an account'));
      await tester.pump(const Duration(milliseconds: 100));

      fill!('new-password', 'generated-Pw-123');
      await tester.pump();

      expect(tester.widget<TextField>(_password).controller!.text,
          'generated-Pw-123');
    });

    testWidgets('ignore fields that are not part of the login',
        (tester) async {
      await _open(tester, _FakeAuth());
      fill!('one-time-code', '123456');
      fill!('username', ''); // a manager clearing a field is not a fill
      await tester.pump();

      expect(tester.widget<TextField>(_email).controller!.text, isEmpty);
      expect(tester.widget<TextField>(_password).controller!.text, isEmpty);
    });

    testWidgets('stop listening when the screen closes', (tester) async {
      final router = await _open(tester, _FakeAuth());
      router.go('/');
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 600));
      expect(listening, isFalse);
    });
  });

  group('error messages', () {
    test('the raw JSON a failed confirmation email returns becomes a sentence',
        () {
      final shown = AuthController.friendlyError(
          '{"code":"unexpected_failure","message":"Error sending confirmation email"}');
      expect(shown, contains('couldn\'t send its confirmation email'));
      expect(shown, isNot(contains('{')));
    });

    test('other JSON bodies are unwrapped to their message', () {
      expect(
          AuthController.friendlyError(
              '{"code":"weird","message":"Something specific happened"}'),
          'Something specific happened');
      expect(AuthController.friendlyError('{"msg":"Older format"}'),
          'Older format');
    });

    test('common server sentences say what to do next', () {
      expect(AuthController.friendlyError('Invalid login credentials'),
          'That email and password don\'t match an account.');
      expect(AuthController.friendlyError('User already registered'),
          contains('Sign in instead'));
      expect(AuthController.friendlyError('Email not confirmed'),
          contains('inbox'));
      expect(AuthController.friendlyError('email rate limit exceeded'),
          contains('Wait a minute'));
    });

    test('anything else is shown as the server said it', () {
      expect(AuthController.friendlyError('Password is too weak'),
          'Password is too weak');
      expect(AuthController.friendlyError('{not json'), '{not json');
    });
  });

  group('Enter key', () {
    testWidgets('in the email field moves on to the password when it is empty',
        (tester) async {
      final auth = _FakeAuth();
      await _open(tester, auth);
      await tester.enterText(_email, 'ada@example.com');
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pump();

      expect(auth.signIns, isEmpty); // no premature "password too short"
      expect(find.text('Password must be at least 6 characters.'), findsNothing);
      // Focus is now in the password field.
      final focused = FocusManager.instance.primaryFocus;
      expect(focused?.context?.findAncestorWidgetOfExactType<TextField>(),
          tester.widget<TextField>(_password));
    });

    testWidgets('in the email field submits when a manager filled both',
        (tester) async {
      final auth = _FakeAuth();
      await _open(tester, auth);
      await tester.enterText(_password, 'hunter22');
      await tester.enterText(_email, 'ada@example.com');
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pump(const Duration(milliseconds: 100));

      expect(auth.signIns, [('ada@example.com', 'hunter22')]);
    });

    testWidgets('in the password field submits', (tester) async {
      final auth = _FakeAuth();
      await _open(tester, auth);
      await tester.enterText(_email, 'ada@example.com');
      await tester.enterText(_password, 'hunter22');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump(const Duration(milliseconds: 100));

      expect(auth.signIns, [('ada@example.com', 'hunter22')]);
    });
  });
}
