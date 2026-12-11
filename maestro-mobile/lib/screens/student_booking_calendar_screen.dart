import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../models/calendar_availability.dart' show clockLabel;
import '../services/booking_service.dart';
import '../theme/maestro_theme.dart';

enum BookingCalendarView { day, week, month }

/// Interactive booking calendar for a self-booking student. The schedule is
/// an anonymized server projection: only Available / Busy / Unavailable and
/// the student's own requests and lessons. Times are the teacher's wall time.
class StudentBookingCalendarScreen extends StatefulWidget {
  const StudentBookingCalendarScreen(
      {super.key,
      required this.service,
      required this.teacherId,
      required this.studentId,
      this.initialDate});

  final BookingService service;
  final String teacherId;
  final String studentId;
  final DateTime? initialDate;

  @override
  State<StudentBookingCalendarScreen> createState() =>
      _StudentBookingCalendarScreenState();
}

class _StudentBookingCalendarScreenState
    extends State<StudentBookingCalendarScreen> {
  BookingCalendarView _view = BookingCalendarView.week;
  late DateTime _anchor =
      DateUtils.dateOnly(widget.initialDate ?? DateTime.now());
  DateTime? _today;
  late Future<BookingCalendar> _future = _load();
  bool _changed = false;

  static DateTime _addDays(DateTime date, int days) =>
      DateTime(date.year, date.month, date.day + days);
  static DateTime _monday(DateTime date) => _addDays(date, 1 - date.weekday);

  DateTime get _rangeStart => switch (_view) {
        BookingCalendarView.day => _anchor,
        BookingCalendarView.week => _monday(_anchor),
        BookingCalendarView.month =>
          _monday(DateTime(_anchor.year, _anchor.month, 1)),
      };

  int get _rangeDays => switch (_view) {
        BookingCalendarView.day => 1,
        BookingCalendarView.week => 7,
        BookingCalendarView.month => 42,
      };

  DateTime get _todayOrNow => _today ?? DateUtils.dateOnly(DateTime.now());

  Future<BookingCalendar> _load() async {
    final calendar = await widget.service
        .calendar(widget.teacherId, widget.studentId, _rangeStart, _rangeDays);
    _today = calendar.today;
    return calendar;
  }

  void _reload() => setState(() {
        _future = _load();
      });

  DateTime _shifted(int direction) => switch (_view) {
        BookingCalendarView.day => _addDays(_anchor, direction),
        BookingCalendarView.week => _addDays(_anchor, 7 * direction),
        BookingCalendarView.month =>
          DateTime(_anchor.year, _anchor.month + direction, 1),
      };

  bool get _canGoBack {
    final previous = _shifted(-1);
    final end = switch (_view) {
      BookingCalendarView.day => previous,
      BookingCalendarView.week => _addDays(_monday(previous), 6),
      BookingCalendarView.month =>
        DateTime(previous.year, previous.month + 1, 0),
    };
    return !end.isBefore(_todayOrNow);
  }

  bool get _canGoForward => !_shifted(1).isAfter(_addDays(_todayOrNow, 180));

  void _move(int direction) {
    setState(() {
      _anchor = _shifted(direction);
      _future = _load();
    });
  }

  void _goToday() => setState(() {
        _anchor = _todayOrNow;
        _future = _load();
      });

  void _setView(BookingCalendarView view, {DateTime? anchor}) => setState(() {
        _view = view;
        if (anchor != null) _anchor = anchor;
        _future = _load();
      });

  String get _periodLabel => switch (_view) {
        BookingCalendarView.day => DateFormat.yMMMMEEEEd().format(_anchor),
        BookingCalendarView.week =>
          '${DateFormat.yMMMd().format(_rangeStart)} – ${DateFormat.yMMMd().format(_addDays(_rangeStart, 6))}',
        BookingCalendarView.month => DateFormat.yMMMM().format(_anchor),
      };

  Future<void> _select(BookingCalendar calendar, BookingSlot slot) async {
    final result = await showDialog<BookingRequestResult>(
        context: context,
        barrierDismissible: false,
        builder: (_) => BookingRequestDialog(
            service: widget.service,
            teacherId: widget.teacherId,
            studentId: widget.studentId,
            calendar: calendar,
            slot: slot));
    if (!mounted) return;
    if (result == null) {
      // The dialog may have found the time taken; show the current schedule.
      _reload();
      return;
    }
    _changed = true;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content:
            Text('Booking request sent. Status: Pending teacher approval.')));
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_changed);
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Book a Lesson'), actions: [
          IconButton(
              tooltip: 'Refresh',
              onPressed: _reload,
              icon: const Icon(Icons.refresh)),
        ]),
        body: SafeArea(
          child: FutureBuilder<BookingCalendar>(
            future: _future,
            builder: (context, snapshot) {
              final calendar = snapshot.data;
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (calendar != null) _Header(calendar: calendar),
                  const SizedBox(height: 12),
                  _Controls(
                    view: _view,
                    label: _periodLabel,
                    onView: _setView,
                    onPrevious: _canGoBack ? () => _move(-1) : null,
                    onNext: _canGoForward ? () => _move(1) : null,
                    onToday: _goToday,
                  ),
                  const SizedBox(height: 8),
                  const BookingLegend(),
                  const SizedBox(height: 12),
                  if (snapshot.connectionState != ConnectionState.done)
                    const Padding(
                        padding: EdgeInsets.all(32),
                        child: Center(
                            child: CircularProgressIndicator(
                                semanticsLabel: 'Loading schedule')))
                  else if (snapshot.hasError)
                    _ErrorState(
                        message: bookingErrorMessage(snapshot.error!),
                        onRetry: _reload)
                  else ...[
                    if (!calendar!.allowBooking)
                      const _Notice(
                          'Your teacher is not accepting new lesson requests right now.')
                    else if (calendar.slots.isEmpty)
                      _Notice(
                          'No available times in this period. Try the next ${_view.name}. Requests need at least ${calendar.bookingNoticeHours} hours notice.'),
                    if (_view == BookingCalendarView.month)
                      _MonthGrid(
                          calendar: calendar,
                          month: _anchor,
                          start: _rangeStart,
                          onDay: (day) =>
                              _setView(BookingCalendarView.day, anchor: day))
                    else
                      BookingTimeGrid(
                          calendar: calendar,
                          days: [
                            for (var i = 0; i < _rangeDays; i++)
                              _addDays(_rangeStart, i)
                          ],
                          today: _todayOrNow,
                          onSelect: (slot) => _select(calendar, slot)),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Readable message for booking RPC errors; never hides the original cause.
String bookingErrorMessage(Object error) {
  final text = error is PostgrestException ? error.message : '$error';
  if (text.contains('Slot is unavailable')) {
    return 'This time is no longer available or is inside the booking notice period. Please choose another time.';
  }
  if (text.contains('Booking access denied')) {
    return 'Self-booking is not enabled for your account with this teacher.';
  }
  if (text.contains('request type is disabled')) {
    return 'Your teacher is not accepting new lesson requests.';
  }
  if (text.contains('Invalid calendar range') ||
      text.contains('Invalid booking week')) {
    return 'This period cannot be booked.';
  }
  return text;
}

class _Header extends StatelessWidget {
  const _Header({required this.calendar});
  final BookingCalendar calendar;

  @override
  Widget build(BuildContext context) {
    final details = [
      if (calendar.instrument != null) calendar.instrument!,
      '${calendar.durationMinutes} min lessons',
      'At least ${calendar.bookingNoticeHours} h notice',
    ].join(' · ');
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(calendar.teacherName,
          style: Theme.of(context)
              .textTheme
              .titleLarge
              ?.copyWith(fontWeight: FontWeight.w800)),
      const SizedBox(height: 4),
      Text(details),
      const SizedBox(height: 2),
      Text('Times shown in ${calendar.timezone} (your teacher\'s timezone)',
          style: const TextStyle(color: MaestroColors.muted)),
      const SizedBox(height: 2),
      const Text('Choose a green time. Your teacher approves each request.',
          style: TextStyle(color: MaestroColors.muted)),
    ]);
  }
}

class _Controls extends StatelessWidget {
  const _Controls(
      {required this.view,
      required this.label,
      required this.onView,
      required this.onPrevious,
      required this.onNext,
      required this.onToday});
  final BookingCalendarView view;
  final String label;
  final void Function(BookingCalendarView) onView;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final VoidCallback onToday;

  @override
  Widget build(BuildContext context) => Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SegmentedButton<BookingCalendarView>(
            segments: const [
              ButtonSegment(value: BookingCalendarView.day, label: Text('Day')),
              ButtonSegment(
                  value: BookingCalendarView.week, label: Text('Week')),
              ButtonSegment(
                  value: BookingCalendarView.month, label: Text('Month')),
            ],
            selected: {view},
            showSelectedIcon: false,
            onSelectionChanged: (value) => onView(value.first),
          ),
          IconButton.filledTonal(
              tooltip: 'Previous',
              onPressed: onPrevious,
              icon: const Icon(Icons.chevron_left)),
          OutlinedButton(onPressed: onToday, child: const Text('Today')),
          IconButton.filledTonal(
              tooltip: 'Next',
              onPressed: onNext,
              icon: const Icon(Icons.chevron_right)),
          Text(label, style: const TextStyle(fontWeight: FontWeight.w800)),
        ],
      );
}

