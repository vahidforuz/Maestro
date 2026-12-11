import 'package:supabase_flutter/supabase_flutter.dart';

/// True when the `send-invitation` Edge Function could not run or cannot send
/// email, and the invitation can instead be issued by the teacher-authorized
/// RPC for manual sharing.
///
/// - HTTP 503 `name resolution failed`: the local API gateway cannot resolve
///   the Edge Runtime container (it is not running).
/// - HTTP 404 function not found: the function is not deployed to the
///   project (Supabase Cloud) or not loaded by the local Edge Runtime.
/// - HTTP 400 `Invitation email is not configured.`: the function checks its
///   email secrets before creating an invitation.
///
/// In all three cases the function created no invitation.
bool canDeliverInvitationManually(FunctionsHttpException error) {
  final details = error.details.toString().toLowerCase();
  return (error.status == 503 && details.contains('name resolution failed')) ||
      (error.status == 404 &&
          details.contains('function') &&
          details.contains('not found')) ||
      (error.status == 400 &&
          details.contains('invitation email is not configured.'));
}

/// A `send-invitation` failure with a message safe to show to the teacher.
class InvitationException implements Exception {
  const InvitationException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// A readable message for other `send-invitation` failures. The function's own
/// error text is kept because it explains the cause (for example an invalid
/// email or access denied); raw exception dumps are not shown.
String describeInvitationError(FunctionsHttpException error) {
  final details = error.details;
  final message =
      details is Map ? details['error'] ?? details['message'] : null;
  if (error.status == 401) {
    return 'Your session has expired. Sign out and sign in again, then retry.';
  }
  if (message is String && message.trim().isNotEmpty) {
    return 'Could not create the invitation: ${message.trim()}';
  }
  return 'Could not create the invitation (HTTP ${error.status}). Try again later.';
}
