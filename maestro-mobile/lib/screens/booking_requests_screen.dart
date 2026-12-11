import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../services/booking_service.dart';

class BookingRequestsScreen extends StatefulWidget {
  const BookingRequestsScreen(
      {super.key,
      required this.service,
      required this.teacherId,
      this.onChanged});
  final BookingService service;
  final String teacherId;
  final VoidCallback? onChanged;
  @override
  State<BookingRequestsScreen> createState() => _BookingRequestsScreenState();
}

class _BookingRequestsScreenState extends State<BookingRequestsScreen> {
  late Future<List<Map<String, dynamic>>> _future =
      widget.service.requests(widget.teacherId);
  bool _busy = false;
  String? _error;

  Future<void> _decide(String id, bool approve) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final status =
          await decideBookingRequest(context, widget.service, id, approve);
      if (status == null) return;
      widget.onChanged?.call();
      if (mounted) {
        final next = widget.service.requests(widget.teacherId);
        setState(() {
          _future = next;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _requested(Map<String, dynamic> r) {
    if (r['requestedDate'] == null) return '—';
    final minute = r['requestedMinute'] as int;
    return '${DateFormat.yMMMd().format(DateTime.parse('${r['requestedDate']}'))} · ${TimeOfDay(hour: minute ~/ 60, minute: minute % 60).format(context)}';
  }

  @override
  Widget build(BuildContext context) => SafeArea(
          child: ListView(padding: const EdgeInsets.all(20), children: [
        Row(children: [
          Expanded(
              child: Text('Booking Requests',
                  style: Theme.of(context).textTheme.headlineSmall)),
          IconButton(
              onPressed: () => setState(
                  () => _future = widget.service.requests(widget.teacherId)),
              icon: const Icon(Icons.refresh),
              tooltip: 'Refresh')
        ]),
        if (_error != null)
          Text(_error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error)),
        FutureBuilder<List<Map<String, dynamic>>>(
            future: _future,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return Text('Could not load requests: ${snapshot.error}');
              }
              if (!snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.data!.isEmpty) {
                return const Text('No booking requests.');
              }
              return Column(children: [
                for (final r in snapshot.data!)
                  Card(
                      child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                    '${r['studentName']} · ${r['type']} · ${r['status']}',
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium),
                                Text(
                                    'Original: ${r['originalDate'] ?? '—'} ${r['originalHour'] ?? ''}'),
                                Text('Requested: ${_requested(r)}'),
                                Text(
                                    'Duration: ${r['durationMinutes']} min · Price: ${r['price']} ${r['currency']}'),
                                Text('Submitted: ${r['submittedAt']}'),
                                if ('${r['message'] ?? ''}'.isNotEmpty)
                                  Text('Message: ${r['message']}'),
                                if ('${r['decisionReason'] ?? ''}'.isNotEmpty)
                                  Text('Reason: ${r['decisionReason']}'),
                                if (r['status'] == 'impossible')
                                  const Text(
                                      'The requested time was no longer available.'),
                                if (r['status'] == 'pending')
                                  Wrap(spacing: 8, children: [
                                    FilledButton(
                                        onPressed: _busy
                                            ? null
                                            : () => _decide(
                                                r['id'] as String, true),
                                        child: const Text('Approve')),
                                    OutlinedButton(
                                        onPressed: _busy
                                            ? null
                                            : () => _decide(
                                                r['id'] as String, false),
                                        child: const Text('Reject')),
                                  ]),
                              ])))
              ]);
            }),
      ]));
}

/// Shared by the Booking Requests screen and booking messages in the chat.
/// Declining asks for an optional reason. Returns the resulting status, or
/// null when the teacher cancels the decline dialog. Shows the outcome.
Future<String?> decideBookingRequest(BuildContext context,
    BookingService service, String requestId, bool approve) async {
  String? reason;
  if (!approve) {
    final answer = await showDialog<String>(
        context: context, builder: (_) => const _RejectReasonDialog());
    if (answer == null) return null;
    reason = answer;
  }
  final status = await service.decide(requestId, approve,
      reason: reason?.isEmpty ?? true ? null : reason);
  if (context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text(switch (status) {
      'approved' => 'Request approved. The calendar was updated.',
      'rejected' => 'Request rejected.',
      'impossible' =>
        'This time is no longer available, so the request could not be approved.',
      _ => 'Request status: $status',
    })));
  }
  return status;
}

/// Owns its text controller so it is disposed only after the dialog closes.
class _RejectReasonDialog extends StatefulWidget {
  const _RejectReasonDialog();
  @override
  State<_RejectReasonDialog> createState() => _RejectReasonDialogState();
}

class _RejectReasonDialogState extends State<_RejectReasonDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Reject Request'),
        content: TextField(
            key: const Key('decline-reason'),
            controller: _controller,
            maxLines: 3,
            maxLength: 1000,
            decoration: const InputDecoration(
                labelText: 'Reason for the student (optional)')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Back')),
          FilledButton(
              onPressed: () => Navigator.pop(context, _controller.text.trim()),
              child: const Text('Reject')),
        ],
      );
}