({Color fill, Color text, Color border}) bookingColors(
        BookingCellState state) =>
    switch (state) {
      BookingCellState.available => (
          fill: MaestroColors.successBg,
          text: MaestroColors.successText,
          border: MaestroColors.success
        ),
      BookingCellState.busy => (
          fill: MaestroColors.dangerBg,
          text: MaestroColors.dangerText,
          border: MaestroColors.error
        ),
      BookingCellState.pending => (
          fill: MaestroColors.warningBg,
          text: MaestroColors.warningText,
          border: MaestroAccents.orange
        ),
      BookingCellState.confirmed => (
          fill: MaestroColors.subtleBlue,
          text: MaestroColors.primaryHover,
          border: MaestroColors.primary
        ),
      BookingCellState.unavailable => (
          fill: MaestroColors.neutralBg,
          text: MaestroColors.muted,
          border: MaestroColors.border
        ),
    };

class BookingLegend extends StatelessWidget {
  const BookingLegend({super.key});

  @override
  Widget build(BuildContext context) =>
      Wrap(spacing: 12, runSpacing: 6, children: [
        for (final state in [
          BookingCellState.available,
          BookingCellState.busy,
          BookingCellState.unavailable,
          BookingCellState.pending,
          BookingCellState.confirmed,
        ])
          Row(mainAxisSize: MainAxisSize.min, children: [
            Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                    color: bookingColors(state).fill,
                    border: Border.all(color: bookingColors(state).border),
                    borderRadius: BorderRadius.circular(3))),
            const SizedBox(width: 4),
            Text(state.label, style: Theme.of(context).textTheme.bodySmall),
          ]),
      ]);
}

