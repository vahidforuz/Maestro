import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../services/booking_service.dart';
import 'student_booking_calendar_screen.dart';

class StudentLessonsScreen extends StatefulWidget {
  const StudentLessonsScreen(
      {super.key,
      required this.portal,
      required this.service,
      required this.onRefresh});
  final Map<String, dynamic> portal;
  final BookingService service;
  final VoidCallback onRefresh;

  @override
  State<StudentLessonsScreen> createState() => _StudentLessonsScreenState();
}

class _StudentLessonsScreenState extends State<StudentLessonsScreen> {
  int _tab = 0;
  late Future<List<Map<String, dynamic>>> _requests = _load();
  String? _error;
  bool _busy = false;

  @override
  void didUpdateWidget(covariant StudentLessonsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.portal != oldWidget.portal) {
      _requests = _load();
    }
  }

  Future<List<Map<String, dynamic>>> _load() =>
      widget.service.requests(widget.portal['teacherId'] as String,
          studentId: widget.portal['studentId'] as String);

  void _refresh() {
    final next = _load();
    setState(() {
      _requests = next;
    });
    widget.onRefresh();
  }

  Future<void> _showTab(int index) async {
    setState(() => _tab = index);
    if (index == 2 &&
        (((widget.portal['booking'] as Map?)?['decisionCount'] as num?) ?? 0) >
            0) {
      try {
        await widget.service.markDecisionsSeen(
            widget.portal['teacherId'] as String,
            widget.portal['studentId'] as String);
        if (mounted) _refresh();
      } catch (error) {
        if (mounted) setState(() => _error = '$error');
      }
    }
  }

  String _time(Object? date, Object? minute) {
    if (date == null || minute == null) return '—';
    final m = minute as int;
    return '${DateFormat.yMMMd().format(DateTime.parse('$date'))} · ${TimeOfDay(hour: m ~/ 60, minute: m % 60).format(context)}';
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      if (mounted) _refresh();
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _request(String type, {Map<String, dynamic>? lesson}) async {
    final booking =
        Map<String, dynamic>.from(widget.portal['booking'] as Map? ?? {});
    if (type == 'cancellation') {
      final message = TextEditingController();
      final reason = await showDialog<String>(
          context: context,
          builder: (context) => AlertDialog(
                title: const Text('Request Cancellation'),
                content: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Text(
                      'Your original lesson remains confirmed until your teacher approves.'),
                  TextField(
                      controller: message,
                      maxLines: 3,
                      maxLength: 2000,
                      decoration: const InputDecoration(
                          labelText: 'Reason (optional)')),
                ]),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Back')),
                  FilledButton(
                      onPressed: () => Navigator.pop(context, message.text),
                      child: const Text('Submit request'))
                ],
              ));
      message.dispose();
      if (reason == null) return;
      await _run(() => widget.service.submit(
          widget.portal['teacherId'] as String,
          widget.portal['studentId'] as String,
          type,
          lessonId: lesson?['id'] as String?,
          message: reason));
      return;
    }
    if (type == 'booking' && booking['allowBooking'] != true) {
      setState(
          () => _error = 'Your teacher is not accepting new lesson times.');
      return;
    }
    if (type == 'booking') {
      // New lessons are chosen on the teacher's anonymized schedule.
      await Navigator.of(context).push<bool>(MaterialPageRoute(
          builder: (_) => StudentBookingCalendarScreen(
              service: widget.service,
              teacherId: widget.portal['teacherId'] as String,
              studentId: widget.portal['studentId'] as String)));
      if (mounted) _refresh();
      return;
    }
    final picked = await showDatePicker(
        context: context,
        initialDate: DateTime.now().add(const Duration(days: 2)),
        firstDate: DateTime.now(),
        lastDate: DateTime.now().add(const Duration(days: 180)),
        helpText: 'Choose a lesson date');
    if (picked == null || !mounted) return;
    List<Map<String, dynamic>> slots;
    try {
      slots = await widget.service.slots(widget.portal['teacherId'] as String,
          widget.portal['studentId'] as String, picked,
          lessonId: lesson?['id'] as String?);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
      return;
    }
    final day = DateFormat('yyyy-MM-dd').format(picked);
    final options = slots.where((slot) => slot['date'] == day).toList();
    if (!mounted) return;
    if (options.isEmpty) {
      setState(() => _error =
          'No available times on ${DateFormat.yMMMd().format(picked)}. Choose another date. The booking notice is ${booking['bookingNoticeHours']} hours.');
      return;
    }
    Map<String, dynamic>? selected;
    final message = TextEditingController();
    final result = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (context) => StatefulBuilder(
            builder: (context, update) => AlertDialog(
                  title: Text(
                      type == 'booking' ? 'Book a Lesson' : 'Request Change'),
                  content: SizedBox(
                      width: 480,
                      child: SingleChildScrollView(
                          child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                            Text(DateFormat.yMMMMEEEEd().format(picked)),
                            const SizedBox(height: 12),
                            DropdownButtonFormField<int>(
                              decoration: const InputDecoration(
                                  labelText: 'Available time'),
                              items: [
                                for (final slot in options)
                                  DropdownMenuItem(
                                      value: slot['startMinute'] as int,
                                      child: Text(
                                          _time(day, slot['startMinute'])
                                              .split(' · ')
                                              .last))
                              ],
                              onChanged: (minute) => update(() => selected =
                                  options.firstWhere(
                                      (s) => s['startMinute'] == minute)),
                            ),
                            if (selected != null)
                              Padding(
                                  padding: const EdgeInsets.only(top: 12),
                                  child: Text(
                                      '${selected!['durationMinutes']} minutes · ${selected!['price']} ${selected!['currency']}')),
                            TextField(
                                controller: message,
                                maxLines: 3,
                                maxLength: 2000,
                                decoration: const InputDecoration(
                                    labelText: 'Message (optional)')),
                            if (selected != null)
                              Text(
                                  'Summary: ${_time(day, selected!['startMinute'])} · ${selected!['durationMinutes']} min · ${selected!['price']} ${selected!['currency']}'),
                            const SizedBox(height: 8),
                            const Text(
                                'This is a request. Your teacher must approve it. Your original lesson remains confirmed until approval.'),
                          ]))),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Back')),
                    FilledButton(
                        onPressed: selected == null
                            ? null
                            : () => Navigator.pop(context, {
                                  'slot': selected,
                                  'message': message.text,
                                }),
                        child: const Text('Submit request'))
                  ],
                )));
    message.dispose();
    if (result == null) return;
    final slot = result['slot'] as Map<String, dynamic>;
    await _run(() => widget.service.submit(widget.portal['teacherId'] as String,
        widget.portal['studentId'] as String, type,
        lessonId: lesson?['id'] as String?,
        date: day,
        minute: slot['startMinute'] as int,
        message: result['message'] as String));
  }

  @override
  Widget build(BuildContext context) {
    final booking =
        Map<String, dynamic>.from(widget.portal['booking'] as Map? ?? {});
    final canBook =
        booking['enabled'] == true && booking['allowBooking'] == true && !_busy;
    final bookingExplanation = booking['enabled'] != true
        ? 'Self-booking is off for this account. Ask your teacher to enable Student Self-Booking in Calendar → Availability and in your Student Access profile.'
        : booking['allowBooking'] != true
            ? 'Your teacher has turned off new lesson requests.'
            : null;
    final courses = (widget.portal['courses'] as List? ?? [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    final now = DateTime.now();
    final eligibilityMap = widget.portal['lessonEligibility'] as Map? ?? {};
    bool isFuture(Map<String, dynamic> lesson) {
      final startAt = (eligibilityMap[lesson['id']] as Map?)?['startAt'];
      final instant = DateTime.tryParse('$startAt');
      if (instant != null) return instant.isAfter(now);
      final date = DateTime.tryParse('${lesson['date']}');
      return date != null &&
          !date.isBefore(DateTime(now.year, now.month, now.day));
    }

    final upcoming = courses.where((l) {
      return l['status'] == 'NOTHING' && isFuture(l);
    }).toList();
    final historyLessons = courses.where((l) {
      return l['status'] != 'NOTHING' || !isFuture(l);
    }).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (_error != null)
        Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(_error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error))),
      SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
              onPressed: canBook ? () => _request('booking') : null,
              icon: const Icon(Icons.add),
              label: const Text('Book a Lesson'))),
      if (bookingExplanation != null)
        Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(bookingExplanation)),
      if (booking['enabled'] == true && booking['allowBooking'] == true)
        Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
                'New lesson requests must be submitted at least ${booking['bookingNoticeHours']} hours in advance. Your teacher must approve each request.')),
      if ((booking['decisionCount'] as num? ?? 0) > 0)
        Text(
            '${booking['decisionCount']} teacher decision(s) to review in History.'),
      const SizedBox(height: 12),
      Wrap(spacing: 8, children: [
        for (final (index, label)
            in ['Upcoming', 'Pending Requests', 'History'].indexed)
          ChoiceChip(
              label: Text(label),
              selected: _tab == index,
              onSelected: (_) => _showTab(index)),
      ]),
      const SizedBox(height: 12),
      if (_tab == 0) ...[
        if (upcoming.isEmpty) const Text('No upcoming lessons.'),
        for (final lesson in upcoming)
          Builder(builder: (context) {
            final eligibility = Map<String, dynamic>.from(
                (widget.portal['lessonEligibility'] as Map?)?[lesson['id']]
                        as Map? ??
                    {});
            return Card(
                child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                              '${lesson['title']} · ${lesson['date']} ${lesson['hour'] ?? ''} · ${lesson['durationMinutes'] ?? '—'} min'),
                          Wrap(spacing: 8, children: [
                            TextButton(
                                onPressed: _busy ||
                                        booking['enabled'] != true ||
                                        booking['allowRescheduling'] != true ||
                                        eligibility['change'] != true
                                    ? null
                                    : () => _request('rescheduling',
                                        lesson: lesson),
                                child: const Text('Request Change')),
                            TextButton(
                                onPressed: _busy ||
                                        booking['enabled'] != true ||
                                        booking['allowCancellation'] != true ||
                                        eligibility['cancel'] != true
                                    ? null
                                    : () => _request('cancellation',
                                        lesson: lesson),
                                child: const Text('Request Cancellation')),
                          ]),
                          if (booking['enabled'] == true)
                            Text(
                                'Change notice: ${booking['reschedulingNoticeHours']} hours · Cancellation notice: ${booking['cancellationNoticeHours']} hours'),
                          if (booking['enabled'] == true &&
                              eligibility['change'] != true &&
                              booking['allowRescheduling'] == true)
                            Text(
                                'Change requests close ${booking['reschedulingNoticeHours']} hours before the original lesson.'),
                          if (booking['enabled'] == true &&
                              eligibility['cancel'] != true &&
                              booking['allowCancellation'] == true)
                            Text(
                                'Cancellation requests close ${booking['cancellationNoticeHours']} hours before the original lesson.'),
                          if (booking['enabled'] == true &&
                              booking['allowRescheduling'] != true)
                            const Text(
                                'Your teacher has turned off change requests.'),
                          if (booking['enabled'] == true &&
                              booking['allowCancellation'] != true)
                            const Text(
                                'Your teacher has turned off cancellation requests.'),
                        ])));
          }),
      ],
      if (_tab != 0)
        FutureBuilder<List<Map<String, dynamic>>>(
            future: _requests,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return Text('Could not load requests: ${snapshot.error}');
              }
              if (!snapshot.hasData) {
                return const CircularProgressIndicator();
              }
              final rows = snapshot.data!
                  .where((r) => _tab == 1
                      ? r['status'] == 'pending'
                      : r['status'] != 'pending')
                  .toList();
              if (rows.isEmpty) {
                return Text(
                    _tab == 1 ? 'No pending requests.' : 'No request history.');
              }
              return Column(children: [
                for (final r in rows)
                  Card(
                      child: ListTile(
                    title: Text('${r['type']} · ${r['status']}'),
                    subtitle: Text(
                        'Requested: ${_time(r['requestedDate'], r['requestedMinute'])}\nOriginal: ${r['originalDate'] ?? '—'} ${r['originalHour'] ?? ''}\nSubmitted: ${r['submittedAt']}\n${r['message'] ?? ''}${'${r['decisionReason'] ?? ''}'.isEmpty ? '' : '\nTeacher: ${r['decisionReason']}'}${r['status'] == 'pending' && r['lessonId'] != null ? '\nOriginal lesson remains confirmed until approval.' : ''}'),
                    isThreeLine: true,
                    trailing: r['status'] == 'pending'
                        ? TextButton(
                            onPressed: _busy
                                ? null
                                : () => _run(() =>
                                    widget.service.withdraw(r['id'] as String)),
                            child: const Text('Withdraw'))
                        : null,
                  ))
              ]);
            }),
      if (_tab == 2) ...[
        const SizedBox(height: 12),
        Text('Previous lessons',
            style: Theme.of(context).textTheme.titleMedium),
        if (historyLessons.isEmpty) const Text('No previous lessons.'),
        for (final lesson in historyLessons)
          Card(
              child: ListTile(
            title: Text('${lesson['title']}'),
            subtitle: Text(
                '${lesson['date'] ?? 'Date unavailable'} ${lesson['hour'] ?? ''} · ${lesson['status']}'),
          )),
      ],
    ]);
  }
}
