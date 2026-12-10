import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:maestro_mobile/models/calendar_availability.dart';
import 'package:maestro_mobile/models/student.dart';
import 'package:maestro_mobile/models/teacher.dart';
import 'package:maestro_mobile/models/time_block.dart';
import 'package:maestro_mobile/screens/calendar_screen.dart';
import 'package:maestro_mobile/services/calendar_availability_data_source.dart';
import 'package:maestro_mobile/services/lesson_reschedule_data_source.dart';
import 'package:maestro_mobile/services/maestro_data_source.dart';

class _CalendarSource
    implements
        MaestroDataSource,
        CalendarAvailabilityDataSource,
        LessonRescheduleDataSource {
  _CalendarSource(this.date, {this.duration = 60, this.series = false});

  DateTime date;
  int duration;
  bool series;
  bool fail = false;
  final calls = <(int, DateTime, bool)>[];

  @override
  Future<List<Student>> fetchStudents() async {
    final course = <String, dynamic>{
      'id': 8001,
      'title': 'Piano',
      'date': DateFormat('yyyy-MM-dd').format(date),
      'hour': DateFormat.Hm().format(date),
      'durationMinutes': duration,
      'seriesId': series ? 'series-1' : null,
      'price': 20,
      'status': 'NOTHING',
    };
    return [
      Student.fromJson({
        'id': 11,
        'name': 'Ada Student',
        'teacherId': 1,
        'courses': [course],
        'projects': [
          {
            'id': 101,
            'name': 'Piano',
            'paidCourseCount': 0,
            'courses': [course],
            'pieces': <String>[],
          }
        ],
      })
    ];
  }

  @override
  Future<List<AvailabilityPeriod>> fetchAvailability(
          DateTime weekStart, DateTime weekEnd) async =>
      [
        for (var weekday = 1; weekday <= 7; weekday++)
          AvailabilityPeriod(
              id: '$weekday',
              weekday: weekday,
              startMinute: 480,
              endMinute: 1260,
              available: true,
              effectiveFrom: DateTime(2026)),
      ];

  @override
  Future<List<TimeBlock>> fetchTimeBlocks(
          DateTime from, DateTime through) async =>
      [];

  @override
  Future<int> rescheduleLesson(
      {required int lessonId,
      required DateTime newStart,
      required bool futureOccurrences}) async {
    calls.add((lessonId, newStart, futureOccurrences));
    if (fail) throw StateError('Database rejected the move');
    date = newStart;
    return futureOccurrences ? 2 : 1;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

DateTime _nextMonday() {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day + 8 - now.weekday, 10);
}

Future<void> _showWeek(WidgetTester tester, _CalendarSource source,
    {Size size = const Size(1280, 900),
    TargetPlatform platform = TargetPlatform.linux}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MaterialApp(
      theme: ThemeData(platform: platform),
      home: Scaffold(
          body: CalendarScreen(
        api: source,
        teacher: const Teacher(id: 1, name: 'Teacher'),
        onOpenStudent: (_) {},
        onOpenLesson: (_, __) {},
      ))));
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('Next'));
  await tester.pumpAndSettle();
  expect(find.byKey(const ValueKey('calendar-lesson-8001')), findsOneWidget);
}

Future<void> _drag(WidgetTester tester, Offset delta) async {
  final card = find.byKey(const ValueKey('calendar-lesson-8001'));
  final start = tester.getCenter(card);
  final gesture =
      await tester.startGesture(start, kind: PointerDeviceKind.mouse);
  await gesture.moveBy(delta);
  await tester.pump();
  expect(find.byKey(const ValueKey('lesson-drop-preview')), findsOneWidget);
  await gesture.up();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('cancelled same-day drag leaves the source untouched',
      (tester) async {
    final source = _CalendarSource(_nextMonday());
    await _showWeek(tester, source);
    await _drag(tester, const Offset(0, 78));
    expect(find.text('Move lesson?'), findsOneWidget);
    expect(find.textContaining('Duration: 60 minutes'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(source.calls, isEmpty);
    expect(source.date.hour, 10);
    expect(find.byKey(const ValueKey('calendar-lesson-8001')), findsOneWidget);
  });

  testWidgets('cross-day drop confirms and preserves duration', (tester) async {
    final source = _CalendarSource(_nextMonday(), duration: 45);
    await _showWeek(tester, source);
    await _drag(tester, const Offset(126, 78));
    expect(find.textContaining('Ada Student'), findsWidgets);
    expect(find.textContaining('Duration: 45 minutes'), findsOneWidget);
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(source.calls, hasLength(1));
    expect(source.calls.single.$1, 8001);
    expect(source.calls.single.$2.weekday, DateTime.tuesday);
    expect(source.calls.single.$2.isAfter(_nextMonday()), isTrue);
    expect(source.calls.single.$2.minute % 15, 0);
    expect(source.calls.single.$3, isFalse);
    expect(source.duration, 45);
  });

  testWidgets('database failure leaves the original lesson visible',
      (tester) async {
    final source = _CalendarSource(_nextMonday())..fail = true;
    await _showWeek(tester, source);
    await _drag(tester, const Offset(0, 78));
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(source.calls, hasLength(1));
    expect(source.date.hour, 10);
    expect(find.textContaining('Could not move lesson'), findsOneWidget);
  });

  testWidgets('recurring move defaults to only this lesson', (tester) async {
    final source = _CalendarSource(_nextMonday(), series: true);
    await _showWeek(tester, source);
    await _drag(tester, const Offset(0, 78));
    expect(find.text('Only this lesson'), findsOneWidget);
    expect(find.text('This and future'), findsOneWidget);
    await tester.tap(find.text('This and future'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(source.calls.single.$3, isTrue);
  });

  testWidgets('short event card fits a mobile viewport', (tester) async {
    final source = _CalendarSource(_nextMonday(), duration: 15);
    await _showWeek(tester, source,
        size: const Size(390, 800), platform: TargetPlatform.android);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('calendar-lesson-8001')), findsOneWidget);
  });

  testWidgets('touch requires a long press before lesson drag', (tester) async {
    final source = _CalendarSource(_nextMonday());
    await _showWeek(tester, source,
        size: const Size(390, 800), platform: TargetPlatform.android);
    final card = find.byKey(const ValueKey('calendar-lesson-8001'));
    final gesture = await tester.startGesture(tester.getCenter(card),
        kind: PointerDeviceKind.touch);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const ValueKey('lesson-drag-feedback')), findsOneWidget);
    await gesture.moveBy(const Offset(0, 20));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 1));
    await tester.pump();
    expect(find.byKey(const ValueKey('lesson-drop-preview')), findsOneWidget);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('Move lesson?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(source.calls, isEmpty);
  });
}