class _Notice extends StatelessWidget {
  const _Notice(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
          child: ListTile(
              leading: const Icon(Icons.info_outline), title: Text(text))));
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;
  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.all(24),
      child: Column(children: [
        Text('Could not load the schedule: $message',
            textAlign: TextAlign.center,
            style: TextStyle(color: Theme.of(context).colorScheme.error)),
        const SizedBox(height: 8),
        OutlinedButton(onPressed: onRetry, child: const Text('Retry')),
      ]));
}

/// Day and week time grid. Each 15-minute row of a green range is a button;
/// tapping it selects the bookable lesson that starts there (or the latest
/// one covering it). Other states are not interactive.
class BookingTimeGrid extends StatelessWidget {
  const BookingTimeGrid(
      {super.key,
      required this.calendar,
      required this.days,
      required this.today,
      required this.onSelect});
  final BookingCalendar calendar;
  final List<DateTime> days;
  final DateTime today;
  final void Function(BookingSlot) onSelect;

  static const hourHeight = 60.0;
  static const gutter = 52.0;

  @override
  Widget build(BuildContext context) {
    final (startMinute, endMinute) = calendar.visibleMinutes();
    final height = (endMinute - startMinute) / 60 * hourHeight;
    return LayoutBuilder(builder: (context, constraints) {
      final available = constraints.maxWidth - gutter;
      final columnWidth = days.length == 1
          ? available
          : (available / days.length).clamp(104.0, 220.0);
      final grid = Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
            width: gutter,
            child: Column(children: [
              const SizedBox(height: 44),
              SizedBox(
                  height: height,
                  child: Stack(children: [
                    for (var m = startMinute; m < endMinute; m += 60)
                      Positioned(
                          top: (m - startMinute) / 60 * hourHeight,
                          left: 0,
                          right: 6,
                          child: Text(clockLabel(m),
                              textAlign: TextAlign.right,
                              style: Theme.of(context).textTheme.bodySmall)),
                  ])),
            ])),
        for (final day in days)
          SizedBox(
              width: columnWidth.toDouble(),
              child: _DayColumn(
                  day: day,
                  today: DateUtils.isSameDay(day, today),
                  calendar: calendar,
                  startMinute: startMinute,
                  endMinute: endMinute,
                  onSelect: onSelect)),
      ]);
      final width = gutter + columnWidth * days.length;
      return width > constraints.maxWidth + 0.5
          ? SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(width: width.toDouble(), child: grid))
          : grid;
    });
  }
}

