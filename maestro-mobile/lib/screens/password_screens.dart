import 'package:flutter/material.dart';

import '../services/password_service.dart';
import '../widgets/maestro_card.dart';

/// Password input with a show/hide toggle.
class PasswordField extends StatefulWidget {
  const PasswordField(
      {super.key,
      required this.controller,
      required this.label,
      this.autofillHints,
      this.onSubmitted,
      this.enabled = true});

  final TextEditingController controller;
  final String label;
  final Iterable<String>? autofillHints;
  final ValueChanged<String>? onSubmitted;
  final bool enabled;

  @override
  State<PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<PasswordField> {
  bool _visible = false;

  @override
  Widget build(BuildContext context) => TextField(
        controller: widget.controller,
        enabled: widget.enabled,
        obscureText: !_visible,
        enableSuggestions: false,
        autocorrect: false,
        autofillHints: widget.autofillHints,
        onSubmitted: widget.onSubmitted,
        decoration: InputDecoration(
          labelText: widget.label,
          suffixIcon: IconButton(
            tooltip: _visible ? 'Hide password' : 'Show password',
            icon: Icon(_visible
                ? Icons.visibility_off_outlined
                : Icons.visibility_outlined),
            onPressed: () => setState(() => _visible = !_visible),
          ),
        ),
      );
}

Future<void> showChangePasswordDialog(
    BuildContext context, PasswordAuth passwords) async {
  final changed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ChangePasswordDialog(passwords: passwords));
  if (changed == true && context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('Your password has been changed.')));
  }
}

class ChangePasswordDialog extends StatefulWidget {
  const ChangePasswordDialog({super.key, required this.passwords});
  final PasswordAuth passwords;

  @override
  State<ChangePasswordDialog> createState() => _ChangePasswordDialogState();
}

class _ChangePasswordDialogState extends State<ChangePasswordDialog> {
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    final error = _current.text.isEmpty
        ? 'Enter your current password.'
        : validateNewPassword(_next.text, _confirm.text);
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.passwords.changePassword(_current.text, _next.text);
      if (mounted) Navigator.pop(context, true);
    } on PasswordException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not change the password. Try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Change Password'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: AutofillGroup(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                PasswordField(
                    key: const ValueKey('current-password'),
                    controller: _current,
                    enabled: !_busy,
                    label: 'Current password',
                    autofillHints: const [AutofillHints.password]),
                const SizedBox(height: 10),
                PasswordField(
                    key: const ValueKey('new-password'),
                    controller: _next,
                    enabled: !_busy,
                    label: 'New password',
                    autofillHints: const [AutofillHints.newPassword]),
                const SizedBox(height: 10),
                PasswordField(
                    key: const ValueKey('confirm-password'),
                    controller: _confirm,
                    enabled: !_busy,
                    label: 'Confirm new password',
                    autofillHints: const [AutofillHints.newPassword],
                    onSubmitted: (_) => _save()),
                const SizedBox(height: 8),
                Text('At least $minimumPasswordLength characters.',
                    style: Theme.of(context).textTheme.bodySmall),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(_error!,
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.error)),
                  ),
              ]),
            ),
          ),
        ),
        actions: [
          TextButton(
              onPressed: _busy ? null : () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: _busy ? null : _save,
              child: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('Save')),
        ],
      );
}

/// Opens the shared "Forgot Password?" dialog, prefilled with [email].
Future<void> showForgotPasswordDialog(
        BuildContext context, PasswordAuth passwords, {String email = ''}) =>
    showDialog<void>(
        context: context,
        builder: (_) =>
            ForgotPasswordDialog(passwords: passwords, initialEmail: email));

class ForgotPasswordDialog extends StatefulWidget {
  const ForgotPasswordDialog(
      {super.key, required this.passwords, this.initialEmail = ''});
  final PasswordAuth passwords;
  final String initialEmail;

  @override
  State<ForgotPasswordDialog> createState() => _ForgotPasswordDialogState();
}

