import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/student_portal_service.dart';
import 'student_access_screen.dart';
import 'parent_management_screen.dart';
import 'students_screen.dart';

import '../models/course_note.dart';
import '../models/course_filter.dart';
import '../models/payment.dart';
import '../models/student.dart';
import '../models/student_course.dart';
import '../models/student_project.dart';
import '../services/maestro_data_source.dart';
import '../services/invoice_service.dart';
import 'invoice_panel.dart';
import '../theme/maestro_theme.dart';
import '../widgets/maestro_card.dart';
import '../widgets/status_badge.dart';

class StudentProfileScreen extends StatefulWidget {
  const StudentProfileScreen({
    super.key,
    required this.api,
    required this.studentId,
    required this.onBack,
    this.initialCourseId,
  });

  final MaestroDataSource api;
  final int studentId;
  final VoidCallback onBack;
  final int? initialCourseId;

  @override
  State<StudentProfileScreen> createState() => _StudentProfileScreenState();
}

class _StudentProfileScreenState extends State<StudentProfileScreen> {
  late Future<_ProfileData> _future;
  int _selectedTab = 0;
  final Set<int> _openCourses = {};
  final Set<int> _creatingCourseProjectIds = {};
  final Map<int, int> _selectedCourseIdsByProject = {};
  CourseFilter? _courseFilter;
  DateTime _courseMonth = DateTime(DateTime.now().year, DateTime.now().month);
  _ProfileData? _profileData;

  static const _tabs = [
    'Courses',
    'Pieces',
    'Payment',
    'Student Access',
    'Parents / Guardians'
  ];

