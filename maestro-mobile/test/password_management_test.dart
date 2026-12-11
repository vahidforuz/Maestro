import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maestro_mobile/screens/password_recovery_gate.dart';
import 'package:maestro_mobile/screens/password_screens.dart';
import 'package:maestro_mobile/services/password_service.dart';
import 'package:maestro_mobile/widgets/maestro_shell.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _FakePasswords implements PasswordAuth {
  final changes = <(String, String)>[];
  final recoveryEmails = <String>[];
  final recoveries = <String>[];
  int cancels = 0;
  Object? changeError;
  Object? recoveryEmailError;
  Completer<void>? pendingChange;

  @override
  Future<void> changePassword(
      String currentPassword, String newPassword) async {
    changes.add((currentPassword, newPassword));
    if (pendingChange != null) await pendingChange!.future;
    if (changeError != null) throw changeError!;
  }

  @override
  Future<void> sendRecoveryEmail(String email) async {
    recoveryEmails.add(email);
    if (recoveryEmailError != null) throw recoveryEmailError!;
  }

  @override
  Future<void> completeRecovery(String newPassword) async =>
      recoveries.add(newPassword);

  @override
  Future<void> cancelRecovery() async => cancels++;
}

/// A recovered account: a recovery session exists until the reset finishes.
class _RecoveringAccount implements PasswordAuth {
  final states = StreamController<AuthState>.broadcast();
  String password = 'old-password-1';
  Session? session = Session.fromJson(_session('user-1', amr: 'recovery'));

  bool signIn(String attempt) {
    if (attempt != password) return false;
    session = Session.fromJson(_session('user-1'));
    states.add(AuthState(AuthChangeEvent.signedIn, session));
    return true;
  }

  @override
  Future<void> completeRecovery(String newPassword) async {
    password = newPassword;
    session = null;
    states.add(const AuthState(AuthChangeEvent.signedOut, null));
  }

  @override
  Future<void> cancelRecovery() async => session = null;
  @override
  Future<void> changePassword(String currentPassword, String newPassword) =>
      throw UnimplementedError();
  @override
  Future<void> sendRecoveryEmail(String email) => throw UnimplementedError();
}

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: child));

Future<void> _openChangeDialog(WidgetTester tester, PasswordAuth fake) async {
  await tester.pumpWidget(_host(Builder(
      builder: (context) => TextButton(
          onPressed: () => showChangePasswordDialog(context, fake),
          child: const Text('open')))));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

Future<void> _fill(
    WidgetTester tester, String current, String next, String confirm) async {
  await tester.enterText(
      find.byKey(const ValueKey('current-password')), current);
  await tester.enterText(find.byKey(const ValueKey('new-password')), next);
  await tester.enterText(
      find.byKey(const ValueKey('confirm-password')), confirm);
}

String _jwt(String userId, {String amr = 'password'}) {
  String part(Map<String, Object> value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  final exp =
      DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/
          1000;
  return '${part({'alg': 'HS256', 'typ': 'JWT'})}.'
      '${part({
        'sub': userId,
        'exp': exp,
        'role': 'authenticated',
        'amr': [
          {'method': amr, 'timestamp': 1}
        ]
      })}.c2ln';
}

Map<String, Object> _user(String id) => {
      'id': id,
      'aud': 'authenticated',
      'role': 'authenticated',
      'email': 'student@example.test',
      'email_confirmed_at': '2026-01-01T00:00:00Z',
      'created_at': '2026-01-01T00:00:00Z',
      'app_metadata': {'provider': 'email'},
      'user_metadata': <String, Object>{},
    };

Map<String, Object> _session(String id, {String amr = 'password'}) => {
      'access_token': _jwt(id, amr: amr),
      'token_type': 'bearer',
      'expires_in': 3600,
      'refresh_token': 'refresh-$id',
      'user': _user(id),
    };

/// Supabase Auth stand-in that records requests and checks one password.
class _AuthServer {
  String password = 'old-password-1';
  final requests = <http.Request>[];
  http.Response Function(http.Request)? updateOverride;
  http.Response Function(http.Request)? recoverOverride;

