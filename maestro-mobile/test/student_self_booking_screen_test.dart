import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maestro_mobile/screens/student_booking_calendar_screen.dart';
import 'package:maestro_mobile/screens/student_lessons_screen.dart';
import 'package:maestro_mobile/services/booking_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _BookingFixture extends BookingService {
  _BookingFixture(super.client);
  final submissions = <String>[];
  final withdrawals = <String>[];

  @override
  Future<List<Map<String, dynamic>>> requests(String teacherId,
          {String? studentId}) async =>
      [
        {
          'id': 'request-1',
          'type': 'booking',
          'status': 'pending',
          'requestedDate': '2030-01-01',
          'requestedMinute': 540,
          'submittedAt': '2026-12-08T12:00:00Z',
          'message': ''
        },
      ];

  @override
  Future<void> submit(String teacherId, String studentId, String type,
      {String? lessonId,
      String? date,
      int? minute,
      String message = ''}) async {
    submissions.add(type);
  }

  @override
  Future<BookingCalendar> calendar(
          String teacherId, String studentId, DateTime start, int days) async =>
      BookingCalendar.fromJson(
          const {'allowBooking': true, 'today': '2030-01-07'});

  @override
  Future<void> withdraw(String requestId) async => withdrawals.add(requestId);
}

void main() {
  late SupabaseClient client;
  setUpAll(() {
    client = SupabaseClient('https://example.invalid', 'test-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false));
  });
  tearDownAll(() => client.dispose());

  testWidgets('permitted student sees lesson actions and request tabs',
      (tester) async {
    final service = _BookingFixture(client);
    final upcoming = DateTime.now().add(const Duration(days: 40));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
      child: StudentLessonsScreen(service: service, onRefresh: () {}, portal: {
        'teacherId': 'teacher-1',
        'studentId': 'student-1',
        'booking': const {
          'enabled': true,
          'allowBooking': true,
          'allowRescheduling': true,
          'allowCancellation': true,
          'bookingNoticeHours': 24,
          'reschedulingNoticeHours': 48,
          'cancellationNoticeHours': 24
        },
        'lessonEligibility': const {
          'lesson-1': {'change': true, 'cancel': true}
        },
        'courses': [
          {
            'id': 'lesson-1',
            'title': 'Piano',
            'date':
                '${upcoming.year}-${upcoming.month.toString().padLeft(2, '0')}-${upcoming.day.toString().padLeft(2, '0')}',
            'hour': '16:00',
            'durationMinutes': 60,
            'status': 'NOTHING'
          }
        ],
      }),
    ))));
    await tester.pumpAndSettle();
    expect(find.text('Book a Lesson'), findsOneWidget);
    expect(find.text('Request Change'), findsOneWidget);
    expect(find.text('Request Cancellation'), findsOneWidget);
    await tester.tap(find.text('Pending Requests'));
    await tester.pumpAndSettle();
    expect(find.textContaining('booking · pending'), findsOneWidget);
    await tester.tap(find.text('Withdraw'));
    await tester.pumpAndSettle();
    expect(service.withdrawals, ['request-1']);
    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    expect(find.text('No request history.'), findsOneWidget);
  });

  testWidgets('book button remains visible without lessons or permission',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: StudentLessonsScreen(
                service: _BookingFixture(client),
                onRefresh: () {},
                portal: const {
          'teacherId': 'teacher-1',
          'studentId': 'student-1',
          'booking': {'enabled': false},
          'courses': [],
        }))));
    await tester.pumpAndSettle();
    expect(find.text('Book a Lesson'), findsOneWidget);
    expect(find.text('No upcoming lessons.'), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Book a Lesson'))
            .onPressed,
        isNull);
    expect(find.textContaining('Self-booking is off for this account'),
        findsOneWidget);
  });

  testWidgets('permitted student with no lessons can open booking calendar',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: StudentLessonsScreen(
                service: _BookingFixture(client),
                onRefresh: () {},
                portal: const {
          'teacherId': 'teacher-1',
          'studentId': 'student-1',
          'booking': {
            'enabled': true,
            'allowBooking': true,
            'bookingNoticeHours': 24
          },
          'courses': [],
        }))));
    await tester.pumpAndSettle();
    expect(find.text('No upcoming lessons.'), findsOneWidget);
    final button = find.widgetWithText(FilledButton, 'Book a Lesson');
    expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.byType(StudentBookingCalendarScreen), findsOneWidget);
    expect(find.byType(DatePickerDialog), findsNothing);
  });
}
