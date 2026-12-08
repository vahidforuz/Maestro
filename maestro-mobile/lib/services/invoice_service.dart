import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

class InvoiceService {
  const InvoiceService(this.client);
  final SupabaseClient client;

  Future<String> teacherId() async {
    final row = await client
        .from('teachers')
        .select('id')
        .eq('user_id', client.auth.currentUser!.id)
        .single();
    return row['id'] as String;
  }

  Future<String> studentId(int appId) async {
    final row =
        await client.from('students').select('id').eq('app_id', appId).single();
    return row['id'] as String;
  }

  Future<Map<String, dynamic>> overview() async {
    final result = await client.rpc('maestro_invoice_overview');
    return Map<String, dynamic>.from(result as Map);
  }

  Future<List<Map<String, dynamic>>> list(
      {String? teacherId,
      String? studentId,
      String? status,
      DateTime? issueFrom,
      DateTime? issueTo,
      DateTime? periodFrom,
      DateTime? periodTo,
      int offset = 0,
      int limit = 25}) async {
    var query = client.from('invoices').select(
        'id,teacher_id,student_id,source,period_start,period_end,issue_date,'
        'due_date,invoice_number,status,delivery_status,currency,studio_snapshot,'
        'student_snapshot,recipient_snapshot,payment_instructions,subtotal_cents,'
        'discount_cents,tax_cents,total_cents,paid_cents,created_at');
    if (teacherId != null) query = query.eq('teacher_id', teacherId);
    if (studentId != null) query = query.eq('student_id', studentId);
    if (status != null && status != 'all') query = query.eq('status', status);
    String day(DateTime value) => value.toIso8601String().substring(0, 10);
    if (issueFrom != null) query = query.gte('issue_date', day(issueFrom));
    if (issueTo != null) query = query.lte('issue_date', day(issueTo));
    if (periodFrom != null) query = query.gte('period_end', day(periodFrom));
    if (periodTo != null) query = query.lte('period_start', day(periodTo));
    final rows = await query
        .order('created_at', ascending: false)
        .range(offset, offset + limit - 1);
    return rows.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  Future<List<Map<String, dynamic>>> items(String invoiceId) async {
    final rows = await client
        .from('invoice_items')
        .select('id,lesson_id,kind,description,service_date,duration_minutes,'
            'quantity,unit_cents,amount_cents')
        .eq('invoice_id', invoiceId)
        .order('service_date');
    return rows.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  Future<List<Map<String, dynamic>>> payments(String invoiceId) async {
    final rows = await client
        .from('invoice_payment_allocations')
        .select('amount_cents,created_at,payment_id')
        .eq('invoice_id', invoiceId)
        .order('created_at');
    return rows.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  Future<List<Map<String, dynamic>>> paymentsForStudent(
      String studentId) async {
    final rows = await client
        .from('payments')
        .select('id,amount,payment_date,method')
        .eq('student_id', studentId)
        .order('payment_date', ascending: false);
    return rows.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  Future<List<Map<String, dynamic>>> notifications() async {
    final rows = await client
        .from('invoice_notifications')
        .select('kind,created_at')
        .order('created_at', ascending: false)
        .limit(3);
    return rows.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  Future<List<Map<String, dynamic>>> eligibleLessons(
      String studentId, DateTime from, DateTime to) async {
    String day(DateTime value) => value.toIso8601String().substring(0, 10);
    final rows = await client
        .from('lessons')
        .select('id,title,lesson_date,duration_minutes,price,status')
        .eq('student_id', studentId)
        .gte('lesson_date', day(from))
        .lte('lesson_date', day(to))
        .inFilter(
            'status', ['PRESENT', 'ABSENT', 'NOTHING']).order('lesson_date');
    return rows.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  Future<String?> create(int studentAppId, DateTime from, DateTime to) async {
    String day(DateTime value) => value.toIso8601String().substring(0, 10);
    return await client.rpc('maestro_create_invoice', params: {
      'p_student_app_id': studentAppId,
      'p_start': day(from),
      'p_end': day(to),
    }) as String?;
  }

  Future<void> setDraft(
      String id, List<String> lessonIds, String instructions) async {
    await client.rpc('maestro_set_invoice_draft', params: {
      'p_invoice': id,
      'p_lesson_ids': lessonIds,
      'p_instructions': instructions,
    });
  }

  Future<void> finalize(String id) async {
    await client.rpc('maestro_finalize_invoice', params: {'p_invoice': id});
  }

  Future<void> voidInvoice(String id, String reason) async {
    await client.rpc('maestro_void_invoice', params: {
      'p_invoice': id,
      'p_reason': reason,
    });
  }

  Future<void> resend(String id) async {
    await client.rpc('maestro_resend_invoice', params: {'p_invoice': id});
  }

  Future<void> remind(String id) async {
    await client
        .rpc('maestro_send_invoice_reminder', params: {'p_invoice': id});
  }

  Future<void> allocate(String invoiceId, String paymentId, int cents) async {
    await client.rpc('maestro_allocate_invoice_payment', params: {
      'p_invoice': invoiceId,
      'p_payment': paymentId,
      'p_cents': cents,
    });
  }

  Future<Uint8List> pdf(String id) async {
    final response = await client.functions.invoke('invoice-pdf',
        method: HttpMethod.get, queryParameters: {'id': id});
    return response.data as Uint8List;
  }
}
