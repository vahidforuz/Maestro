import 'package:flutter/material.dart' show DateUtils;
import 'package:supabase_flutter/supabase_flutter.dart';

class BookingService {
  const BookingService(this.client);
  final SupabaseClient client;

  Future<String> currentTeacherId() async {
    final row = await client
        .from('teachers')
        .select('id')
        .eq('user_id', client.auth.currentUser!.id)
        .single();
    return row['id'] as String;
  }

  Future<Map<String, dynamic>> teacherSettings() async =>
      Map<String, dynamic>.from(
          await client.rpc('maestro_teacher_booking_settings') as Map);

  Future<void> saveTeacherSettings(Map<String, dynamic> settings) async =>
      client.rpc('maestro_set_teacher_booking_settings',
          params: {'p_settings': settings});

  Future<List<Map<String, dynamic>>> requests(String teacherId,
      {String? studentId}) async {
    final result = await client.rpc('maestro_booking_requests', params: {
      'p_teacher': teacherId,
      'p_student': studentId,
    });
    return (result as List)
        .map((item) => Map<String, dynamic>.from(item as Map))
        .toList();
  }

  Future<List<Map<String, dynamic>>> slots(
      String teacherId, String studentId, DateTime week,
      {String? lessonId}) async {
    final monday = week.subtract(Duration(days: week.weekday - 1));
    final date =
        '${monday.year.toString().padLeft(4, '0')}-${monday.month.toString().padLeft(2, '0')}-${monday.day.toString().padLeft(2, '0')}';
    final result = Map<String, dynamic>.from(
        await client.rpc('maestro_booking_slots', params: {
      'p_teacher': teacherId,
      'p_student': studentId,
      'p_week_start': date,
      'p_lesson': lessonId,
    }) as Map);
    return (result['slots'] as List)
        .map((item) => Map<String, dynamic>.from(item as Map))
        .toList();
  }

  Future<void> submit(String teacherId, String studentId, String type,
      {String? lessonId,
      String? date,
      int? minute,
      String message = ''}) async {
    await client.rpc('maestro_submit_booking_request', params: {
      'p_teacher': teacherId,
      'p_student': studentId,
      'p_type': type,
      'p_lesson': lessonId,
      'p_day': date,
      'p_minute': minute,
      'p_message': message,
    });
  }

  /// Approves or declines a request. Uses the resolve RPC, which revalidates
  /// the slot, records an optional decline reason and, for requests sent from
  /// the booking calendar, posts the decision in the student's conversation.
  /// Returns the resulting status (approved, rejected or impossible).
  Future<String> decide(String requestId, bool approve,
      {String? reason}) async {
    final result = await client.rpc('maestro_resolve_booking_request', params: {
      'p_request': requestId,
      'p_approve': approve,
      'p_reason': reason,
    });
    return '${(result as Map)['status']}';
  }

  /// Anonymized teacher schedule for the signed-in student: only time ranges
  /// and states, computed on the server.
  Future<BookingCalendar> calendar(
      String teacherId, String studentId, DateTime start, int days) async {
    final result =
        await client.rpc('maestro_student_booking_calendar', params: {
      'p_teacher': teacherId,
      'p_student': studentId,
      'p_start': bookingDateKey(start),
      'p_days': days,
    });
    return BookingCalendar.fromJson(Map<String, dynamic>.from(result as Map));
  }

  /// Sends a booking request and its conversation message. Reusing the same
  /// [clientKey] for retries returns the original request instead of a copy.
  Future<BookingRequestResult> requestBooking(
      String teacherId,
      String studentId,
      BookingSlot slot,
      String message,
      String clientKey) async {
    final result = await client.rpc('maestro_request_lesson_booking', params: {
      'p_teacher': teacherId,
      'p_student': studentId,
      'p_day': bookingDateKey(slot.date),
      'p_minute': slot.startMinute,
      'p_message': message,
      'p_client_key': clientKey,
    });
    final map = Map<String, dynamic>.from(result as Map);
    return BookingRequestResult(
        '${map['requestId']}', '${map['status']}', map['duplicate'] == true);
  }

  Future<void> withdraw(String requestId) async =>
      client.rpc('maestro_withdraw_booking_request',
          params: {'p_request': requestId});

  Future<void> markDecisionsSeen(String teacherId, String studentId) async =>
      client.rpc('maestro_mark_booking_decisions_seen', params: {
        'p_teacher': teacherId,
        'p_student': studentId,
      });
}

