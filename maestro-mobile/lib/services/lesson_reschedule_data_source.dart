/// Calendar-only write path. PostgreSQL validates and commits the complete move.
abstract interface class LessonRescheduleDataSource {
  Future<int> rescheduleLesson({
    required int lessonId,
    required DateTime newStart,
    required bool futureOccurrences,
  });
}