  late final client = MockClient((request) async {
    requests.add(request);
    final path = request.url.path;
    if (path.endsWith('/auth/v1/token')) {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      if (body['password'] != password) {
        return http.Response(
            jsonEncode({
              'code': 400,
              'error_code': 'invalid_credentials',
              'msg': 'Invalid login credentials'
            }),
            400);
      }
      return http.Response(jsonEncode(_session('user-1')), 200);
    }
    if (path.endsWith('/auth/v1/user') && request.method == 'PUT') {
      if (updateOverride != null) return updateOverride!(request);
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      password = body['password'] as String;
      return http.Response(jsonEncode(_user('user-1')), 200);
    }
    if (path.endsWith('/auth/v1/recover')) {
      if (recoverOverride != null) return recoverOverride!(request);
      return http.Response('{}', 200);
    }
    if (path.endsWith('/auth/v1/logout')) return http.Response('', 204);
    return http.Response('{}', 404);
  });
}

Future<SupabaseClient> _signedInClient(_AuthServer server) async {
  final client = SupabaseClient('https://example.invalid', 'test-key',
      httpClient: server.client,
      authOptions: const AuthClientOptions(
          autoRefreshToken: false, authFlowType: AuthFlowType.implicit));
  await client.auth.signInWithPassword(
      email: 'student@example.test', password: server.password);
  server.requests.clear();
  return client;
}

