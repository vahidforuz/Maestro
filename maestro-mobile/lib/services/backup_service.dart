import 'dart:async';
import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

export 'backup_codec.dart';

class BackupService {
  BackupService(this.client,
      {this.networkTimeout = const Duration(seconds: 20)});
  final SupabaseClient client;
  final Duration networkTimeout;

  Future<bool> isAuthorizedTeacher() async {
    final user = client.auth.currentUser;
    if (user == null) return false;
    final teacherId =
        await client.rpc('maestro_current_teacher_id').timeout(networkTimeout);
    if (teacherId == null) return false;
    final profile = await client
        .from('profiles')
        .select('role')
        .eq('id', user.id)
        .maybeSingle()
        .timeout(networkTimeout);
    return profile?['role'] == 'teacher';
  }

  Future<Map<String, dynamic>> createSnapshot() async =>
      Map<String, dynamic>.from(await client
          .rpc('maestro_backup_snapshot')
          .timeout(networkTimeout) as Map);

  Future<Map<String, Uint8List>> downloadMessageAttachments(
      Map<String, dynamic> snapshot) async {
    final tables = Map<String, dynamic>.from(snapshot['tables'] as Map);
    final rows = List<dynamic>.from(tables['message_attachments'] as List);
    var total = 0;
    final result = <String, Uint8List>{};
    for (final value in rows) {
      final row = Map<String, dynamic>.from(value as Map);
      final id = row['id'] as String;
      final path = row['storage_path'] as String;
      final expected = (row['size_bytes'] as num).toInt();
      total += expected;
      if (expected < 1 || total > 16 * 1024 * 1024) {
        throw const FormatException(
            'Attachment files exceed the 16 MB media limit.');
      }
      final bytes = await client.storage
          .from('maestro-messages')
          .download(path)
          .timeout(networkTimeout);
      if (bytes.length != expected) {
        throw const FormatException('An attachment is missing or has changed.');
      }
      result[id] = bytes;
    }
    return result;
  }

  Future<DateTime?> lastBackup() async {
    final user = client.auth.currentUser;
    if (user == null) return null;
    final row = await client
        .from('teachers')
        .select('last_backup_at')
        .eq('user_id', user.id)
        .maybeSingle()
        .timeout(networkTimeout);
    return DateTime.tryParse(row?['last_backup_at']?.toString() ?? '');
  }

  Future<void> markCreated() async {
    await client.rpc('maestro_backup_mark_created').timeout(networkTimeout);
  }

  Future<Map<String, dynamic>> preview(Map<String, dynamic> backup) async =>
      Map<String, dynamic>.from(await client.rpc('maestro_backup_validate',
          params: {'p_backup': backup}).timeout(networkTimeout) as Map);

  Future<Map<String, dynamic>> merge(Map<String, dynamic> backup) async =>
      Map<String, dynamic>.from(await client.rpc('maestro_backup_merge',
          params: {'p_backup': backup}).timeout(networkTimeout) as Map);
}
