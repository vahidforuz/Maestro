# Password management

Teachers, students and parents manage their own passwords through Supabase
Auth. Maestro stores no passwords in its own tables and has no admin path for
one user to read or set another user's password.

## Features

| Flow | Where | Supabase Auth call |
| --- | --- | --- |
| Change Password | Profile menu and More drawer (all roles), teacher Settings, student Profile → Account, parent Profile | `signInWithPassword` (verifies the current password for the same user id), then `updateUser(password, currentPassword)`, then `signOut(scope: others)` |
| Forgot Password? | Teacher, student and parent sign-in pages | `resetPasswordForEmail(email, redirectTo)` — one generic confirmation whether or not the account exists |
| Reset from link | App opened from the recovery email | supabase_flutter exchanges the PKCE code for a temporary recovery session. `PasswordRecoveryGate` shows **Reset Password** instead of the app; the page calls `updateUser(password)`, then `signOut(scope: global)`, and returns to the sign-in page with a success message |
| Expired/invalid/used link | Same | Link errors (`otp_expired`, `access_denied`, `flow_state_not_found`, missing code verifier) show "Reset Link Not Valid" with a way back to sign in |

Code: `lib/services/password_service.dart`, `lib/screens/password_screens.dart`,
`lib/screens/password_recovery_gate.dart`. Tests: `test/password_management_test.dart`.

### How a recovery session is kept away from the dashboard

`PasswordRecoveryGate` (the app's home, above `PortalShell`) treats a session as
a recovery when either:

- supabase_flutter emits `AuthChangeEvent.passwordRecovery` (link opened while
  the app runs, or at launch), or
- the session's access token carries `amr: [{method: "recovery"}]`. Supabase
  signs this claim into every token of a session created from a PKCE recovery
  link, including refreshed ones, so reloading the tab, restarting the app or
  restoring a saved session still lands on Reset Password.

While recovery is active, the portal/dashboard widgets are not built at all,
open dialogs and pages are closed so Back cannot return to them, and Cancel
signs the recovery session out. After a successful reset every session is
signed out and the user must sign in manually with the new password.

Recovery links use PKCE, so they must be opened in the same browser (web) or
on the same device (Android) that requested them. A link opened elsewhere is
reported as not valid.

Redirect targets:

- Web: the app's own origin and path plus `?password_reset=1`, for example
  `http://localhost:7358/?password_reset=1`.
- Android: `com.maestro.mobile://reset-password` (intent filter in
  `android/app/src/main/AndroidManifest.xml`).
- iOS: the Xcode project is not generated yet (see `ios/README.md`). When it is,
  add the URL scheme `com.maestro.mobile` under `CFBundleURLTypes` in
  `ios/Runner/Info.plist`.

## Local Supabase

`supabase/config.toml` allows the local web origins with any path and the
Android deep link. Restart the local stack to load the change (this does not
reset data):

```sh
npx --no-install supabase stop
npx --no-install supabase start
```

Local emails go to Mailpit at http://127.0.0.1:54324.

## Cloud staging: Dashboard settings (manual, needs approval)

`config.toml` is not pushed to the hosted project. In the Supabase Dashboard
for the staging project:

1. **Authentication → URL Configuration**
   - Site URL: the deployed web app URL.
   - Redirect URLs, add:
     - `<deployed web app URL>/**`
     - `http://localhost:7358/**` (only if staging is used from a local Chrome run)
     - `com.maestro.mobile://reset-password`
   If the redirect is not allowed, Supabase silently falls back to the Site URL.
2. **Authentication → Emails → SMTP Settings**: configure a custom SMTP
   provider. The built-in sender is heavily rate-limited and only delivers to
   members of the Supabase organization, so students and parents would not
   receive reset emails.
3. **Authentication → Emails → Templates → Reset Password**: keep
   `{{ .ConfirmationURL }}` as the link (required for the PKCE redirect).
4. **Authentication → Providers → Email** (or **Policies/Password**):
   - Minimum password length: at least 6 (the app checks 6 client-side; a
     higher server value is enforced and reported as "too weak").
   - Optionally enable "Secure password change" and "Prevent leaked passwords";
     both work with this flow.
   - Email OTP expiration controls how long the reset link stays valid
     (default 1 hour).

No database migration is required.

## Security notes

- Users can only change their own password: every call uses the signed-in
  user's session; the current password is verified for the same user id before
  the update.
- Passwords and recovery tokens are never logged, stored in tables, or put in
  error messages. Errors shown to users come from fixed strings or Supabase
  Auth messages.
- The forgot-password dialog shows the same confirmation for existing and
  unknown emails; only rate limiting is reported separately.
- Invitation-only registration for students and parents is unchanged.
