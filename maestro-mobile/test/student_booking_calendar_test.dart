import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maestro_mobile/screens/booking_requests_screen.dart';
import 'package:maestro_mobile/screens/student_booking_calendar_screen.dart';
import 'package:maestro_mobile/services/booking_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// 2030-01-07 is a Monday. Teacher schedule on that day (teacher wall time):
/// 15:00–16:00 available (one 60-minute slot), 16:00–17:00 busy,
/// 17:00–18:00 the student's pending request, 18:00–19:00 own lesson.
Map<String, dynamic> calendarJson({List<Map<String, dynamic>>? slots}) => {
      'teacherName': 'Clara Moreau',
      'instrument': 'Piano',
      'timezone': 'America/Toronto',
      'today': '2030-01-07',
      'durationMinutes': 60,
      'price': 40,
      'currency': 'CAD',
      'bookingNoticeHours': 24,
      'allowBooking': true,
      'blocks': [
        {'date': '2030-01-07', 'start': 0, 'end': 900, 'state': 'unavailable'},
        {'date': '2030-01-07', 'start': 900, 'end': 960, 'state': 'available'},
        {'date': '2030-01-07', 'start': 960, 'end': 1020, 'state': 'busy'},
        {'date': '2030-01-07', 'start': 1020, 'end': 1080, 'state': 'pending'},
        {
          'date': '2030-01-07',
          'start': 1080,
          'end': 1140,
          'state': 'confirmed'
        },
        {
          'date': '2030-01-07',
          'start': 1140,
          'end': 1440,
          'state': 'unavailable'
        },
      ],
      'slots': slots ??
          [
            {'date': '2030-01-07', 'startMinute': 900, 'endMinute': 960},
          ],
    };

class _FakeBooking extends BookingService {
  _FakeBooking(super.client, {this.failWith});
  final Object? failWith;
  final calendarCalls = <(String, int)>[];
  final requestKeys = <String>[];
  final requestMessages = <String>[];
  final decisions = <(String, bool, String?)>[];
  Completer<void>? gate;

  @override
  Future<BookingCalendar> calendar(
      String teacherId, String studentId, DateTime start, int days) async {
    calendarCalls.add((bookingDateKey(start), days));
    return BookingCalendar.fromJson(calendarJson());
  }

  @override
  Future<BookingRequestResult> requestBooking(
      String teacherId,
      String studentId,
      BookingSlot slot,
      String message,
      String clientKey) async {
    requestKeys.add(clientKey);
    requestMessages.add(message);
    await gate?.future;
    if (failWith != null) throw failWith!;
    return const BookingRequestResult('request-1', 'pending', false);
  }

  @override
  Future<String> decide(String requestId, bool approve,
      {String? reason}) async {
    decisions.add((requestId, approve, reason));
    return approve ? 'approved' : 'rejected';
  }
}

/// Widget test with the semantics tree enabled (labels are part of the UI).
void calendarTest(String name, Future<void> Function(WidgetTester) body) =>
    testWidgets(name, (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await body(tester);
      } finally {
        semantics.dispose();
      }
    });