class _DayColumn extends StatelessWidget {
  const _DayColumn(
      {required this.day,
      required this.today,
      required this.calendar,
      required this.startMinute,
      required this.endMinute,
      required this.onSelect});
  final DateTime day;
  final bool today;
  final BookingCalendar calendar;
  final int startMinute;
  final int endMinute;
  final void Function(BookingSlot) onSelect;

  double _y(int minute) =>
      (minute - startMinute) / 60 * BookingTimeGrid.hourHeight;

  @override
  Widget build(BuildContext context) {
    final height = _y(endMinute);
    final blocks = calendar
        .blocksOn(day)
        .where((b) => b.end > startMinute && b.start < endMinute)
        .toList();
    final dayLabel = DateFormat.MMMEd().format(day);
    return Column(children: [
      SizedBox(
          height: 44,
          child: Center(
              child: Text(DateFormat('EEE d').format(day),
                  style: TextStyle(
                      fontWeight: FontWeight.w800,
                      color: today ? MaestroColors.primary : null)))),
      Container(
        height: height,
        margin: const EdgeInsets.symmetric(horizontal: 2),
        decoration: BoxDecoration(
            color: MaestroColors.neutralBg,
            border: Border.all(color: MaestroColors.border),
            borderRadius: BorderRadius.circular(6)),
        child: Stack(clipBehavior: Clip.hardEdge, children: [
          for (var m = startMinute + 60; m < endMinute; m += 60)
            Positioned(
                top: _y(m),
                left: 0,
                right: 0,
                child: const Divider(height: 1, color: MaestroColors.border)),
          for (final block in blocks)
            if (block.state == BookingCellState.available)
              for (var m = block.start.clamp(startMinute, endMinute);
                  m < block.end.clamp(startMinute, endMinute);
                  m += 15)
                Positioned(
                    top: _y(m),
                    height: BookingTimeGrid.hourHeight / 4,
                    left: 0,
                    right: 0,
                    child: _AvailableCell(
                        minute: m,
                        first: m == block.start,
                        label: '$dayLabel ${clockLabel(m)}',
                        onTap: () {
                          final slot = calendar.slotAt(day, m);
                          if (slot != null) onSelect(slot);
                        }))
            else if (block.state != BookingCellState.unavailable)
              Positioned(
                  top: _y(block.start.clamp(startMinute, endMinute)),
                  height: _y(block.end.clamp(startMinute, endMinute)) -
                      _y(block.start.clamp(startMinute, endMinute)),
                  left: 0,
                  right: 0,
                  child: _StateBlock(
                      block: block,
                      label:
                          '${block.state.label}, $dayLabel ${clockLabel(block.start)} to ${clockLabel(block.end)}')),
        ]),
      ),
    ]);
  }
}