  @override
  void initState() {
    super.initState();
    if (widget.initialCourseId != null) {
      _openCourses.add(widget.initialCourseId!);
    }
    _future = _load();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: FutureBuilder<_ProfileData>(
          future: _future,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError) {
              return _ErrorState(
                message: _friendlyError(snapshot.error),
                onRetry: _refresh,
              );
            }
            final data = snapshot.data;
            if (data == null) {
              return const Center(child: Text('Student profile not found.'));
            }
            return _content(data);
          },
        ),
      ),
    );
  }

  Widget _content(_ProfileData data) {
    _profileData = data;
    final student = data.student;
    final today = DateTime.now();
    final courseFilter = _courseFilter ??
        (widget.initialCourseId != null
            ? CourseFilter.all
            : defaultCourseFilter(student, today));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Header(
          student: student,
          onBack: widget.onBack,
          onEditInstrument: () => _editInstrument(student),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (var index = 0; index < _tabs.length; index++)
              ChoiceChip(
                label: Text(_tabs[index]),
                selected: _selectedTab == index,
                onSelected: (_) => setState(() => _selectedTab = index),
              ),
          ],
        ),
        const SizedBox(height: 14),
        Expanded(
          child: IndexedStack(
            index: _selectedTab,
            children: [
              _CoursesSection(
                student: student,
                payments: data.payments,
                filter: courseFilter,
                month: _courseMonth,
                today: today,
                onFilterChanged: (value) =>
                    setState(() => _courseFilter = value),
                onMonthChanged: (value) => setState(() => _courseMonth = value),
                openCourses: _openCourses,
                creatingCourseProjectIds: _creatingCourseProjectIds,
                selectedCourseIdsByProject: _selectedCourseIdsByProject,
                onAddCourse: _addCourse,
                onSelectCourse: _selectCourse,
                onEditSelectedCourse: _editSelectedCourse,
                onDeleteSelectedCourse: _deleteSelectedCourse,
                onEditCourse: _editCourse,
                onDeleteCourse: _deleteCourse,
                onDeleteProject: _deleteProject,
                onAddPiece: _addPiece,
                onEditPiece: _editPiece,
                onDeletePiece: _deletePiece,
                onSaveNote: _saveNote,
                onDeleteNote: _deleteNote,
                onApplyFutureNotes: _applyFutureNotes,
                onMarkReviewReviewed: _markReviewReviewed,
                onKeepReview: _keepReview,
              ),
              _ProjectsSection(
                student: student,
                onAddProject: _addProject,
                onEditProject: _editProject,
                onDeleteProject: _deleteProject,
                onAddPiece: _addPiece,
                onEditPiece: _editPiece,
                onDeletePiece: _deletePiece,
              ),
              _PaymentsSection(
                student: student,
                payments: data.payments,
                errorMessage: data.paymentsError == null
                    ? null
                    : _friendlyError(data.paymentsError),
                onAddPayment: _addPayment,
              ),
              _selectedTab == 3
                  ? StudentAccessScreen(studentId: student.id)
                  : const SizedBox.shrink(),
              _selectedTab == 4
                  ? ParentManagementScreen(studentId: student.id)
                  : const SizedBox.shrink(),
            ],
          ),
        ),
      ],
    );
  }

  Future<_ProfileData> _load() async {
    debugPrint('Opening student: ${widget.studentId}');
    final student = await widget.api.fetchStudent(widget.studentId);
    List<Payment> payments = const [];
    Object? paymentsError;
    try {
      payments = await widget.api.fetchStudentPayments(widget.studentId);
    } catch (error) {
      paymentsError = error;
    }
    return _ProfileData(
      student: student,
      payments: payments,
      paymentsError: paymentsError,
    );
  }

  void _refresh() {
    setState(() {
      _profileData = null;
      _future = _load();
    });
  }

  Future<void> _editInstrument(Student student) async {
    final value = await showDialog<String>(
      context: context,
      builder: (context) => _InstrumentDialog(instrument: student.instrument),
    );
    if (value == null || value == student.instrument) return;
    await _run(() async {
      await widget.api.updateStudentInstrument(student.id, value);
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
      if (mounted) _refresh();
    } catch (error) {
      debugPrint('Student profile update failed: $error');
      if (mounted) _showMessage(_friendlyError(error));
    }
  }

  Future<void> _addProject(Student student) async {
    final name = await _textDialog('Add Project', 'Project name',
        initialValue: 'Project ${student.projects.length + 1}');
    if (name == null || name.trim().isEmpty) return;
    await _run(() async {
      await widget.api.addProject(student.id, {'name': name.trim()});
    });
  }

  Future<void> _editProject(Student student, StudentProject project) async {
    final name = await _textDialog('Edit Project', 'Project name',
        initialValue: project.name);
    if (name == null || name.trim().isEmpty) return;
    await _run(() async {
      await widget.api
          .updateProject(student.id, project.id, {'name': name.trim()});
    });
  }

  Future<void> _deleteProject(Student student, StudentProject project) async {
    final confirmed = await _confirm(
      'Delete Project',
      'Delete ${project.name}? Courses in this project will be removed.',
    );
    if (!confirmed) return;
    await _run(() async {
      await widget.api.deleteProject(student.id, project.id);
    });
  }

  Future<void> _addPiece(Student student, StudentProject project) async {
    final title = await _textDialog('Add Piece', 'Piece title');
    if (title == null || title.trim().isEmpty) return;
    await _run(() async {
      await widget.api
          .addPiece(student.id, project.id, {'title': title.trim()});
    });
  }

  Future<void> _editPiece(
      Student student, StudentProject project, int pieceIndex) async {
    final title = await _textDialog('Edit Piece', 'Piece title',
        initialValue: project.pieces[pieceIndex]);
    if (title == null || title.trim().isEmpty) return;
    await _run(() async {
      await widget.api.updatePiece(
          student.id, project.id, pieceIndex, {'title': title.trim()});
    });
  }

  Future<void> _deletePiece(
      Student student, StudentProject project, int pieceIndex) async {
    final confirmed =
        await _confirm('Delete Piece', 'Delete ${project.pieces[pieceIndex]}?');
    if (!confirmed) return;
    await _run(() async {
      await widget.api.deletePiece(student.id, project.id, pieceIndex);
    });
  }

  Future<void> _addCourse(Student student, StudentProject project) async {
    if (_creatingCourseProjectIds.contains(project.id)) return;
    setState(() => _creatingCourseProjectIds.add(project.id));
    try {
      final updatedStudent = await widget.api.addCourse(student.id, project.id);
      if (!mounted) return;
      setState(() {
        _creatingCourseProjectIds.remove(project.id);
        _profileData =
            (_profileData ?? _ProfileData(student: student, payments: const []))
                .copyWith(student: updatedStudent);
        _future = Future.value(_profileData);
      });
    } catch (error) {
      debugPrint(
          'Add course failed for student ${student.id}, project ${project.id}: $error');
      if (!mounted) return;
      setState(() => _creatingCourseProjectIds.remove(project.id));
      _showMessage(_friendlyError(error));
    }
  }

  void _selectCourse(StudentProject project, StudentCourse course) {
    setState(() => _selectedCourseIdsByProject[project.id] = course.id);
  }

  Future<void> _editSelectedCourse(
      Student student, StudentProject project) async {
    final selected = _selectedCourse(student, project);
    if (selected == null) return;
    await _editCourse(student, project, selected);
  }

  Future<void> _deleteSelectedCourse(
      Student student, StudentProject project) async {
    final selected = _selectedCourse(student, project);
    if (selected == null) return;
    await _deleteCourse(student, project, selected);
  }

  StudentCourse? _selectedCourse(Student student, StudentProject project) {
    final selectedId = _selectedCourseIdsByProject[project.id];
    if (selectedId == null) return null;
    for (final course in project.courses) {
      if (course.id == selectedId) return course;
    }
    return null;
  }

  Future<void> _editCourse(
      Student student, StudentProject project, StudentCourse course) async {
    final request = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => _CourseDialog(course: course),
    );
    if (request == null) return;
    await _run(() async {
      await widget.api.updateCourse(student.id, project.id, course.id, request);
    });
  }

  Future<void> _deleteCourse(
      Student student, StudentProject project, StudentCourse course) async {
    final courseNumber = student.courseNumberForId(course.id);
    final confirmed = await _confirm(
      'Delete Course',
      'Delete Course $courseNumber?\n\nThis will delete the selected course and its related course data.',
    );
    if (!confirmed) return;
    await _run(() async {
      await widget.api.deleteCourse(student.id, project.id, course.id);
    });
  }

  Future<void> _saveNote(Student student, StudentProject project,
      StudentCourse course, CourseNote? note) async {
    final request = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => _NoteDialog(project: project, note: note),
    );
    if (request == null) return;
    await _run(() async {
      if (note == null) {
        await widget.api.addNote(student.id, project.id, course.id, request);
      } else {
        await widget.api
            .updateNote(student.id, project.id, course.id, note.id, request);
      }
    });
  }

  Future<void> _deleteNote(Student student, StudentProject project,
      StudentCourse course, CourseNote note) async {
    final confirmed = await _confirm('Delete Note', 'Delete this note?');
    if (!confirmed) return;
    await _run(() async {
      await widget.api.deleteNote(student.id, project.id, course.id, note.id);
    });
  }

  Future<void> _applyFutureNotes(Student student, StudentCourse course) async {
    final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Apply to All Future Weeks'),
            content: const Text(
                'Copy this course’s notes to every existing future course for this student? Past courses will stay unchanged.'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Cancel')),
              FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Apply')),
            ],
          ),
        ) ??
        false;
    if (!confirmed) return;
    var copied = 0;
    var succeeded = false;
    await _run(() async {
      copied =
          await widget.api.applyNotesToAllFutureWeeks(student.id, course.id);
      succeeded = true;
    });
    if (mounted && succeeded) {
      _showMessage('$copied notes copied to future courses.');
    }
  }

  Future<void> _markReviewReviewed(
      Student student, StudentCourse course, CourseNote note) async {
    await _run(() async {
      await widget.api.markReviewReviewed(student.id, note.id, course.id);
    });
  }

  Future<void> _keepReview(
      Student student, StudentCourse course, CourseNote note) async {
    await _run(() async {
      await widget.api.keepReviewForNextCourse(student.id, note.id, course.id);
    });
  }

  Future<void> _addPayment(Student student) async {
    final request = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => const _PaymentDialog(),
    );
    if (request == null) return;
    await _run(() async {
      await widget.api.createPayment(student.id, request);
    });
  }

  Future<String?> _textDialog(String title, String label,
      {String initialValue = ''}) {
    final controller = TextEditingController(text: initialValue);
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(labelText: label),
          onSubmitted: (_) => Navigator.pop(context, controller.text),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          ElevatedButton(
              onPressed: () => Navigator.pop(context, controller.text),
              child: const Text('Save')),
        ],
      ),
    );
  }

  Future<bool> _confirm(String title, String message) async {
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(title),
            content: Text(message),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Cancel')),
              FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Delete')),
            ],
          ),
        ) ??
        false;
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  String _friendlyError(Object? error) {
    if (error is PostgrestException) return error.message;
    if (error is StateError) return error.message;
    return error?.toString() ?? 'Something went wrong. Please try again.';
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.student,
    required this.onBack,
    required this.onEditInstrument,
  });

  final Student student;
  final VoidCallback onBack;
  final VoidCallback onEditInstrument;

  @override
  Widget build(BuildContext context) {
    return MaestroCard(
      child: Row(
        children: [
          Stack(clipBehavior: Clip.none, children: [
            CircleAvatar(
              radius: 32,
              backgroundColor: MaestroColors.subtleBlue,
              foregroundColor: MaestroColors.primary,
              child: Text(
                _initials(student),
                style:
                    const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
              ),
            ),
            Positioned(
              right: -4,
              bottom: -4,
              child: IconButton.filledTonal(
                tooltip: 'Edit instrument',
                onPressed: onEditInstrument,
                icon: const Icon(Icons.edit_outlined, size: 16),
                constraints:
                    const BoxConstraints.tightFor(width: 30, height: 30),
                padding: EdgeInsets.zero,
              ),
            ),
          ]),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  student.displayName,
                  style: Theme.of(context)
                      .textTheme
                      .headlineSmall
                      ?.copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 4),
                Text(
                  '${student.instrument ?? 'No instrument'} Student',
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                Text(
                  '${student.level ?? 'No level'} - ${student.courseDay ?? 'No day'} ${student.courseHour ?? ''}',
                  style: const TextStyle(color: MaestroColors.muted),
                ),
              ],
            ),
          ),
          OutlinedButton.icon(
            onPressed: onBack,
            icon: const Icon(Icons.arrow_back),
            label: const Text('Back'),
          ),
        ],
      ),
    );
  }

  String _initials(Student student) {
    final first =
        student.firstName.isNotEmpty ? student.firstName : student.displayName;
    final last = student.familyName;
    final firstInitial =
        first.isEmpty ? '' : first.substring(0, 1).toUpperCase();
    final lastInitial = last.isEmpty ? '' : last.substring(0, 1).toUpperCase();
    return '$firstInitial$lastInitial';
  }
}

