import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maestro_mobile/screens/booking_settings_card.dart';
import 'package:maestro_mobile/screens/student_access_screen.dart';
import 'package:maestro_mobile/services/booking_service.dart';
import 'package:maestro_mobile/services/student_portal_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _StudentAccessFixture extends StudentPortalService {
  _StudentAccessFixture(super.client);
  bool selfBooking = false;
  bool globalEnabled = false;

  @override
  Future<Map<String, dynamic>> loadAccess(int studentAppId) async => {
        'studentEmail': 'student@example.test',
        'access': {
          'user_id': 'student-user',
          'enabled': true,
          'self_booking': selfBooking,
        },
        'invitations': <Map<String, dynamic>>[],
        'pieces': <Map<String, dynamic>>[],
        'bookingSettings': {
          'enabled': globalEnabled,
          'allow_booking': true,
        },
      };

  @override
  Future<void> setAccess(int studentAppId, Map<String, bool> settings) async {
    if (settings['selfBooking'] != null) {
      selfBooking = settings['selfBooking']!;
    }
  }
}

class _TeacherSettingsFixture extends BookingService {
  _TeacherSettingsFixture(super.client);
  Map<String, dynamic> settings = {
    'enabled': false,
    'allow_booking': true,
    'allow_rescheduling': true,
    'allow_cancellation': true,
    'booking_notice_hours': 24,
    'rescheduling_notice_hours': 24,
    'cancellation_notice_hours': 24,
  };
  Map<String, dynamic>? saved;

  @override
  Future<Map<String, dynamic>> teacherSettings() async => settings;

  @override
  Future<void> saveTeacherSettings(Map<String, dynamic> next) async {
    saved = next;
    settings = {...settings, 'enabled': next['enabled']};
  }
}

void main() {
  late SupabaseClient client;
  setUpAll(() {
    client = SupabaseClient('https://example.invalid', 'test-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false));
  });
  tearDownAll(() => client.dispose());

  testWidgets('teacher can grant individual student self-booking',
      (tester) async {
    final service = _StudentAccessFixture(client);
    await tester.pumpWidget(MaterialApp(
      home:
          Scaffold(body: StudentAccessScreen(studentId: 11, service: service)),
    ));
    await tester.pumpAndSettle();
    final switchTile =
        find.widgetWithText(SwitchListTile, 'Student Self-Booking');
    expect(tester.widget<SwitchListTile>(switchTile).value, isFalse);
    expect(find.textContaining('Studio-wide Student Self-Booking is off'),
        findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, -700));
    await tester.pumpAndSettle();
    await tester.tap(switchTile);
    await tester.pumpAndSettle();
    expect(service.selfBooking, isTrue);
    expect(service.globalEnabled, isFalse);
  });

  testWidgets('teacher can enable global booking and keep 24-hour defaults',
      (tester) async {
    final service = _TeacherSettingsFixture(client);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: BookingSettingsCard(service: service)),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Configure'));
    await tester.pumpAndSettle();
    await tester.tap(
        find.widgetWithText(SwitchListTile, 'Enable for permitted students'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(service.saved?['enabled'], isTrue);
    expect(service.saved?['bookingNoticeHours'], 24);
    expect(service.saved?['reschedulingNoticeHours'], 24);
    expect(service.saved?['cancellationNoticeHours'], 24);
  });
}