String bookingDateKey(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

DateTime bookingDay(Object? value) {
  final parsed = DateTime.parse('$value');
  return DateTime(parsed.year, parsed.month, parsed.day);
}

/// State of a time range in the student booking calendar.
enum BookingCellState {
  available('Available'),
  busy('Busy'),
  unavailable('Unavailable'),
  pending('Your pending request'),
  confirmed('Your lesson');

  const BookingCellState(this.label);
  final String label;

  static BookingCellState parse(Object? value) => switch (value) {
        'available' => available,
        'busy' => busy,
        'pending' => pending,
        'confirmed' => confirmed,
        _ => unavailable,
      };
}

class BookingBlock {
  const BookingBlock(this.date, this.start, this.end, this.state);
  final DateTime date;
  final int start;
  final int end;
  final BookingCellState state;
}

class BookingSlot {
  const BookingSlot(this.date, this.startMinute, this.endMinute);
  final DateTime date;
  final int startMinute;
  final int endMinute;
  int get durationMinutes => endMinute - startMinute;
}

class BookingCalendar {
  const BookingCalendar(
      {required this.teacherName,
      required this.timezone,
      required this.today,
      required this.durationMinutes,
      required this.bookingNoticeHours,
      required this.allowBooking,
      required this.blocks,
      required this.slots,
      this.instrument,
      this.price,
      this.currency});

  factory BookingCalendar.fromJson(Map<String, dynamic> json) =>
      BookingCalendar(
        teacherName: '${json['teacherName'] ?? 'Your teacher'}',
        instrument: (json['instrument'] as String?)?.trim().isEmpty ?? true
            ? null
            : json['instrument'] as String,
        timezone: '${json['timezone'] ?? ''}',
        today:
            json['today'] == null ? DateTime.now() : bookingDay(json['today']),
        durationMinutes: (json['durationMinutes'] as num?)?.toInt() ?? 60,
        price: json['price'] as num?,
        currency: json['currency'] as String?,
        bookingNoticeHours: (json['bookingNoticeHours'] as num?)?.toInt() ?? 24,
        allowBooking: json['allowBooking'] == true,
        blocks: [
          for (final raw in json['blocks'] as List? ?? const [])
            BookingBlock(
                bookingDay((raw as Map)['date']),
                (raw['start'] as num).toInt(),
                (raw['end'] as num).toInt(),
                BookingCellState.parse(raw['state'])),
        ],
        slots: [
          for (final raw in json['slots'] as List? ?? const [])
            BookingSlot(
                bookingDay((raw as Map)['date']),
                (raw['startMinute'] as num).toInt(),
                (raw['endMinute'] as num).toInt()),
        ],
      );

  final String teacherName;
  final String? instrument;
  final String timezone;
  final DateTime today;
  final int durationMinutes;
  final num? price;
  final String? currency;
  final int bookingNoticeHours;
  final bool allowBooking;
  final List<BookingBlock> blocks;
  final List<BookingSlot> slots;

  List<BookingBlock> blocksOn(DateTime day) =>
      blocks.where((b) => DateUtils.isSameDay(b.date, day)).toList();

  List<BookingSlot> slotsOn(DateTime day) =>
      slots.where((s) => DateUtils.isSameDay(s.date, day)).toList();

  /// The bookable slot for a tap at [minute]: one starting there, otherwise
  /// the latest one that covers it. Null for anything not bookable.
  BookingSlot? slotAt(DateTime day, int minute) {
    final options = slotsOn(day);
    for (final slot in options) {
      if (slot.startMinute == minute) return slot;
    }
    BookingSlot? best;
    for (final slot in options) {
      if (slot.startMinute <= minute && slot.endMinute > minute) best = slot;
    }
    return best;
  }

  /// Hours to display: the teacher's open schedule plus own lessons and
  /// requests in the loaded range, at least 08:00–20:00 when nothing is open.
  (int, int) visibleMinutes() {
    final shown =
        blocks.where((b) => b.state != BookingCellState.unavailable).toList();
    if (shown.isEmpty) return (8 * 60, 20 * 60);
    var start = shown.map((b) => b.start).reduce((a, b) => a < b ? a : b);
    var end = shown.map((b) => b.end).reduce((a, b) => a > b ? a : b);
    start = (start ~/ 60) * 60;
    end = ((end + 59) ~/ 60) * 60;
    if (end - start < 4 * 60) end = (start + 4 * 60).clamp(0, 24 * 60);
    return (start, end);
  }
}

class BookingRequestResult {
  const BookingRequestResult(this.requestId, this.status, this.duplicate);
  final String requestId;
  final String status;
  final bool duplicate;
}