class _InstrumentDialog extends StatefulWidget {
  const _InstrumentDialog({required this.instrument});

  final String? instrument;

  @override
  State<_InstrumentDialog> createState() => _InstrumentDialogState();
}

class _InstrumentDialogState extends State<_InstrumentDialog> {
  late final _custom = TextEditingController();
  late String _choice;
  String? _error;

  @override
  void initState() {
    super.initState();
    final saved = widget.instrument?.trim() ?? '';
    _choice = studentInstrumentOptions.contains(saved) ? saved : 'OTHER';
    if (_choice == 'OTHER') _custom.text = saved;
  }

  @override
  void dispose() {
    _custom.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Edit instrument'),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            DropdownButtonFormField<String>(
              initialValue: _choice,
              decoration: const InputDecoration(labelText: 'Instrument'),
              items: studentInstrumentOptions
                  .map((value) =>
                      DropdownMenuItem(value: value, child: Text(value)))
                  .toList(),
              onChanged: (value) => setState(() => _choice = value ?? _choice),
            ),
            if (_choice == 'OTHER') ...[
              const SizedBox(height: 10),
              TextField(
                  controller: _custom,
                  decoration:
                      const InputDecoration(labelText: 'Custom instrument')),
            ],
            if (_error != null)
              Text(_error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          ElevatedButton(onPressed: _save, child: const Text('Save')),
        ],
      );

  void _save() {
    final value = _choice == 'OTHER' ? _custom.text.trim() : _choice;
    if (value.isEmpty) {
      setState(() => _error = 'Enter a custom instrument.');
      return;
    }
    Navigator.pop(context, value);
  }
}

class _CoursesSection extends StatelessWidget {
  const _CoursesSection({
    required this.student,
    required this.payments,
    required this.filter,
    required this.month,
    required this.today,
    required this.onFilterChanged,
    required this.onMonthChanged,
    required this.openCourses,
    required this.creatingCourseProjectIds,
    required this.selectedCourseIdsByProject,
    required this.onAddCourse,
    required this.onSelectCourse,
    required this.onEditSelectedCourse,
    required this.onDeleteSelectedCourse,
    required this.onEditCourse,
    required this.onDeleteCourse,
    required this.onDeleteProject,
    required this.onAddPiece,
    required this.onEditPiece,
    required this.onDeletePiece,
    required this.onSaveNote,
    required this.onDeleteNote,
    required this.onApplyFutureNotes,
    required this.onMarkReviewReviewed,
    required this.onKeepReview,
  });

  final Student student;
  final List<Payment> payments;
  final CourseFilter filter;
  final DateTime month;
  final DateTime today;
  final ValueChanged<CourseFilter> onFilterChanged;
  final ValueChanged<DateTime> onMonthChanged;
  final Set<int> openCourses;
  final Set<int> creatingCourseProjectIds;
  final Map<int, int> selectedCourseIdsByProject;
  final Future<void> Function(Student, StudentProject) onAddCourse;
  final void Function(StudentProject, StudentCourse) onSelectCourse;
  final Future<void> Function(Student, StudentProject) onEditSelectedCourse;
  final Future<void> Function(Student, StudentProject) onDeleteSelectedCourse;
  final Future<void> Function(Student, StudentProject, StudentCourse)
      onEditCourse;
  final Future<void> Function(Student, StudentProject, StudentCourse)
      onDeleteCourse;
  final Future<void> Function(Student, StudentProject) onDeleteProject;
  final Future<void> Function(Student, StudentProject) onAddPiece;
  final Future<void> Function(Student, StudentProject, int) onEditPiece;
  final Future<void> Function(Student, StudentProject, int) onDeletePiece;
  final Future<void> Function(
      Student, StudentProject, StudentCourse, CourseNote?) onSaveNote;
  final Future<void> Function(
      Student, StudentProject, StudentCourse, CourseNote) onDeleteNote;
  final Future<void> Function(Student, StudentCourse) onApplyFutureNotes;
  final Future<void> Function(Student, StudentCourse, CourseNote)
      onMarkReviewReviewed;
  final Future<void> Function(Student, StudentCourse, CourseNote) onKeepReview;