void main() {
  group('validateNewPassword', () {
    test('rejects empty, blank, short and mismatched passwords', () {
      expect(validateNewPassword('', ''), isNotNull);
      expect(validateNewPassword('       ', '       '), isNotNull);
      expect(validateNewPassword('abc12', 'abc12'), contains('at least'));
      expect(
          validateNewPassword('abcdef1', 'abcdef2'), contains('do not match'));
      expect(validateNewPassword('abcdef1', 'abcdef1'), isNull);
    });
  });

  group('SupabasePasswordAuth', () {
    test('changes the password after verifying the current one', () async {
      final server = _AuthServer();
      final client = await _signedInClient(server);
      await SupabasePasswordAuth(client)
          .changePassword('old-password-1', 'new-password-2');
      final update = server.requests.singleWhere((r) => r.method == 'PUT');
      expect(jsonDecode(update.body)['password'], 'new-password-2');
      expect(server.password, 'new-password-2');
      final logout =
          server.requests.singleWhere((r) => r.url.path.endsWith('/logout'));
      expect(logout.url.queryParameters['scope'], 'others');
      expect(client.auth.currentSession, isNotNull);
      // The previous password no longer signs in; the new one does.
      await expectLater(
          client.auth.signInWithPassword(
              email: 'student@example.test', password: 'old-password-1'),
          throwsA(isA<AuthException>()));
      await client.auth.signInWithPassword(
          email: 'student@example.test', password: 'new-password-2');
      client.dispose();
    });

    test('rejects an incorrect current password without updating', () async {
      final server = _AuthServer();
      final client = await _signedInClient(server);
      await expectLater(
          SupabasePasswordAuth(client)
              .changePassword('wrong', 'new-password-2'),
          throwsA(isA<PasswordException>().having((e) => e.message, 'message',
              contains('current password is incorrect'))));
      expect(server.requests.where((r) => r.method == 'PUT'), isEmpty);
      expect(server.password, 'old-password-1');
      client.dispose();
    });

    test('reports server weak-password reasons', () async {
      final server = _AuthServer()
        ..updateOverride = (_) => http.Response(
            jsonEncode({
              'code': 422,
              'error_code': 'weak_password',
              'msg': 'Password is too weak',
              'weak_password': {
                'reasons': ['characters']
              }
            }),
            422);
      final client = await _signedInClient(server);
      await expectLater(
          SupabasePasswordAuth(client)
              .changePassword('old-password-1', 'aaaaaaaa'),
          throwsA(isA<PasswordException>()
              .having((e) => e.message, 'message', contains('too weak'))));
      client.dispose();
    });

    test('refuses to change a password without a session', () async {
      final server = _AuthServer();
      final client = SupabaseClient('https://example.invalid', 'test-key',
          httpClient: server.client,
          authOptions: const AuthClientOptions(autoRefreshToken: false));
      await expectLater(
          SupabasePasswordAuth(client).changePassword('a', 'new-password-2'),
          throwsA(isA<PasswordException>()));
      expect(server.requests, isEmpty);
      client.dispose();
    });

    test('recovery email carries the redirect and hides account existence',
        () async {
      final server = _AuthServer();
      final client = await _signedInClient(server);
      await SupabasePasswordAuth(client)
          .sendRecoveryEmail('nobody@example.test');
      final recover =
          server.requests.singleWhere((r) => r.url.path.endsWith('/recover'));
      expect(
          recover.url.queryParameters['redirect_to'], mobileRecoveryRedirect);

      server.recoverOverride = (_) => http.Response(
          jsonEncode({'code': 404, 'msg': 'User not found'}), 404);
      await expectLater(
          SupabasePasswordAuth(client).sendRecoveryEmail('nobody@example.test'),
          throwsA(isA<PasswordException>().having(
              (e) => e.message, 'message', isNot(contains('not found')))));
      client.dispose();
    });

    test('completing recovery updates the password and signs out', () async {
      final server = _AuthServer();
      final client = await _signedInClient(server);
      await SupabasePasswordAuth(client).completeRecovery('new-password-2');
      expect(server.password, 'new-password-2');
      final logout =
          server.requests.singleWhere((r) => r.url.path.endsWith('/logout'));
      expect(logout.url.queryParameters['scope'], 'global');
      expect(client.auth.currentSession, isNull);
      await expectLater(
          client.auth.signInWithPassword(
              email: 'student@example.test', password: 'old-password-1'),
          throwsA(isA<AuthException>()));
      await client.auth.signInWithPassword(
          email: 'student@example.test', password: 'new-password-2');
      client.dispose();
    });
  });

  group('Change Password dialog', () {
    testWidgets('saves a valid change and confirms success', (tester) async {
      final fake = _FakePasswords();
      await _openChangeDialog(tester, fake);
      await _fill(tester, 'old-password-1', 'new-password-2', 'new-password-2');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(fake.changes, [('old-password-1', 'new-password-2')]);
      expect(find.byType(ChangePasswordDialog), findsNothing);
      expect(find.text('Your password has been changed.'), findsOneWidget);
    });

    testWidgets('blocks mismatched, weak and empty input', (tester) async {
      final fake = _FakePasswords();
      await _openChangeDialog(tester, fake);
      await tester.tap(find.text('Save'));
      await tester.pump();
      expect(find.text('Enter your current password.'), findsOneWidget);
      await _fill(tester, 'old-password-1', 'new-password-2', 'different-3');
      await tester.tap(find.text('Save'));
      await tester.pump();
      expect(find.text('The passwords do not match.'), findsOneWidget);
      await _fill(tester, 'old-password-1', 'abc', 'abc');
      await tester.tap(find.text('Save'));
      await tester.pump();
      expect(
          find.textContaining('at least $minimumPasswordLength'), findsWidgets);
      expect(fake.changes, isEmpty);
    });

    testWidgets('shows an incorrect current password error', (tester) async {
      final fake = _FakePasswords()
        ..changeError =
            const PasswordException('The current password is incorrect.');
      await _openChangeDialog(tester, fake);
      await _fill(tester, 'wrong', 'new-password-2', 'new-password-2');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('The current password is incorrect.'), findsOneWidget);
      expect(find.byType(ChangePasswordDialog), findsOneWidget);
    });

    testWidgets('prevents duplicate submissions while saving', (tester) async {
      final fake = _FakePasswords()..pendingChange = Completer<void>();
      await _openChangeDialog(tester, fake);
      await _fill(tester, 'old-password-1', 'new-password-2', 'new-password-2');
      await tester.tap(find.byType(FilledButton));
      await tester.pump();
      await tester.tap(find.byType(FilledButton), warnIfMissed: false);
      await tester.pump();
      expect(fake.changes, hasLength(1));
      fake.pendingChange!.complete();
      await tester.pumpAndSettle();
    });

    testWidgets('toggles password visibility', (tester) async {
      await _openChangeDialog(tester, _FakePasswords());
      TextField field() => tester.widget<TextField>(find.descendant(
          of: find.byKey(const ValueKey('new-password')),
          matching: find.byType(TextField)));
      expect(field().obscureText, isTrue);
      await tester.tap(find.descendant(
          of: find.byKey(const ValueKey('new-password')),
          matching: find.byTooltip('Show password')));
      await tester.pump();
      expect(field().obscureText, isFalse);
    });

    testWidgets('cancel closes without changing anything', (tester) async {
      final fake = _FakePasswords();
      await _openChangeDialog(tester, fake);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(ChangePasswordDialog), findsNothing);
      expect(fake.changes, isEmpty);
    });
  });

  testWidgets('forgot password shows one generic confirmation', (tester) async {
    final fake = _FakePasswords();
    await tester.pumpWidget(_host(Builder(
        builder: (context) => TextButton(
            onPressed: () => showForgotPasswordDialog(context, fake,
                email: 'parent@example.test'),
            child: const Text('forgot')))));
    await tester.tap(find.text('forgot'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send reset link'));
    await tester.pumpAndSettle();
    expect(fake.recoveryEmails, ['parent@example.test']);
    expect(find.textContaining('If an account exists'), findsOneWidget);
  });

  group('PasswordRecoveryGate', () {
    const dashboard = 'account dashboard';
    Session? recoverySession() =>
        Session.fromJson(_session('user-1', amr: 'recovery'));
    Session? normalSession() => Session.fromJson(_session('user-1'));

    Future<StreamController<AuthState>> pumpGate(
        WidgetTester tester, PasswordAuth passwords,
        {bool fromLink = true,
        Session? Function()? currentSession,
        Widget? child}) async {
      final states = StreamController<AuthState>();
      addTearDown(states.close);
      await tester.pumpWidget(MaterialApp(
          home: PasswordRecoveryGate(
              authStates: states.stream,
              currentSession: currentSession ?? () => null,
              passwords: passwords,
              openedFromRecoveryLink: fromLink,
              child: child ?? const Scaffold(body: Text(dashboard)))));
      return states;
    }

    test('recognises recovery sessions from the signed amr claim', () {
      expect(isRecoverySession(recoverySession()), isTrue);
      expect(isRecoverySession(normalSession()), isFalse);
      expect(isRecoverySession(null), isFalse);
    });

    testWidgets('a recovery event opens Reset Password, never the dashboard',
        (tester) async {
      final fake = _FakePasswords();
      final states = await pumpGate(tester, fake);
      states
          .add(AuthState(AuthChangeEvent.passwordRecovery, recoverySession()));
      await tester.pumpAndSettle();
      expect(
          find.widgetWithText(FilledButton, 'Reset Password'), findsOneWidget);
      // The app below is not built at all, not merely hidden.
      expect(find.text(dashboard, skipOffstage: false), findsNothing);
      // Recovery never asks for the previous password.
      expect(find.byKey(const ValueKey('current-password')), findsNothing);
    });

    testWidgets('a restored recovery session (reload or restart) still resets',
        (tester) async {
      await pumpGate(tester, _FakePasswords(), currentSession: recoverySession);
      await tester.pump();
      expect(
          find.widgetWithText(FilledButton, 'Reset Password'), findsOneWidget);
      expect(find.text(dashboard, skipOffstage: false), findsNothing);
    });

    testWidgets('a recovery session arriving as a normal sign-in still resets',
        (tester) async {
      final states = await pumpGate(tester, _FakePasswords());
      expect(find.text(dashboard), findsOneWidget);
      states.add(AuthState(AuthChangeEvent.signedIn, recoverySession()));
      await tester.pumpAndSettle();
      expect(find.text(dashboard, skipOffstage: false), findsNothing);
      expect(
          find.widgetWithText(FilledButton, 'Reset Password'), findsOneWidget);
    });

    testWidgets('a normal sign-in opens the app as before', (tester) async {
      final states = await pumpGate(tester, _FakePasswords(),
          currentSession: normalSession);
      states.add(AuthState(AuthChangeEvent.signedIn, normalSession()));
      await tester.pumpAndSettle();
      expect(find.text(dashboard), findsOneWidget);
    });

    testWidgets('pages open above the app are closed when recovery starts',
        (tester) async {
      final states = await pumpGate(tester, _FakePasswords(),
          child: Builder(
              builder: (context) => Scaffold(
                  body: TextButton(
                      onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                              builder: (_) =>
                                  const Scaffold(body: Text('student page')))),
                      child: const Text(dashboard)))));
      await tester.tap(find.text(dashboard));
      await tester.pumpAndSettle();
      expect(find.text('student page'), findsOneWidget);
      states
          .add(AuthState(AuthChangeEvent.passwordRecovery, recoverySession()));
      await tester.pumpAndSettle();
      expect(find.text('student page', skipOffstage: false), findsNothing);
      expect(
          find.widgetWithText(FilledButton, 'Reset Password'), findsOneWidget);
      expect(Navigator.of(tester.element(find.byType(Scaffold).first)).canPop(),
          isFalse);
    });

    testWidgets('mismatch and weak passwords are refused on Reset Password',
        (tester) async {
      final fake = _FakePasswords();
      await pumpGate(tester, fake, currentSession: recoverySession);
      await tester.pump();
      await tester.enterText(
          find.byKey(const ValueKey('reset-new-password')), 'new-password-2');
      await tester.enterText(
          find.byKey(const ValueKey('reset-confirm-password')), 'mismatch-9');
      await tester.tap(find.widgetWithText(FilledButton, 'Reset Password'));
      await tester.pump();
      expect(find.text('The passwords do not match.'), findsOneWidget);
      await tester.enterText(
          find.byKey(const ValueKey('reset-new-password')), 'abc');
      await tester.enterText(
          find.byKey(const ValueKey('reset-confirm-password')), 'abc');
      await tester.tap(find.widgetWithText(FilledButton, 'Reset Password'));
      await tester.pump();
      expect(
          find.textContaining('at least $minimumPasswordLength'), findsWidgets);
      expect(fake.recoveries, isEmpty);
    });

    testWidgets(
        'end to end: reset, sign out, back to sign in, old password rejected',
        (tester) async {
      final auth = _RecoveringAccount();
      await tester.pumpWidget(MaterialApp(
          home: PasswordRecoveryGate(
              authStates: auth.states.stream,
              currentSession: () => auth.session,
              passwords: auth,
              openedFromRecoveryLink: true,
              child: const Scaffold(body: Text(dashboard)))));
      addTearDown(auth.states.close);
      await tester.pump();
      expect(find.text(dashboard, skipOffstage: false), findsNothing);
      await tester.enterText(
          find.byKey(const ValueKey('reset-new-password')), 'new-password-2');
      await tester.enterText(
          find.byKey(const ValueKey('reset-confirm-password')),
          'new-password-2');
      await tester.tap(find.widgetWithText(FilledButton, 'Reset Password'));
      await tester.pumpAndSettle();
      expect(auth.password, 'new-password-2');
      expect(auth.session, isNull);
      expect(find.text(dashboard), findsOneWidget);
      expect(find.textContaining('Sign in with your new password'),
          findsOneWidget);
      expect(auth.signIn('old-password-1'), isFalse);
      expect(auth.signIn('new-password-2'), isTrue);
      await tester.pumpAndSettle();
      expect(find.text(dashboard), findsOneWidget);
    });

    for (final (name, error) in [
      (
        'expired',
        const AuthException('Email link is invalid or has expired',
            statusCode: 'otp_expired', code: 'access_denied')
      ),
      (
        'used or unknown',
        const AuthException('invalid flow state', code: 'flow_state_not_found')
      ),
      (
        'opened in another browser',
        const AuthException('Code verifier could not be found in local storage.')
      ),
    ]) {
      testWidgets('an $name link explains the problem', (tester) async {
        final states = await pumpGate(tester, _FakePasswords());
        states.addError(error);
        await tester.pumpAndSettle();
        expect(find.text('Reset Link Not Valid'), findsOneWidget);
        await tester.tap(find.text('Back to sign in'));
        await tester.pumpAndSettle();
        expect(find.text(dashboard), findsOneWidget);
      });
    }

    testWidgets('ignores unrelated auth errors', (tester) async {
      final states = await pumpGate(tester, _FakePasswords());
      states
          .addError(const AuthException('Session expired.', code: 'session_expired'));
      await tester.pumpAndSettle();
      expect(find.text(dashboard), findsOneWidget);
    });

    testWidgets('ignores link errors not from a recovery link', (tester) async {
      final states = await pumpGate(tester, _FakePasswords(), fromLink: false);
      states.addError(const AuthException('Email link is invalid or has expired',
          statusCode: 'otp_expired', code: 'access_denied'));
      await tester.pumpAndSettle();
      expect(find.text(dashboard), findsOneWidget);
    });
  });

  testWidgets('every portal shell offers Change Password', (tester) async {
    var opened = 0;
    await tester.pumpWidget(MaterialApp(
        home: MaestroShell(
      title: 'Maestro',
      userName: 'Pat',
      body: const SizedBox(),
      selectedIndex: 0,
      destinations: [
        for (final label in ['Home', 'Calendar', 'Messages', 'Alerts'])
          MaestroDestination(label, Icons.circle, () {}),
      ],
      onProfile: () {},
      onSettings: () {},
      onSignOut: () {},
      onChangePassword: () => opened++,
    )));
    await tester.tap(find.byTooltip('Profile menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Change Password'));
    await tester.pumpAndSettle();
    expect(opened, 1);
  });
}
