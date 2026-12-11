import 'package:flutter/material.dart';
import '../services/booking_service.dart';

class BookingSettingsCard extends StatefulWidget {
  const BookingSettingsCard({super.key, required this.service});
  final BookingService service;
  @override
  State<BookingSettingsCard> createState() => _BookingSettingsCardState();
}

class _BookingSettingsCardState extends State<BookingSettingsCard> {
  late Future<Map<String, dynamic>> _future = widget.service.teacherSettings();
  bool _saving = false;
  String? _error;

  Future<void> _edit(Map<String, dynamic> current) async {
    final values = Map<String, dynamic>.from(current);
    final booking =
        TextEditingController(text: '${values['booking_notice_hours']}');
    final change =
        TextEditingController(text: '${values['rescheduling_notice_hours']}');
    final cancel =
        TextEditingController(text: '${values['cancellation_notice_hours']}');
    final result = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (context) => StatefulBuilder(
            builder: (context, update) => AlertDialog(
                  title: const Text('Student Self-Booking'),
                  content: SizedBox(
                      width: 460,
                      child: SingleChildScrollView(
                          child:
                              Column(mainAxisSize: MainAxisSize.min, children: [
                        SwitchListTile(
                            title: const Text('Enable for permitted students'),
                            value: values['enabled'] == true,
                            onChanged: (v) =>
                                update(() => values['enabled'] = v)),
                        SwitchListTile(
                            title: const Text('Allow new lesson requests'),
                            value: values['allow_booking'] == true,
                            onChanged: (v) =>
                                update(() => values['allow_booking'] = v)),
                        SwitchListTile(
                            title: const Text('Allow rescheduling requests'),
                            value: values['allow_rescheduling'] == true,
                            onChanged: (v) =>
                                update(() => values['allow_rescheduling'] = v)),
                        SwitchListTile(
                            title: const Text('Allow cancellation requests'),
                            value: values['allow_cancellation'] == true,
                            onChanged: (v) =>
                                update(() => values['allow_cancellation'] = v)),
                        TextField(
                            controller: booking,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                                labelText: 'New booking notice (hours)')),
                        TextField(
                            controller: change,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                                labelText: 'Rescheduling notice (hours)')),
                        TextField(
                            controller: cancel,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                                labelText: 'Cancellation notice (hours)')),
                        const SizedBox(height: 8),
                        const Text(
                            'Each student also needs Student Self-Booking enabled in their Student Access profile.'),
                      ]))),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Cancel')),
                    FilledButton(
                        onPressed: () {
                          final hours = [
                            int.tryParse(booking.text),
                            int.tryParse(change.text),
                            int.tryParse(cancel.text)
                          ];
                          if (hours.any((n) => n == null || n < 0 || n > 720)) {
                            return;
                          }
                          Navigator.pop(context, {
                            'enabled': values['enabled'],
                            'allowBooking': values['allow_booking'],
                            'allowRescheduling': values['allow_rescheduling'],
                            'allowCancellation': values['allow_cancellation'],
                            'bookingNoticeHours': hours[0],
                            'reschedulingNoticeHours': hours[1],
                            'cancellationNoticeHours': hours[2],
                          });
                        },
                        child: const Text('Save'))
                  ],
                )));
    booking.dispose();
    change.dispose();
    cancel.dispose();
    if (result == null) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.service.saveTeacherSettings(result);
      if (mounted) {
        final next = widget.service.teacherSettings();
        setState(() {
          _future = next;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Map<String, dynamic>>(
      future: _future,
      builder: (context, snapshot) => Card(
          child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Student Self-Booking Settings',
                        style: Theme.of(context).textTheme.titleLarge),
                    if (snapshot.hasError)
                      Text('Could not load: ${snapshot.error}'),
                    if (!snapshot.hasData && !snapshot.hasError)
                      const CircularProgressIndicator(),
                    if (snapshot.hasData) ...[
                      Text(snapshot.data!['enabled'] == true
                          ? 'Enabled for permitted students'
                          : 'Disabled'),
                      Text(
                          'Booking ${snapshot.data!['booking_notice_hours']}h · Rescheduling ${snapshot.data!['rescheduling_notice_hours']}h · Cancellation ${snapshot.data!['cancellation_notice_hours']}h'),
                      FilledButton(
                          onPressed:
                              _saving ? null : () => _edit(snapshot.data!),
                          child: const Text('Configure')),
                    ],
                    if (_error != null)
                      Text(_error!,
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.error)),
                  ]))));
}