  @override
  Widget build(BuildContext context) {
    final courses =
        filteredCourseListings(student, filter, today: today, month: month);
    return ListView(
      children: [
        MaestroCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final option in CourseFilter.values)
                    ChoiceChip(
                      label: Text(switch (option) {
                        CourseFilter.all => 'Tous les cours',
                        CourseFilter.current => 'Cours actuel',
                        CourseFilter.month => 'Ce mois',
                        CourseFilter.upcoming => 'Cours à venir',
                        CourseFilter.past => 'Cours passés',
                      }),
                      selected: filter == option,
                      onSelected: (_) => onFilterChanged(option),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
              if (filter == CourseFilter.month) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    IconButton(
                      tooltip: 'Previous month',
                      onPressed: () =>
                          onMonthChanged(DateTime(month.year, month.month - 1)),
                      icon: const Icon(Icons.chevron_left),
                    ),
                    Text(DateFormat.yMMMM().format(month)),
                    IconButton(
                      tooltip: 'Next month',
                      onPressed: () =>
                          onMonthChanged(DateTime(month.year, month.month + 1)),
                      icon: const Icon(Icons.chevron_right),
                    ),
                    TextButton(
                      onPressed: () =>
                          onMonthChanged(DateTime(today.year, today.month)),
                      child: const Text('Today'),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 6),
              Text(
                  '${courses.length} ${courses.length == 1 ? 'course' : 'courses'}'),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (courses.isEmpty)
          MaestroCard(
              child: _EmptyState(
                  message: switch (filter) {
            CourseFilter.current => 'No course scheduled this week.',
            CourseFilter.month => 'No courses in this month.',
            CourseFilter.upcoming => 'No upcoming courses.',
            CourseFilter.past => 'No past courses.',
            CourseFilter.all => 'No courses yet.',
          })),
        for (final listing in courses) ...[
          if (student.projects.length > 1)
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 4),
              child: Text(listing.project.name,
                  style: Theme.of(context).textTheme.labelMedium),
            ),
          _CourseTile(
            key: ValueKey(listing.course.id),
            student: student,
            project: listing.project,
            course: listing.course,
            courseNumber: student.courseNumberForId(listing.course.id),
            selected: listing.course.id ==
                selectedCourseIdsByProject[listing.project.id],
            priceLeft: _priceLeft(listing.project.courses, payments),
            dueReviews: _dueReviewsForCourse(student, listing.course),
            onSelect: onSelectCourse,
            initiallyOpen: openCourses.contains(listing.course.id),
            onOpenChanged: (open) {
              if (open) {
                openCourses.add(listing.course.id);
              } else {
                openCourses.remove(listing.course.id);
              }
            },
            onEdit: onEditCourse,
            onDelete: onDeleteCourse,
            onSaveNote: onSaveNote,
            onDeleteNote: onDeleteNote,
            onApplyFutureNotes: onApplyFutureNotes,
            onMarkReviewReviewed: onMarkReviewReviewed,
            onKeepReview: onKeepReview,
          ),
        ],
        const SizedBox(height: 8),
        for (final project in student.projects) ...[
          Builder(builder: (context) {
            final creatingCourse =
                creatingCourseProjectIds.contains(project.id);
            final selectedCourseId = selectedCourseIdsByProject[project.id];
            final hasSelectedCourse =
                project.courses.any((course) => course.id == selectedCourseId);
            return MaestroCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          project.name,
                          style: Theme.of(context)
                              .textTheme
                              .titleMedium
                              ?.copyWith(fontWeight: FontWeight.w800),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Pieces:',
                    style: Theme.of(context)
                        .textTheme
                        .titleSmall
                        ?.copyWith(fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 6),
                  if (project.pieces.isEmpty)
                    const Text('No pieces yet')
                  else
                    for (var index = 0; index < project.pieces.length; index++)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(project.pieces[index]),
                        trailing: Wrap(
                          spacing: 4,
                          children: [
                            IconButton(
                              tooltip: 'Edit piece',
                              icon: const Icon(Icons.edit),
                              onPressed: () =>
                                  onEditPiece(student, project, index),
                            ),
                            IconButton(
                              tooltip: 'Delete piece',
                              icon: const Icon(Icons.delete_outline),
                              onPressed: () =>
                                  onDeletePiece(student, project, index),
                            ),
                          ],
                        ),
                      ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => onAddPiece(student, project),
                      icon: const Icon(Icons.add),
                      label: const Text('Add Piece'),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: creatingCourse
                            ? null
                            : () => onAddCourse(student, project),
                        icon: creatingCourse
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.add),
                        label: const Text('+ New Course'),
                      ),
                      OutlinedButton.icon(
                        onPressed: hasSelectedCourse
                            ? () => onEditSelectedCourse(student, project)
                            : null,
                        icon: const Icon(Icons.edit),
                        label: const Text('Edit Course'),
                      ),
                      OutlinedButton.icon(
                        onPressed: hasSelectedCourse
                            ? () => onDeleteSelectedCourse(student, project)
                            : null,
                        icon: const Icon(Icons.delete_outline),
                        label: const Text('Delete Course'),
                      ),
                      OutlinedButton.icon(
                        onPressed: student.projects.length <= 1
                            ? null
                            : () => onDeleteProject(student, project),
                        icon: const Icon(Icons.delete_outline),
                        label: const Text('Delete Project'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                ],
              ),
            );
          }),
          const SizedBox(height: 12),
        ],
        if (student.projects.isEmpty)
          const MaestroCard(child: _EmptyState(message: 'No projects yet')),
      ],
    );
  }

  List<CourseNote> _dueReviewsForCourse(Student student, StudentCourse course) {
    final due = <CourseNote>[];
    final seen = <int>{};
    for (final project in student.projects) {
      for (final sourceCourse in project.courses) {
        if (sourceCourse.id == course.id) continue;
        for (final note in sourceCourse.notes) {
          if (note.reviewStatus != 'PENDING') continue;
          if (note.targetCourseId == course.id && seen.add(note.id)) {
            due.add(note);
          } else if (note.targetCourseId == null && note.reviewDate != null) {
            final eligible = project.courses
                .where((candidate) =>
                    candidate.id != sourceCourse.id &&
                    candidate.status != 'CANCELED' &&
                    candidate.date != null &&
                    sourceCourse.date != null &&
                    candidate.date!.isAfter(sourceCourse.date!) &&
                    !candidate.date!.isBefore(note.reviewDate!))
                .toList()
              ..sort((a, b) => a.date!.compareTo(b.date!));
            if (eligible.isNotEmpty &&
                eligible.first.id == course.id &&
                seen.add(note.id)) {
              due.add(note);
            }
          }
        }
      }
    }
    return due;
  }

  double _priceLeft(List<StudentCourse> courses, List<Payment> payments) {
    var total =
        payments.fold<double>(0, (sum, payment) => sum + payment.amount);
    for (final course in courses) {
      if (course.status == 'PRESENT' || course.status == 'ABSENT') {
        total -= course.price;
      }
    }
    return total;
  }
}

class _CourseTile extends StatefulWidget {
  const _CourseTile({
    super.key,
    required this.student,
    required this.project,
    required this.course,
    required this.courseNumber,
    required this.selected,
    required this.priceLeft,
    required this.dueReviews,
    required this.onSelect,
    required this.initiallyOpen,
    required this.onOpenChanged,
    required this.onEdit,
    required this.onDelete,
    required this.onSaveNote,
    required this.onDeleteNote,
    required this.onApplyFutureNotes,
    required this.onMarkReviewReviewed,
    required this.onKeepReview,
  });

  final Student student;
  final StudentProject project;
  final StudentCourse course;
  final int courseNumber;
  final bool selected;
  final double priceLeft;
  final List<CourseNote> dueReviews;
  final void Function(StudentProject, StudentCourse) onSelect;
  final bool initiallyOpen;
  final ValueChanged<bool> onOpenChanged;
  final Future<void> Function(Student, StudentProject, StudentCourse) onEdit;
  final Future<void> Function(Student, StudentProject, StudentCourse) onDelete;
  final Future<void> Function(
      Student, StudentProject, StudentCourse, CourseNote?) onSaveNote;
  final Future<void> Function(
      Student, StudentProject, StudentCourse, CourseNote) onDeleteNote;
  final Future<void> Function(Student, StudentCourse) onApplyFutureNotes;
  final Future<void> Function(Student, StudentCourse, CourseNote)
      onMarkReviewReviewed;
  final Future<void> Function(Student, StudentCourse, CourseNote) onKeepReview;

  @override
  State<_CourseTile> createState() => _CourseTileState();
}