class _AvailableCell extends StatelessWidget {
  const _AvailableCell(
      {required this.minute,
      required this.first,
      required this.label,
      required this.onTap});
  final int minute;
  final bool first;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = bookingColors(BookingCellState.available);
    return Semantics(
      container: true,
      button: true,
      label: 'Available, $label. Request this time.',
      excludeSemantics: true,
      child: Material(
        color: colors.fill,
        child: InkWell(
          key: ValueKey('booking-slot-${clockLabel(minute)}'),
          onTap: onTap,
          hoverColor: MaestroColors.success.withValues(alpha: .25),
          child: Container(
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.symmetric(horizontal: 4),
            decoration: BoxDecoration(
                border: Border(
                    left: BorderSide(color: colors.border, width: 3),
                    top: first
                        ? BorderSide(color: colors.border)
                        : BorderSide.none)),
            child: minute % 60 == 0 || first
                ? Text(clockLabel(minute),
                    overflow: TextOverflow.clip,
                    maxLines: 1,
                    style: TextStyle(
                        fontSize: 10,
                        height: 1,
                        color: colors.text,
                        fontWeight: FontWeight.w700))
                : null,
          ),
        ),
      ),
    );
  }
}

class _StateBlock extends StatelessWidget {
  const _StateBlock({required this.block, required this.label});
  final BookingBlock block;
  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = bookingColors(block.state);
    return Semantics(
      container: true,
      label: label,
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
            color: colors.fill,
            border: Border(left: BorderSide(color: colors.border, width: 3))),
        child: Text(
            block.state == BookingCellState.busy ? 'Busy' : block.state.label,
            overflow: TextOverflow.clip,
            maxLines: 2,
            style: TextStyle(
                fontSize: 11, color: colors.text, fontWeight: FontWeight.w700)),
      ),
    );
  }
}

class _MonthGrid extends StatelessWidget {
  const _MonthGrid(
      {required this.calendar,
      required this.month,
      required this.start,
      required this.onDay});
  final BookingCalendar calendar;
  final DateTime month;
  final DateTime start;
  final void Function(DateTime) onDay;

  @override
  Widget build(BuildContext context) {
    final names = [
      for (var i = 0; i < 7; i++)
        DateFormat.E().format(DateTime(2024, 1, 1 + i)) // a Monday
    ];
    return Column(children: [
      Row(children: [
        for (final name in names)
          Expanded(
              child: Center(
                  child: Text(name,
                      style: const TextStyle(fontWeight: FontWeight.w800))))
      ]),
      const SizedBox(height: 4),
      for (var week = 0; week < 6; week++)
        Row(children: [
          for (var d = 0; d < 7; d++)
            Expanded(
                child: _MonthDay(
                    day: DateTime(
                        start.year, start.month, start.day + week * 7 + d),
                    inMonth: DateTime(start.year, start.month,
                                start.day + week * 7 + d)
                            .month ==
                        month.month,
                    calendar: calendar,
                    onTap: onDay)),
        ]),
    ]);
  }
}

class _MonthDay extends StatelessWidget {
  const _MonthDay(
      {required this.day,
      required this.inMonth,
      required this.calendar,
      required this.onTap});
  final DateTime day;
  final bool inMonth;
  final BookingCalendar calendar;
  final void Function(DateTime) onTap;

