import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/password_service.dart';
import 'password_screens.dart';

enum _RecoveryState { none, resetting, linkError }

/// Takes priority over normal navigation while a password recovery is in
/// progress.
///
/// A recovery is detected either from the `passwordRecovery` event that
/// supabase_flutter emits when it exchanges a recovery link, or from the
/// current session itself (see [isRecoverySession]), so a reload, an app
/// restart or a restored session still lands on the reset page. While it is
/// active the app ([child]) is not built at all: no dashboard opens and no
/// portal data is loaded with the temporary recovery session.
///
/// Link failures (expired, invalid, already used) arrive as stream errors and
/// show an explanation instead.
class PasswordRecoveryGate extends StatefulWidget {
  const PasswordRecoveryGate(
      {super.key,
      required this.authStates,
      required this.currentSession,
      required this.passwords,
      required this.child,
      bool? openedFromRecoveryLink})
      : _openedFromRecoveryLink = openedFromRecoveryLink;

  final Stream<AuthState> authStates;
  final Session? Function() currentSession;
  final PasswordAuth passwords;
  final Widget child;
  final bool? _openedFromRecoveryLink;

  /// On web the recovery redirect carries [webRecoveryMarker]. On mobile the
  /// app's deep link is only used for password recovery.
  bool get openedFromRecoveryLink =>
      _openedFromRecoveryLink ??
      (!kIsWeb || Uri.base.queryParameters.containsKey(webRecoveryMarker));

  @override
  State<PasswordRecoveryGate> createState() => _PasswordRecoveryGateState();
}

class _PasswordRecoveryGateState extends State<PasswordRecoveryGate> {
  static const _linkErrorCodes = {
    'access_denied',
    'otp_expired',
    'flow_state_not_found',
    'flow_state_expired',
    'bad_code_verifier',
  };

  StreamSubscription<AuthState>? _subscription;
  late _RecoveryState _state = isRecoverySession(widget.currentSession())
      ? _RecoveryState.resetting
      : _RecoveryState.none;

  @override
  void initState() {
    super.initState();
    _subscription = widget.authStates.listen((state) {
      if (!mounted) return;
      if (state.event == AuthChangeEvent.passwordRecovery ||
          (state.session != null && isRecoverySession(state.session))) {
        _show(_RecoveryState.resetting);
      }
    }, onError: (Object error) {
      if (mounted && widget.openedFromRecoveryLink && _isLinkError(error)) {
        _show(_RecoveryState.linkError);
      }
    });
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  static bool _isLinkError(Object error) {
    if (error is AuthPKCEGrantCodeExchangeError) return true;
    if (error is! AuthException) return false;
    return _linkErrorCodes.contains(error.code) ||
        _linkErrorCodes.contains(error.statusCode) ||
        error.message.contains('Code verifier');
  }

  /// Closes dialogs and pages opened above the app so the recovery screen is
  /// on top and Back cannot return to them.
  void _clearRoutes() {
    final navigator = Navigator.maybeOf(context);
    navigator?.popUntil((route) => route.isFirst);
  }

  void _show(_RecoveryState state) {
    if (_state == state) return;
    _clearRoutes();
    setState(() => _state = state);
  }

  void _clearRecoveryUrl() {
    if (!kIsWeb) return;
    final query = Map<String, String>.from(Uri.base.queryParameters)
      ..remove(webRecoveryMarker)
      ..remove('error')
      ..remove('error_code')
      ..remove('error_description');
    unawaited(SystemNavigator.routeInformationUpdated(
        uri: Uri(
            path: Uri.base.path, queryParameters: query.isEmpty ? null : query),
        replace: true));
  }

  void _finish(bool changed) {
    if (!mounted) return;
    _clearRecoveryUrl();
    _clearRoutes();
    setState(() => _state = _RecoveryState.none);
    if (changed) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(
          content: Text('Password updated. Sign in with your new password.')));
    }
  }

  @override
  Widget build(BuildContext context) => switch (_state) {
        _RecoveryState.resetting =>
          ResetPasswordScreen(passwords: widget.passwords, onFinished: _finish),
        _RecoveryState.linkError =>
          RecoveryLinkErrorScreen(onBack: () => _finish(false)),
        _RecoveryState.none => widget.child,
      };
}