class _CourseTileState extends State<_CourseTile> {
  late bool _open = widget.initiallyOpen;

  @override
  Widget build(BuildContext context) {
    final course = widget.course;
    final statusBadge = StatusBadge(
      label: switch (course.status) {
        'PRESENT' => 'Completed',
        'ABSENT' => 'Absent',
        'CANCELED' => 'Cancelled',
        'MOVED' => 'Moved',
        'SCHEDULED' || 'NOTHING' => 'Scheduled',
        _ => course.status,
      },
      tone: switch (course.status) {
        'PRESENT' => StatusTone.success,
        'ABSENT' || 'CANCELED' => StatusTone.danger,
        _ => StatusTone.warning,
      },
    );
    final reviewIndicator = widget.dueReviews.isEmpty
        ? const SizedBox.shrink()
        : const Tooltip(
            message: 'Scheduled review',
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 5),
              child: Icon(Icons.event_note,
                  size: 17, color: MaestroColors.warningText),
            ),
          );
    final expandButton = IconButton(
      tooltip: _open ? 'Close lesson' : 'Open lesson',
      onPressed: () {
        setState(() => _open = !_open);
        widget.onOpenChanged(_open);
      },
      icon: Icon(_open ? Icons.expand_less : Icons.expand_more),
    );
    final courseTitle = Row(
      children: [
        Icon(
          widget.selected
              ? Icons.radio_button_checked
              : Icons.radio_button_unchecked,
          color: widget.selected ? MaestroColors.primary : MaestroColors.muted,
        ),
        const SizedBox(width: 8),
        Text('Course ${widget.courseNumber}',
            style: const TextStyle(fontWeight: FontWeight.w800)),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        onTap: () => widget.onSelect(widget.project, course),
        borderRadius: BorderRadius.circular(8),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: widget.selected
                ? MaestroColors.subtleBlue
                : const Color(0xFFF8FBFF),
            border: Border.all(
              color: widget.selected
                  ? MaestroColors.primary
                  : MaestroColors.border,
              width: widget.selected ? 1.6 : 1,
            ),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LayoutBuilder(builder: (context, constraints) {
                  if (constraints.maxWidth < 330) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Expanded(child: courseTitle),
                          expandButton
                        ]),
                        const SizedBox(height: 4),
                        Row(children: [statusBadge, reviewIndicator]),
                      ],
                    );
                  }
                  return Row(children: [
                    Expanded(child: courseTitle),
                    statusBadge,
                    reviewIndicator,
                    expandButton,
                  ]);
                }),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 18,
                  runSpacing: 6,
                  children: [
                    _Meta(label: 'Date', value: _date(course.date)),
                    _Meta(label: 'Time', value: course.hour ?? 'No time'),
                    _Meta(
                        label: 'Price',
                        value:
                            NumberFormat.simpleCurrency().format(course.price)),
                  ],
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: () {
                    setState(() => _open = !_open);
                    widget.onOpenChanged(_open);
                    debugPrint('Open lesson courseId=${course.id}');
                  },
                  icon: Icon(_open ? Icons.expand_less : Icons.open_in_new),
                  label: Text(_open ? 'Close Lesson' : 'Open Lesson'),
                ),
                if (course.homeworkNextLesson.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text('Homework: ${course.homeworkNextLesson}'),
                ],
                if (course.notes.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  for (final note in course.notes.take(3))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 3),
                      child: Text(
                        [note.piece, note.comment]
                            .where((part) => part.trim().isNotEmpty)
                            .join(': '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  if (course.notes.length > 3)
                    Text('+${course.notes.length - 3} more notes',
                        style: const TextStyle(color: MaestroColors.muted)),
                ],
                if (!_open && widget.dueReviews.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: MaestroColors.warningBg,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Review',
                            style: TextStyle(
                                color: MaestroColors.warningText,
                                fontWeight: FontWeight.w800)),
                        for (final note in widget.dueReviews.take(3))
                          Text(
                            [note.piece, note.comment]
                                .where((part) => part.trim().isNotEmpty)
                                .join(': '),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        if (widget.dueReviews.length > 3)
                          Text('+${widget.dueReviews.length - 3} more reviews'),
                      ],
                    ),
                  ),
                ],
                if (_open) ...[
                  const Divider(height: 24),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => widget.onEdit(
                            widget.student, widget.project, course),
                        icon: const Icon(Icons.edit),
                        label: const Text('Edit Course'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _markPresent(context),
                        icon: const Icon(Icons.fact_check_outlined),
                        label: const Text('Change Status'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => widget.onDelete(
                            widget.student, widget.project, course),
                        icon: const Icon(Icons.delete_outline),
                        label: const Text('Delete'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 20,
                    runSpacing: 8,
                    children: [
                      _Meta(label: 'Day', value: course.day ?? 'No day'),
                      _Meta(
                          label: 'Price left',
                          value: NumberFormat.simpleCurrency()
                              .format(widget.priceLeft)),
                      _Meta(label: 'Assignment', value: course.assignment),
                    ],
                  ),
                  if (course.comment.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text('Description: ${course.comment}'),
                  ],
                  const SizedBox(height: 14),
                  if (widget.dueReviews.isNotEmpty) ...[
                    _ReviewSection(
                      student: widget.student,
                      course: course,
                      reviews: widget.dueReviews,
                      onReviewed: widget.onMarkReviewReviewed,
                      onKeep: widget.onKeepReview,
                      onEdit: (note) => _editReviewSource(note),
                    ),
                    const SizedBox(height: 14),
                  ],
                  _Notes(
                    student: widget.student,
                    project: widget.project,
                    course: course,
                    onSaveNote: widget.onSaveNote,
                    onDeleteNote: widget.onDeleteNote,
                    onApplyFutureNotes: widget.onApplyFutureNotes,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _editReviewSource(CourseNote note) async {
    final source = _findCourseForNote(widget.student, note);
    if (source == null) return;
    await widget.onSaveNote(widget.student, source.$1, source.$2, note);
  }

  Future<void> _markPresent(BuildContext context) async {
    await widget.onEdit(widget.student, widget.project, _copyWithStatus());
  }

  StudentCourse _copyWithStatus() {
    final course = widget.course;
    return StudentCourse(
      id: course.id,
      title: course.title,
      day: course.day,
      date: course.date,
      hour: course.hour,
      price: course.price,
      status: 'PRESENT',
      assignment: course.assignment,
      comment: course.comment,
      homeworkNextLesson: course.homeworkNextLesson,
      notes: course.notes,
    );
  }

  String _date(DateTime? value) {
    return value == null ? 'Not set' : DateFormat.yMMMd().format(value);
  }
}

class _Notes extends StatelessWidget {
  const _Notes({
    required this.student,
    required this.project,
    required this.course,
    required this.onSaveNote,
    required this.onDeleteNote,
    required this.onApplyFutureNotes,
  });

  final Student student;
  final StudentProject project;
  final StudentCourse course;
  final Future<void> Function(
      Student, StudentProject, StudentCourse, CourseNote?) onSaveNote;
  final Future<void> Function(
      Student, StudentProject, StudentCourse, CourseNote) onDeleteNote;
  final Future<void> Function(Student, StudentCourse) onApplyFutureNotes;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Lesson Notes',
            style: Theme.of(context)
                .textTheme
                .titleSmall
                ?.copyWith(fontWeight: FontWeight.w800)),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            TextButton.icon(
                onPressed: project.pieces.isEmpty
                    ? null
                    : () => onSaveNote(student, project, course, null),
                icon: const Icon(Icons.add),
                label: const Text('Add Note')),
            OutlinedButton.icon(
                onPressed: course.notes.isEmpty || course.date == null
                    ? null
                    : () => onApplyFutureNotes(student, course),
                icon: const Icon(Icons.copy_all_outlined),
                label: const Text('Apply to All Future Weeks')),
          ],
        ),
        if (project.pieces.isEmpty)
          const Text('Add a project piece before adding course notes.')
        else if (course.notes.isEmpty)
          const _EmptyState(message: 'No course notes yet')
        else
          for (final note in course.notes)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title:
                  Text(note.piece.isEmpty ? 'No piece selected' : note.piece),
              subtitle: Text([
                if (note.comment.isNotEmpty) note.comment,
                if (note.reviewDate != null)
                  'Review ${DateFormat.yMMMd().format(note.reviewDate!)}',
                if (note.createdDate != null)
                  'Added ${DateFormat.yMMMd().format(note.createdDate!)}',
              ].join(' - ')),
              trailing: Wrap(
                spacing: 4,
                children: [
                  TextButton.icon(
                    onPressed: () async {
                      try {
                        await StudentPortalService(Supabase.instance.client)
                            .setNoteShared(note.id, !note.studentShared);
                        if (context.mounted) {
                          context
                              .findAncestorStateOfType<
                                  _StudentProfileScreenState>()
                              ?._refresh();
                        }
                      } catch (error) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                              content: Text(
                                  'Could not update note sharing: $error')));
                        }
                      }
                    },
                    icon: Icon(note.studentShared
                        ? Icons.visibility
                        : Icons.visibility_off_outlined),
                    label: Text(note.studentShared ? 'Shared' : 'Private'),
                  ),
                  IconButton(
                    tooltip: 'Edit note',
                    icon: const Icon(Icons.edit),
                    onPressed: () => onSaveNote(student, project, course, note),
                  ),
                  IconButton(
                    tooltip: 'Delete note',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () =>
                        onDeleteNote(student, project, course, note),
                  ),
                ],
              ),
            ),
      ],
    );
  }
}