  @override
  Widget build(BuildContext context) {
    final slots = calendar.slotsOn(day).length;
    final blocks = calendar.blocksOn(day);
    final pending = blocks.any((b) => b.state == BookingCellState.pending);
    final confirmed = blocks.any((b) => b.state == BookingCellState.confirmed);
    final busy = blocks.any((b) => b.state == BookingCellState.busy);
    final today = DateUtils.isSameDay(day, calendar.today);
    final parts = [
      if (slots > 0) '$slots available start times',
      if (pending) 'your pending request',
      if (confirmed) 'your lesson',
      if (slots == 0 && busy) 'busy',
      if (slots == 0 && !pending && !confirmed && !busy) 'unavailable',
    ];
    Widget badge(BookingCellState state, String text) => Container(
        margin: const EdgeInsets.only(top: 2),
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
        decoration: BoxDecoration(
            color: bookingColors(state).fill,
            borderRadius: BorderRadius.circular(4)),
        child: Text(text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10, color: bookingColors(state).text)));
    return Semantics(
      container: true,
      button: true,
      label:
          '${DateFormat.yMMMMEEEEd().format(day)}: ${parts.join(', ')}. Open day.',
      excludeSemantics: true,
      child: InkWell(
        onTap: () => onTap(day),
        child: Container(
          height: 84,
          margin: const EdgeInsets.all(1),
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
              color: slots > 0
                  ? MaestroColors.successBg.withValues(alpha: .5)
                  : MaestroColors.neutralBg.withValues(alpha: inMonth ? 1 : .4),
              border: Border.all(
                  color: today ? MaestroColors.primary : MaestroColors.border),
              borderRadius: BorderRadius.circular(6)),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${day.day}',
                style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: inMonth ? null : MaestroColors.muted)),
            if (slots > 0) badge(BookingCellState.available, '$slots open'),
            if (pending) badge(BookingCellState.pending, 'Pending'),
            if (confirmed) badge(BookingCellState.confirmed, 'Lesson'),
          ]),
        ),
      ),
    );
  }
}

/// Request confirmation. A client key created once per dialog makes repeated
/// clicks and retries after network errors return the same request.
class BookingRequestDialog extends StatefulWidget {
  const BookingRequestDialog(
      {super.key,
      required this.service,
      required this.teacherId,
      required this.studentId,
      required this.calendar,
      required this.slot});
  final BookingService service;
  final String teacherId;
  final String studentId;
  final BookingCalendar calendar;
  final BookingSlot slot;

  @override
  State<BookingRequestDialog> createState() => _BookingRequestDialogState();
}

class _BookingRequestDialogState extends State<BookingRequestDialog> {
  final _message = TextEditingController();
  final _clientKey = const Uuid().v4();
  bool _sending = false;
  String? _error;
  bool _slotGone = false;

  @override
  void dispose() {
    _message.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_sending) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      final result = await widget.service.requestBooking(widget.teacherId,
          widget.studentId, widget.slot, _message.text.trim(), _clientKey);
      if (mounted) Navigator.of(context).pop(result);
    } catch (error) {
      if (!mounted) return;
      final message = bookingErrorMessage(error);
      setState(() {
        _sending = false;
        _error = message;
        _slotGone = '$error'.contains('Slot is unavailable');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final slot = widget.slot;
    final calendar = widget.calendar;
    Widget line(String label, String value) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
              width: 96,
              child: Text(label,
                  style: const TextStyle(color: MaestroColors.muted))),
          Expanded(
              child: Text(value,
                  style: const TextStyle(fontWeight: FontWeight.w700))),
        ]));
    return AlertDialog(
      title: const Text('Request a Lesson'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                line('Teacher', calendar.teacherName),
                line('Date', DateFormat.yMMMMEEEEd().format(slot.date)),
                line('Start', clockLabel(slot.startMinute)),
                line('End', clockLabel(slot.endMinute)),
                line('Duration', '${slot.durationMinutes} minutes'),
                if (calendar.instrument != null)
                  line('Instrument', calendar.instrument!),
                line('Timezone', calendar.timezone),
                const SizedBox(height: 8),
                TextField(
                    key: const Key('booking-message'),
                    controller: _message,
                    enabled: !_sending,
                    maxLines: 3,
                    maxLength: 2000,
                    decoration: const InputDecoration(
                        labelText: 'Message to your teacher (optional)')),
                const Text(
                    'This sends a request. The lesson is confirmed only after your teacher approves it.',
                    style: TextStyle(color: MaestroColors.muted)),
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  Text(_error!,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
                ],
              ]),
        ),
      ),
      actions: [
        TextButton(
            onPressed: _sending ? null : () => Navigator.of(context).pop(),
            child: Text(_slotGone ? 'Choose another time' : 'Cancel')),
        FilledButton(
            onPressed: _sending || _slotGone ? null : _send,
            child: _sending
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Send Booking Request')),
      ],
    );
  }
}
