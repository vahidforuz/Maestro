import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maestro_mobile/screens/student_portal_screen.dart';
import 'package:maestro_mobile/services/student_portal_service.dart';
import 'package:maestro_mobile/services/booking_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _PortalFixture extends StudentPortalService {
  _PortalFixture(super.client);

  @override
  Future<List<Map<String, dynamic>>> loadPortals() async => [
        {
          'teacherId': 'teacher-1',
          'studentId': 'student-1',
          'teacherName': 'Ada',
          'studentName': 'Aria',
          'permissions': {
            'viewCourses': true,
            'viewNotes': true,
            'viewReviews': true,
            'viewPieces': true,
            'viewPayments': false,
            'viewBalance': false,
          },
          'booking': {'enabled': false},
          'courses': [
            {
              'id': 'lesson-1',
              'title': 'Piano lesson',
              'date': '2026-11-01',
              'hour': '16:00',
              'durationMinutes': 60,
              'status': 'NOTHING',
            }
          ],
          'notes': [
            {
              'id': 'shared-note',
              'courseId': 'lesson-1',
              'piece': 'C major',
              'comment': 'Practice slowly',
              'createdDate': '2026-10-24',
              'reviewDate': null,
            },
            {
              'id': 'private-review',
              'courseId': 'lesson-1',
              'piece': null,
              'comment': null,
              'createdDate': '2026-10-24',
              'reviewDate': '2026-11-01',
            },
          ],
          'pieces': [],
          'payments': [],
          'balance': null,
        }
      ];
}

class _BookingFixture extends BookingService {
  _BookingFixture(super.client);
  @override
  Future<List<Map<String, dynamic>>> requests(String teacherId,
          {String? studentId}) async =>
      [];
}

class _PaymentPortalFixture extends _PortalFixture {
  _PaymentPortalFixture(super.client);

  @override
  Future<List<Map<String, dynamic>>> loadPortals() async {
    final portals = await super.loadPortals();
    portals.first['permissions'] = {
      ...(portals.first['permissions'] as Map<String, dynamic>),
      'viewPayments': true,
    };
    return portals;
  }
}

class _EmptyLessonsPortalFixture extends _PortalFixture {
  _EmptyLessonsPortalFixture(super.client);

  @override
  Future<List<Map<String, dynamic>>> loadPortals() async {
    final portals = await super.loadPortals();
    portals.first['courses'] = <Map<String, dynamic>>[];
    portals.first['booking'] = {
      'enabled': true,
      'allowBooking': true,
      'bookingNoticeHours': 24,
    };
    return portals;
  }
}

class _ChangingBookingPortalFixture extends _EmptyLessonsPortalFixture {
  _ChangingBookingPortalFixture(super.client);

  bool enabled = false;

  @override
  Future<List<Map<String, dynamic>>> loadPortals() async {
    final portals = await super.loadPortals();
    portals.first['booking'] = {
      'enabled': enabled,
      'allowBooking': true,
      'bookingNoticeHours': 24,
    };
    return portals;
  }
}

void main() {
  late SupabaseClient client;
  setUpAll(() {
    client = SupabaseClient('https://example.invalid', 'test-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false));
  });
  tearDownAll(() => client.dispose());

  testWidgets('My Lessons updates booking access while the page stays open',
      (tester) async {
    final service = _ChangingBookingPortalFixture(client);
    await tester.pumpWidget(MaterialApp(
        home: StudentPortalScreen(
      client: client,
      service: service,
      bookingService: _BookingFixture(client),
      onSignOut: () {},
      onSwitchTeacher: () {},
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('My Lessons').last);
    await tester.pumpAndSettle();

    final button = find.widgetWithText(FilledButton, 'Book a Lesson');
    expect(find.text('No upcoming lessons.'), findsOneWidget);
    expect(tester.widget<FilledButton>(button).onPressed, isNull);

    service.enabled = true;
    await tester.pump(const Duration(seconds: 15));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(button).onPressed, isNotNull);

    service.enabled = false;
    await tester.pump(const Duration(seconds: 15));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(button).onPressed, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('My Lessons opens booking with no scheduled lessons',
      (tester) async {
    tester.view.physicalSize = const Size(420, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
        home: StudentPortalScreen(
      client: client,
      service: _EmptyLessonsPortalFixture(client),
      bookingService: _BookingFixture(client),
      onSignOut: () {},
      onSwitchTeacher: () {},
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('My Lessons').last);
    await tester.pumpAndSettle();
    expect(find.text('No upcoming lessons.'), findsOneWidget);
    final button = find.widgetWithText(FilledButton, 'Book a Lesson');
    expect(button, findsOneWidget);
    expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('mobile student navigation shows only shared note content',
      (tester) async {
    tester.view.physicalSize = const Size(420, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: StudentPortalScreen(
        client: client,
        service: _PortalFixture(client),
        bookingService: _BookingFixture(client),
        onSignOut: () {},
        onSwitchTeacher: () {},
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Welcome, Aria'), findsOneWidget);
    expect(find.text('Quick actions'), findsOneWidget);
    expect(find.text('Practice Videos'), findsOneWidget);
    expect(find.byKey(const ValueKey('shortcut-Payments')), findsNothing);
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('shortcut-Pieces / Projects')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('shortcut-Payments')), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('My Lessons').last);
    await tester.pumpAndSettle();
    expect(find.text('Book a Lesson'), findsOneWidget);
    expect(find.text('No upcoming lessons.'), findsOneWidget);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Lesson Notes'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Practice slowly'), findsOneWidget);
    expect(find.textContaining('private-review'), findsNothing);

    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'Payments'), findsNothing);
    expect(find.widgetWithText(ListTile, 'Lesson Notes'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('authorized student payment shortcut opens existing page',
      (tester) async {
    tester.view.physicalSize = const Size(420, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      home: StudentPortalScreen(
        client: client,
        service: _PaymentPortalFixture(client),
        bookingService: _BookingFixture(client),
        onSignOut: () {},
        onSwitchTeacher: () {},
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('shortcut-Payments')));
    await tester.pumpAndSettle();
    expect(find.text('Payments'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