class _ReviewSection extends StatelessWidget {
  const _ReviewSection({
    required this.student,
    required this.course,
    required this.reviews,
    required this.onReviewed,
    required this.onKeep,
    required this.onEdit,
  });

  final Student student;
  final StudentCourse course;
  final List<CourseNote> reviews;
  final Future<void> Function(Student, StudentCourse, CourseNote) onReviewed;
  final Future<void> Function(Student, StudentCourse, CourseNote) onKeep;
  final Future<void> Function(CourseNote) onEdit;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Review from previous lessons',
          style: Theme.of(context)
              .textTheme
              .titleSmall
              ?.copyWith(fontWeight: FontWeight.w900),
        ),
        const SizedBox(height: 8),
        for (final note in reviews)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: MaestroColors.warningBg,
              border: Border.all(color: MaestroColors.warningText),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Review',
                    style: TextStyle(
                        color: MaestroColors.warningText,
                        fontWeight: FontWeight.w900)),
                if (note.piece.isNotEmpty)
                  Text(note.piece,
                      style: const TextStyle(
                          color: MaestroColors.text,
                          fontWeight: FontWeight.w900)),
                Text(note.comment.isEmpty ? 'No note text' : note.comment,
                    style: const TextStyle(color: MaestroColors.text)),
                const SizedBox(height: 6),
                Text(
                  [
                    'From: Course ${_courseNumberForId(student, note.sourceCourseId) ?? note.sourceCourseId}',
                    if (note.createdDate != null)
                      'Added: ${DateFormat.yMMMd().format(note.createdDate!)}',
                  ].join(' - '),
                  style: const TextStyle(color: MaestroColors.muted),
                ),
                if (note.reviewHistory.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    note.reviewHistory,
                    style: const TextStyle(
                      color: MaestroColors.muted,
                      fontSize: 12,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => onReviewed(student, course, note),
                      icon: const Icon(Icons.check_circle_outline),
                      label: const Text('Reviewed'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => onKeep(student, course, note),
                      icon: const Icon(Icons.redo),
                      label: const Text('Keep for next course'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => onEdit(note),
                      icon: const Icon(Icons.edit),
                      label: const Text('Edit'),
                    ),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }
}

(StudentProject, StudentCourse)? _findCourseForNote(
    Student student, CourseNote note) {
  for (final project in student.projects) {
    for (final course in project.courses) {
      if (course.id == note.sourceCourseId ||
          course.notes.any((candidate) => candidate.id == note.id)) {
        return (project, course);
      }
    }
  }
  return null;
}

int? _courseNumberForId(Student student, int courseId) {
  final number = student.courseNumberForId(courseId);
  return number == 0 ? null : number;
}

class _ProjectsSection extends StatelessWidget {
  const _ProjectsSection({
    required this.student,
    required this.onAddProject,
    required this.onEditProject,
    required this.onDeleteProject,
    required this.onAddPiece,
    required this.onEditPiece,
    required this.onDeletePiece,
  });

  final Student student;
  final Future<void> Function(Student) onAddProject;
  final Future<void> Function(Student, StudentProject) onEditProject;
  final Future<void> Function(Student, StudentProject) onDeleteProject;
  final Future<void> Function(Student, StudentProject) onAddPiece;
  final Future<void> Function(Student, StudentProject, int) onEditPiece;
  final Future<void> Function(Student, StudentProject, int) onDeletePiece;

  @override
  Widget build(BuildContext context) {
    return MaestroCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Pieces',
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.w800),
                ),
              ),
              ElevatedButton.icon(
                onPressed: () => onAddProject(student),
                icon: const Icon(Icons.add),
                label: const Text('Add Project'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (student.projects.isEmpty)
            const _EmptyState(message: 'No projects yet')
          else
            Expanded(
              child: ListView.separated(
                itemCount: student.projects.length,
                separatorBuilder: (_, __) => const Divider(),
                itemBuilder: (context, index) {
                  final project = student.projects[index];
                  return _ProjectEditor(
                    student: student,
                    project: project,
                    onEditProject: onEditProject,
                    onDeleteProject: onDeleteProject,
                    onAddPiece: onAddPiece,
                    onEditPiece: onEditPiece,
                    onDeletePiece: onDeletePiece,
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _ProjectEditor extends StatelessWidget {
  const _ProjectEditor({
    required this.student,
    required this.project,
    required this.onEditProject,
    required this.onDeleteProject,
    required this.onAddPiece,
    required this.onEditPiece,
    required this.onDeletePiece,
  });

  final Student student;
  final StudentProject project;
  final Future<void> Function(Student, StudentProject) onEditProject;
  final Future<void> Function(Student, StudentProject) onDeleteProject;
  final Future<void> Function(Student, StudentProject) onAddPiece;
  final Future<void> Function(Student, StudentProject, int) onEditPiece;
  final Future<void> Function(Student, StudentProject, int) onDeletePiece;

  @override
  Widget build(BuildContext context) {
    final completed = project.courses.isNotEmpty &&
        project.courses.every((course) => course.status == 'PRESENT');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  project.name,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
              StatusBadge(label: completed ? 'Completed' : 'Active'),
              IconButton(
                tooltip: 'Edit project',
                icon: const Icon(Icons.edit),
                onPressed: () => onEditProject(student, project),
              ),
              IconButton(
                tooltip: 'Delete project',
                icon: const Icon(Icons.delete_outline),
                onPressed: student.projects.length <= 1
                    ? null
                    : () => onDeleteProject(student, project),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (project.pieces.isEmpty)
            const Text('No pieces yet')
          else
            for (var index = 0; index < project.pieces.length; index++)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(project.pieces[index]),
                trailing: Wrap(
                  spacing: 4,
                  children: [
                    IconButton(
                      tooltip: 'Edit piece',
                      icon: const Icon(Icons.edit),
                      onPressed: () => onEditPiece(student, project, index),
                    ),
                    IconButton(
                      tooltip: 'Delete piece',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => onDeletePiece(student, project, index),
                    ),
                  ],
                ),
              ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => onAddPiece(student, project),
              icon: const Icon(Icons.add),
              label: const Text('Add Piece'),
            ),
          ),
        ],
      ),
    );
  }
}

class _PaymentsSection extends StatelessWidget {
  const _PaymentsSection({
    required this.student,
    required this.payments,
    required this.errorMessage,
    required this.onAddPayment,
  });

  final Student student;
  final List<Payment> payments;
  final String? errorMessage;
  final Future<void> Function(Student) onAddPayment;

  @override
  Widget build(BuildContext context) {
    SupabaseClient? invoiceClient;
    try {
      invoiceClient = Supabase.instance.client;
    } catch (_) {
      // The legacy local data source does not provide invoice access.
    }
    final total =
        payments.fold<double>(0, (sum, payment) => sum + payment.amount);
    return ListView(
      children: [
        if (invoiceClient != null)
          StudentInvoiceHistory(
              service: InvoiceService(invoiceClient), studentAppId: student.id),
        MaestroCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Payment',
                      style: Theme.of(context)
                          .textTheme
                          .titleMedium
                          ?.copyWith(fontWeight: FontWeight.w800),
                    ),
                  ),
                  Text(NumberFormat.simpleCurrency().format(total)),
                  const SizedBox(width: 12),
                  ElevatedButton.icon(
                    onPressed: () => onAddPayment(student),
                    icon: const Icon(Icons.add),
                    label: const Text('Add Payment'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  _Summary(
                    label: 'Credit balance',
                    value: NumberFormat.simpleCurrency()
                        .format(student.paymentCreditBalance),
                  ),
                  _Summary(
                    label: 'Lessons remaining',
                    value: student.coursePrice <= 0
                        ? '0'
                        : '${(total / student.coursePrice).floor()}',
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (errorMessage != null)
                _EmptyState(message: errorMessage!)
              else if (payments.isEmpty)
                const _EmptyState(message: 'No payments yet')
              else
                ListView.separated(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: payments.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final payment = payments[index];
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                          NumberFormat.simpleCurrency().format(payment.amount)),
                      subtitle: Text([
                        if (payment.paymentDate != null)
                          DateFormat.yMMMd().format(payment.paymentDate!),
                        if (payment.method?.isNotEmpty == true) payment.method!,
                        if (payment.note?.isNotEmpty == true) payment.note!,
                      ].join(' - ')),
                    );
                  },
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _CourseDialog extends StatefulWidget {
  const _CourseDialog({required this.course});

  final StudentCourse course;

  @override
  State<_CourseDialog> createState() => _CourseDialogState();
}

class _CourseDialogState extends State<_CourseDialog> {
  late final _date = TextEditingController(
      text: widget.course.date == null
          ? ''
          : DateFormat('yyyy-MM-dd').format(widget.course.date!));
  late final _hour = TextEditingController(text: widget.course.hour ?? '');
  late int? _duration = widget.course.durationMinutes == 30 ||
          widget.course.durationMinutes == 45 ||
          widget.course.durationMinutes == 60
      ? widget.course.durationMinutes!
      : null;
  late final _price = TextEditingController(text: '${widget.course.price}');
  late final _assignment =
      TextEditingController(text: widget.course.assignment);
  late final _comment = TextEditingController(text: widget.course.comment);
  late final _homework =
      TextEditingController(text: widget.course.homeworkNextLesson);
  late String _day = widget.course.day ?? 'MONDAY';
  late String _status = widget.course.status;

  static const _days = [
    'MONDAY',
    'TUESDAY',
    'WEDNESDAY',
    'THURSDAY',
    'FRIDAY',
    'SATURDAY',
    'SUNDAY'
  ];
  static const _statuses = [
    'NOTHING',
    'SCHEDULED',
    'PRESENT',
    'ABSENT',
    'CANCELED',
    'MOVED'
  ];

  Future<void> _pickTime() async {
    final parts = _hour.text.split(':');
    final selected = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
          hour: int.tryParse(parts.first) ?? 16,
          minute: parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0),
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
          child: child!),
    );
    if (selected != null && mounted) {
      setState(() => _hour.text =
          '${selected.hour.toString().padLeft(2, '0')}:${selected.minute.toString().padLeft(2, '0')}');
    }
  }

  @override
  void dispose() {
    _date.dispose();
    _hour.dispose();
    _price.dispose();
    _assignment.dispose();
    _comment.dispose();
    _homework.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edit Course'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: _day,
                items: _days
                    .map((value) =>
                        DropdownMenuItem(value: value, child: Text(value)))
                    .toList(),
                onChanged: (value) => setState(() => _day = value ?? _day),
                decoration: const InputDecoration(labelText: 'Day'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _date,
                decoration:
                    const InputDecoration(labelText: 'Date (yyyy-MM-dd)'),
              ),
              const SizedBox(height: 10),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Start time'),
                subtitle: Text(_hour.text.isEmpty ? 'No time' : _hour.text),
                trailing: const Icon(Icons.access_time),
                onTap: _pickTime,
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<int>(
                initialValue: _duration,
                hint: const Text('Teacher default'),
                decoration: const InputDecoration(labelText: 'Duration'),
                items: const [30, 45, 60]
                    .map((minutes) => DropdownMenuItem(
                        value: minutes, child: Text('$minutes minutes')))
                    .toList(),
                onChanged: (value) => setState(() => _duration = value),
              ),
              const SizedBox(height: 10),
              TextField(
                  controller: _price,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Price')),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: _status,
                items: _statuses
                    .map((value) =>
                        DropdownMenuItem(value: value, child: Text(value)))
                    .toList(),
                onChanged: (value) =>
                    setState(() => _status = value ?? _status),
                decoration: const InputDecoration(labelText: 'Status'),
              ),
              const SizedBox(height: 10),
              TextField(
                  controller: _homework,
                  maxLines: 2,
                  decoration: const InputDecoration(
                      labelText: 'Homework / Next Lesson')),
              const SizedBox(height: 10),
              TextField(
                  controller: _assignment,
                  decoration: const InputDecoration(labelText: 'Assignment')),
              const SizedBox(height: 10),
              TextField(
                  controller: _comment,
                  maxLines: 3,
                  decoration: const InputDecoration(labelText: 'Description')),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        ElevatedButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }

  void _save() {
    final price = double.tryParse(_price.text.trim());
    final dateText = _date.text.trim();
    if (price == null) return;
    Navigator.pop(context, {
      'title': widget.course.title,
      'day': _day,
      'date': dateText.isEmpty ? null : dateText,
      'hour': _hour.text.trim().isEmpty ? null : _hour.text.trim(),
      if (_duration != null) 'durationMinutes': _duration,
      'price': price,
      'status': _status,
      'assignment': _assignment.text.trim(),
      'comment': _comment.text.trim(),
      'homeworkNextLesson': _homework.text.trim(),
    });
  }
}

class _NoteDialog extends StatefulWidget {
  const _NoteDialog({required this.project, this.note});

  final StudentProject project;
  final CourseNote? note;

  @override
  State<_NoteDialog> createState() => _NoteDialogState();
}

class _NoteDialogState extends State<_NoteDialog> {
  late String _piece = widget.note?.piece.isNotEmpty == true
      ? widget.note!.piece
      : (widget.project.pieces.isEmpty ? '' : widget.project.pieces.first);
  late final _comment = TextEditingController(text: widget.note?.comment ?? '');
  late int _reviewWeeks = widget.note?.reviewWeeks ?? 0;

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pieceChoices = <String>{
      ...widget.project.pieces,
      if (_piece.isNotEmpty) _piece
    }.toList();
    return AlertDialog(
      title: Text(widget.note == null ? 'Add Note' : 'Edit Note'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (pieceChoices.isEmpty)
              TextFormField(
                  initialValue: _piece,
                  onChanged: (value) => _piece = value,
                  decoration: const InputDecoration(labelText: 'Piece'))
            else
              DropdownButtonFormField<String>(
                initialValue: _piece,
                items: pieceChoices
                    .map((piece) =>
                        DropdownMenuItem(value: piece, child: Text(piece)))
                    .toList(),
                onChanged: (value) => setState(() => _piece = value ?? _piece),
                decoration: const InputDecoration(labelText: 'Piece'),
              ),
            const SizedBox(height: 10),
            TextField(
              controller: _comment,
              maxLines: 3,
              decoration: const InputDecoration(labelText: 'Comment'),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<int>(
              initialValue: _reviewWeeks,
              items: const [
                DropdownMenuItem(value: 0, child: Text('No review')),
                DropdownMenuItem(value: 1, child: Text('Review in 1 week')),
                DropdownMenuItem(value: 2, child: Text('Review in 2 weeks')),
                DropdownMenuItem(value: 3, child: Text('Review in 3 weeks')),
                DropdownMenuItem(value: 4, child: Text('Review in 4 weeks')),
              ],
              onChanged: (value) =>
                  setState(() => _reviewWeeks = value ?? _reviewWeeks),
              decoration: const InputDecoration(labelText: 'Review'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        ElevatedButton(
          onPressed: () => Navigator.pop(context, {
            'piece': _piece,
            'comment': _comment.text.trim(),
            'reviewWeeks': _reviewWeeks == 0 ? null : _reviewWeeks,
            'targetCourseId': null,
          }),
          child: const Text('Save'),
        ),
      ],
    );
  }
}

class _PaymentDialog extends StatefulWidget {
  const _PaymentDialog();

  @override
  State<_PaymentDialog> createState() => _PaymentDialogState();
}

class _PaymentDialogState extends State<_PaymentDialog> {
  final _amount = TextEditingController();
  final _method = TextEditingController(text: 'Cash');
  final _note = TextEditingController();
  DateTime _date = DateTime.now();

  @override
  void dispose() {
    _amount.dispose();
    _method.dispose();
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add Payment'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _amount,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Amount'),
            ),
            const SizedBox(height: 10),
            TextField(
                controller: _method,
                decoration: const InputDecoration(labelText: 'Method')),
            const SizedBox(height: 10),
            TextField(
                controller: _note,
                decoration: const InputDecoration(labelText: 'Note')),
            const SizedBox(height: 10),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(DateFormat.yMMMd().format(_date)),
              trailing: const Icon(Icons.calendar_month),
              onTap: _pickDate,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        ElevatedButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }

  Future<void> _pickDate() async {
    final value = await showDatePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      initialDate: _date,
    );
    if (value != null) setState(() => _date = value);
  }

  void _save() {
    final amount = double.tryParse(_amount.text.trim());
    if (amount == null) return;
    Navigator.pop(context, {
      'amount': amount,
      'paymentDate': DateFormat('yyyy-MM-dd').format(_date),
      'method': _method.text.trim(),
      'note': _note.text.trim(),
    });
  }
}

class _Meta extends StatelessWidget {
  const _Meta({required this.label, required this.value});

  final String label;
  final String? value;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 170,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(
              color: MaestroColors.muted,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value == null || value!.trim().isEmpty ? 'Not set' : value!,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}

class _Summary extends StatelessWidget {
  const _Summary({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(color: MaestroColors.border),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: SizedBox(
          width: 160,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: const TextStyle(color: MaestroColors.muted)),
              const SizedBox(height: 4),
              Text(value, style: const TextStyle(fontWeight: FontWeight.w800)),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Text(message, style: const TextStyle(color: MaestroColors.muted)),
    );
  }
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: MaestroCard(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            ElevatedButton(onPressed: onRetry, child: const Text('Retry')),
          ],
        ),
      ),
    );
  }
}

class _ProfileData {
  const _ProfileData({
    required this.student,
    required this.payments,
    this.paymentsError,
  });

  final Student student;
  final List<Payment> payments;
  final Object? paymentsError;

  _ProfileData copyWith({
    Student? student,
    List<Payment>? payments,
    Object? paymentsError,
  }) {
    return _ProfileData(
      student: student ?? this.student,
      payments: payments ?? this.payments,
      paymentsError: paymentsError ?? this.paymentsError,
    );
  }
}
