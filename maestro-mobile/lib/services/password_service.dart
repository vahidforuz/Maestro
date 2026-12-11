import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Mirrors `auth.minimum_password_length` in supabase/config.toml. The server
/// remains the authority: stricter cloud rules surface as weak-password errors.
const minimumPasswordLength = 6;

/// Android deep link registered in AndroidManifest.xml for recovery emails.
const mobileRecoveryRedirect = 'com.maestro.mobile://reset-password';

/// Query marker added to the web redirect so the app can tell a failed
/// recovery link apart from other auth links.
const webRecoveryMarker = 'password_reset';

/// True when [session] was issued by a password recovery link.
///
/// Supabase Auth records how a session was obtained in the signed `amr`
/// claim of its access token; PKCE recovery links produce `recovery`. Unlike
/// the one-time `passwordRecovery` event, the claim survives reloads, app
/// restarts and token refreshes, so a recovery session can never be mistaken
/// for a normal sign-in.
bool isRecoverySession(Session? session) {
  if (session == null) return false;
  try {
    final amr = decodeJwt(session.accessToken).payload.claims['amr'];
    return amr is List &&
        amr.any((entry) => entry is Map && entry['method'] == 'recovery');
  } catch (_) {
    return false;
  }
}

/// A user-facing password failure. Messages never contain passwords or tokens.
class PasswordException implements Exception {
  const PasswordException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Client-side checks shared by change and reset forms.
String? validateNewPassword(String password, String confirmation) {
  if (password.isEmpty) return 'Enter a new password.';
  if (password.trim().isEmpty) return 'The password cannot be only spaces.';
  if (password.length < minimumPasswordLength) {
    return 'The password must be at least $minimumPasswordLength characters.';
  }
  if (password != confirmation) return 'The passwords do not match.';
  return null;
}

/// Password management for the signed-in user, using only Supabase Auth.
abstract interface class PasswordAuth {
  /// Verifies [currentPassword] and sets [newPassword] for the current user.
  Future<void> changePassword(String currentPassword, String newPassword);

  /// Requests a recovery email. Completes normally whether or not the account
  /// exists, so callers can show one generic confirmation.
  Future<void> sendRecoveryEmail(String email);

  /// Sets the password for a user signed in through a recovery link, then
  /// signs out so they log in again with the new password.
  Future<void> completeRecovery(String newPassword);

  /// Ends a recovery session without changing the password.
  Future<void> cancelRecovery();
}

class SupabasePasswordAuth implements PasswordAuth {
  const SupabasePasswordAuth(this._client);

  final SupabaseClient _client;

  static String recoveryRedirect() {
    if (!kIsWeb) return mobileRecoveryRedirect;
    final base = Uri.base;
    return Uri(
        scheme: base.scheme,
        host: base.host,
        port: base.hasPort ? base.port : null,
        path: base.path.isEmpty ? '/' : base.path,
        queryParameters: {webRecoveryMarker: '1'}).toString();
  }

  @override
  Future<void> changePassword(
      String currentPassword, String newPassword) async {
    final user = _client.auth.currentUser;
    final email = user?.email;
    if (user == null || email == null || email.isEmpty) {
      throw const PasswordException('Sign in again to change your password.');
    }
    if (currentPassword.isEmpty) {
      throw const PasswordException('Enter your current password.');
    }
    if (currentPassword == newPassword) {
      throw const PasswordException(
          'The new password must be different from the current password.');
    }
    // Re-authenticate the same account to prove knowledge of the current
    // password; this works whether or not the project enforces it on update.
    try {
      final response = await _client.auth
          .signInWithPassword(email: email, password: currentPassword);
      if (response.user?.id != user.id) {
        throw const PasswordException('Sign in again to change your password.');
      }
    } on AuthException catch (error) {
      if (error.code == 'invalid_credentials' || error.statusCode == '400') {
        throw const PasswordException('The current password is incorrect.');
      }
      throw PasswordException(_describe(error));
    }
    try {
      await _client.auth.updateUser(UserAttributes(
          password: newPassword, currentPassword: currentPassword));
    } on AuthException catch (error) {
      throw PasswordException(_describe(error));
    }
    // End sessions on other devices; this one stays signed in. The password
    // is already changed, so a failure here is not reported as one.
    try {
      await _client.auth.signOut(scope: SignOutScope.others);
    } catch (_) {}
  }

  @override
  Future<void> sendRecoveryEmail(String email) async {
    try {
      await _client.auth
          .resetPasswordForEmail(email, redirectTo: recoveryRedirect());
    } on AuthException catch (error) {
      if (error.statusCode == '429' ||
          error.code == ErrorCode.overEmailSendRateLimit.code ||
          error.code == ErrorCode.overRequestRateLimit.code) {
        throw const PasswordException(
            'Too many requests. Wait a few minutes and try again.');
      }
      // Other failures are reported generically so the response never
      // reveals whether an account exists.
      throw const PasswordException(
          'Could not send the reset email right now. Try again later.');
    }
  }

  @override
  Future<void> completeRecovery(String newPassword) async {
    if (_client.auth.currentSession == null) {
      throw const PasswordException(
          'This reset link has expired. Request a new one.');
    }
    try {
      await _client.auth.updateUser(UserAttributes(password: newPassword));
    } on AuthException catch (error) {
      throw PasswordException(_describe(error));
    }
    // Whoever requested the link must sign in again, and any other session
    // (for example one opened with the forgotten password) is ended too.
    try {
      await _client.auth.signOut(scope: SignOutScope.global);
    } on AuthException {
      await _client.auth.signOut(scope: SignOutScope.local);
    }
  }

  @override
  Future<void> cancelRecovery() => _client.auth.signOut();

  static String _describe(AuthException error) {
    if (error is AuthWeakPasswordException) {
      final reasons = error.reasons.map((reason) => switch (reason) {
            'length' => 'it must be at least $minimumPasswordLength characters',
            'characters' => 'it needs more character types',
            'pwned' => 'it appears in a known data breach',
            _ => reason,
          });
      return reasons.isEmpty
          ? 'The new password is too weak.'
          : 'The new password is too weak: ${reasons.join('; ')}.';
    }
    if (error.code == ErrorCode.samePassword.code) {
      return 'The new password must be different from the current password.';
    }
    if (error.code == ErrorCode.reauthenticationNeeded.code) {
      return 'Sign out and sign in again, then change your password.';
    }
    if (error.statusCode == '429' ||
        error.code == ErrorCode.overRequestRateLimit.code) {
      return 'Too many attempts. Wait a few minutes and try again.';
    }
    if (error is AuthSessionMissingException) {
      return 'Your session has expired. Sign in again.';
    }
    return error.message;
  }
}
