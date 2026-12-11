import 'package:supabase_flutter/supabase_flutter.dart';
import 'invitation_delivery.dart';

class ParentPortalService {
  const ParentPortalService(this.client);

  final SupabaseClient client;

  Future<List<Map<String, dynamic>>> loadPortals() async {
    final value = await client.rpc('maestro_parent_portal_data');
    return (value as List<dynamic>)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
  }

  Future<bool> checkInvitation(String token, String email) async =>
      await client.rpc('maestro_check_parent_invitation', params: {
        'p_token': token,
        'p_email': email,
      }) as bool;

  Future<void> accept(String token) async {
    await client
        .rpc('maestro_accept_parent_invitation', params: {'p_token': token});
  }

  Future<Map<String, dynamic>> management(int studentId) async {
    final value = await client.rpc('maestro_parent_management',
        params: {'p_student_app_id': studentId});
    return Map<String, dynamic>.from(value as Map);
  }

  Future<Map<String, dynamic>> invite(int studentId, String name, String email,
      {String relationship = 'Other'}) async {
    try {
      final response = await client.functions.invoke('send-invitation', body: {
        'kind': 'parent',
        'studentId': studentId,
        'name': name,
        'email': email,
        'relationship': relationship,
      });
      return Map<String, dynamic>.from(response.data as Map);
    } on FunctionsHttpException catch (error) {
      if (!canDeliverInvitationManually(error)) {
        throw InvitationException(describeInvitationError(error));
      }
      final value = await client.rpc('maestro_invite_parent', params: {
        'p_student_app_id': studentId,
        'p_name': name,
        'p_email': email,
        'p_relationship': relationship,
      });
      return {
        ...Map<String, dynamic>.from(value as Map),
        'delivered': false,
      };
    }
  }

  Future<void> revokeInvitation(String id) async {
    await client.rpc('maestro_revoke_parent_invitation',
        params: {'p_invitation_id': id});
  }

  Future<void> remove(int studentId, String parentUserId) async {
    await client.rpc('maestro_remove_parent_access', params: {
      'p_student_app_id': studentId,
      'p_parent_user_id': parentUserId,
    });
  }
}