void main() {
  late SupabaseClient client;
  setUpAll(() {
    client = SupabaseClient('https://example.invalid', 'test-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false));
  });
  tearDownAll(() => client.dispose());

  Future<void> pumpCalendar(WidgetTester tester, BookingService service) async {
    tester.view.physicalSize = const Size(1400, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        home: StudentBookingCalendarScreen(
            service: service,
            teacherId: 'teacher-1',
            studentId: 'student-1',
            initialDate: DateTime(2030, 1, 9))));
    await tester.pumpAndSettle();
  }

  group('BookingCalendar model', () {
    final calendar = BookingCalendar.fromJson(calendarJson(slots: [
      {'date': '2030-01-07', 'startMinute': 900, 'endMinute': 960},
      {'date': '2030-01-07', 'startMinute': 915, 'endMinute': 975},
    ]));

    test('parses only anonymized states', () {
      expect(calendar.blocks.map((b) => b.state).toSet(), {
        BookingCellState.unavailable,
        BookingCellState.available,
        BookingCellState.busy,
        BookingCellState.pending,
        BookingCellState.confirmed,
      });
      expect(BookingCellState.parse('something-new'),
          BookingCellState.unavailable);
    });

    test('a tap selects the slot starting there, else the latest covering one',
        () {
      final day = DateTime(2030, 1, 7);
      expect(calendar.slotAt(day, 900)!.startMinute, 900);
      expect(calendar.slotAt(day, 915)!.startMinute, 915);
      expect(calendar.slotAt(day, 945)!.startMinute, 915);
      expect(calendar.slotAt(day, 960)!.startMinute, 915);
      expect(calendar.slotAt(day, 1000), isNull);
      expect(calendar.slotAt(DateTime(2030, 1, 8), 900), isNull);
    });

    test('shows the open schedule and own lessons in whole hours', () {
      expect(calendar.visibleMinutes(), (900, 1140));
    });
  });

  calendarTest('week view shows legend, states and timezone', (tester) async {
    final service = _FakeBooking(client);
    await pumpCalendar(tester, service);
    expect(service.calendarCalls.single, ('2030-01-07', 7));
    expect(find.text('Clara Moreau'), findsOneWidget);
    expect(find.textContaining('America/Toronto'), findsOneWidget);
    for (final label in [
      'Available',
      'Busy',
      'Unavailable',
      'Your pending request',
      'Your lesson'
    ]) {
      expect(find.text(label), findsWidgets, reason: label);
    }
    expect(find.bySemanticsLabel(RegExp(r'^Busy, .*16:00 to 17:00')),
        findsOneWidget);
    // Today's period cannot move into the past.
    expect(
        tester
            .widget<IconButton>(
                find.widgetWithIcon(IconButton, Icons.chevron_left))
            .onPressed,
        isNull);
  });

  calendarTest('busy and own blocks are not selectable', (tester) async {
    final service = _FakeBooking(client);
    await pumpCalendar(tester, service);
    await tester.tap(find.bySemanticsLabel(RegExp(r'^Busy, ')));
    await tester.tap(find.bySemanticsLabel(RegExp(r'^Your pending request, ')));
    await tester.pumpAndSettle();
    expect(find.byType(BookingRequestDialog), findsNothing);
  });

  calendarTest('selecting a slot sends one request with the message',
      (tester) async {
    final service = _FakeBooking(client)..gate = Completer<void>();
    await pumpCalendar(tester, service);
    await tester.tap(find.byKey(const ValueKey('booking-slot-15:30')));
    await tester.pumpAndSettle();
    final dialog = find.byType(BookingRequestDialog);
    expect(dialog, findsOneWidget);
    for (final text in [
      'Clara Moreau',
      'Monday, January 7, 2030',
      '15:00',
      '16:00',
      '60 minutes',
      'Piano',
    ]) {
      expect(find.descendant(of: dialog, matching: find.text(text)),
          findsOneWidget,
          reason: text);
    }
    await tester.enterText(
        find.byKey(const Key('booking-message')), 'An extra lesson please');
    await tester.tap(find.text('Send Booking Request'));
    await tester.pump();
    // Further clicks while sending do nothing.
    expect(find.text('Send Booking Request'), findsNothing);
    await tester.tap(find.byType(FilledButton).last, warnIfMissed: false);
    service.gate!.complete();
    await tester.pumpAndSettle();
    expect(service.requestKeys, hasLength(1));
    expect(service.requestMessages.single, 'An extra lesson please');
    expect(find.byType(BookingRequestDialog), findsNothing);
    expect(find.textContaining('Pending teacher approval'), findsOneWidget);
    expect(service.calendarCalls, hasLength(2), reason: 'refreshed');
  });

  calendarTest('a taken slot explains and prevents resending', (tester) async {
    final service = _FakeBooking(client,
        failWith: const PostgrestException(
            message: 'Slot is unavailable or inside the booking deadline',
            code: '23P01'));
    await pumpCalendar(tester, service);
    await tester.tap(find.byKey(const ValueKey('booking-slot-15:00')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send Booking Request'));
    await tester.pumpAndSettle();
    expect(find.textContaining('no longer available'), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Send Booking Request'))
            .onPressed,
        isNull);
    await tester.tap(find.text('Choose another time'));
    await tester.pumpAndSettle();
    expect(service.calendarCalls, hasLength(2), reason: 'refreshed');
  });

  calendarTest('month view opens a day', (tester) async {
    final service = _FakeBooking(client);
    await pumpCalendar(tester, service);
    await tester.tap(find.text('Month'));
    await tester.pumpAndSettle();
    expect(service.calendarCalls.last, ('2029-12-31', 42));
    expect(find.text('1 open'), findsOneWidget);
    await tester
        .tap(find.bySemanticsLabel(RegExp(r'^Monday, January 7, 2030')));
    await tester.pumpAndSettle();
    expect(service.calendarCalls.last, ('2030-01-07', 1));
    expect(find.text('Monday, January 7, 2030'), findsOneWidget);
  });

  testWidgets('teacher rejection passes the optional reason', (tester) async {
    final service = _FakeBooking(client);
    String? status;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () async => status = await decideBookingRequest(
                        context, service, 'request-1', false),
                    child: const Text('reject'))))));
    await tester.tap(find.text('reject'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const Key('decline-reason')), 'Recital that day');
    await tester.tap(find.widgetWithText(FilledButton, 'Reject'));
    await tester.pumpAndSettle();
    expect(service.decisions.single, ('request-1', false, 'Recital that day'));
    expect(status, 'rejected');
    expect(find.text('Request rejected.'), findsOneWidget);
  });
}