class _ForgotPasswordDialogState extends State<ForgotPasswordDialog> {
  static const sentMessage =
      'If an account exists for this email, a password reset link has been '
      'sent. Open it on this device to choose a new password.';
  late final _email = TextEditingController(text: widget.initialEmail);
  bool _busy = false;
  bool _sent = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_busy) return;
    final email = _email.text.trim();
    if (email.isEmpty || !email.contains('@')) {
      setState(() => _error = 'Enter a valid email address.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.passwords.sendRecoveryEmail(email);
      if (mounted) setState(() => _sent = true);
    } on PasswordException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error =
            'Could not send the reset email right now. Try again later.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Reset Password'),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (_sent)
              const Text(sentMessage)
            else ...[
              const Text(
                  'Enter the email you sign in with. We will send you a link to choose a new password.'),
              const SizedBox(height: 12),
              TextField(
                  controller: _email,
                  enabled: !_busy,
                  autofocus: widget.initialEmail.isEmpty,
                  keyboardType: TextInputType.emailAddress,
                  autofillHints: const [AutofillHints.email],
                  onSubmitted: (_) => _send(),
                  decoration: const InputDecoration(labelText: 'Email')),
            ],
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(_error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
          ]),
        ),
        actions: _sent
            ? [
                FilledButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Back to sign in')),
              ]
            : [
                TextButton(
                    onPressed: _busy ? null : () => Navigator.pop(context),
                    child: const Text('Cancel')),
                FilledButton(
                    onPressed: _busy ? null : _send,
                    child: const Text('Send reset link')),
              ],
      );
}

/// Shown after the user opens a valid recovery link.
class ResetPasswordScreen extends StatefulWidget {
  const ResetPasswordScreen(
      {super.key, required this.passwords, required this.onFinished});
  final PasswordAuth passwords;

  /// Called with `true` after the password was changed and the user signed
  /// out, or `false` when the user cancelled.
  final ValueChanged<bool> onFinished;

  @override
  State<ResetPasswordScreen> createState() => _ResetPasswordScreenState();
}

class _ResetPasswordScreenState extends State<ResetPasswordScreen> {
  final _next = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _next.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    final error = validateNewPassword(_next.text, _confirm.text);
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.passwords.completeRecovery(_next.text);
      widget.onFinished(true);
    } on PasswordException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not update the password. Try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cancel() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.passwords.cancelRecovery();
    } catch (_) {
      // The local session is cleared even when the network call fails.
    }
    widget.onFinished(false);
  }

  @override
  Widget build(BuildContext context) => _RecoveryFrame(
        title: 'Reset Password',
        children: [
          const Text(
              'Choose a new password for your Maestro account. You will sign in again with it afterwards.'),
          const SizedBox(height: 16),
          PasswordField(
              key: const ValueKey('reset-new-password'),
              controller: _next,
              enabled: !_busy,
              label: 'New password',
              autofillHints: const [AutofillHints.newPassword]),
          const SizedBox(height: 10),
          PasswordField(
              key: const ValueKey('reset-confirm-password'),
              controller: _confirm,
              enabled: !_busy,
              label: 'Confirm new password',
              autofillHints: const [AutofillHints.newPassword],
              onSubmitted: (_) => _save()),
          const SizedBox(height: 8),
          Text('At least $minimumPasswordLength characters.',
              style: Theme.of(context).textTheme.bodySmall),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(_error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          const SizedBox(height: 16),
          Wrap(spacing: 10, runSpacing: 10, children: [
            FilledButton(
                onPressed: _busy ? null : _save,
                child: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Text('Reset Password')),
            TextButton(
                onPressed: _busy ? null : _cancel, child: const Text('Cancel')),
          ]),
        ],
      );
}

/// Shown when a recovery link is expired, invalid or already used.
class RecoveryLinkErrorScreen extends StatelessWidget {
  const RecoveryLinkErrorScreen({super.key, required this.onBack});
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => _RecoveryFrame(
        title: 'Reset Link Not Valid',
        children: [
          const Text(
              'This password reset link is invalid, has expired, or has already '
              'been used. Request a new link from the sign-in page, and open it '
              'on the same device and browser you used to request it.'),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton(
                onPressed: onBack, child: const Text('Back to sign in')),
          ),
        ],
      );
}

class _RecoveryFrame extends StatelessWidget {
  const _RecoveryFrame({required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: MaestroCard(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(title,
                          style: Theme.of(context).textTheme.headlineSmall),
                      const SizedBox(height: 12),
                      ...children,
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}
