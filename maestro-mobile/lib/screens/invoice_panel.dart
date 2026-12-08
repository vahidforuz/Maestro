import 'package:file_selector/file_selector.dart' show getSaveLocation;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';

import '../models/student.dart';
import '../services/invoice_service.dart';

String invoiceMoney(Object? cents, String currency) {
  final value = cents is num ? cents.toInt() : int.tryParse('$cents') ?? 0;
  final sign = value < 0 ? '-' : '';
  final absolute = value.abs();
  return '$sign${absolute ~/ 100}.${(absolute % 100).toString().padLeft(2, '0')} $currency';
}

class StudentInvoiceHistory extends StatefulWidget {
  const StudentInvoiceHistory(
      {super.key, required this.service, required this.studentAppId});
  final InvoiceService service;
  final int studentAppId;

  @override
  State<StudentInvoiceHistory> createState() => _StudentInvoiceHistoryState();
}

class _StudentInvoiceHistoryState extends State<StudentInvoiceHistory> {
  late Future<String> studentId = widget.service.studentId(widget.studentAppId);

  @override
  void didUpdateWidget(covariant StudentInvoiceHistory oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.studentAppId != widget.studentAppId) {
      studentId = widget.service.studentId(widget.studentAppId);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String>(
      future: studentId,
      builder: (context, snapshot) => snapshot.hasData
          ? InvoicePanel(service: widget.service, studentId: snapshot.data)
          : const SizedBox.shrink());
}

class InvoicePanel extends StatefulWidget {
  const InvoicePanel(
      {super.key,
      required this.service,
      this.students,
      this.teacher = false,
      this.currency,
      this.teacherId,
      this.studentId,
      this.onRecordPayment});

  final InvoiceService service;
  final List<Student>? students;
  final bool teacher;
  final String? currency;
  final String? teacherId;
  final String? studentId;
  final Future<void> Function()? onRecordPayment;

  @override
  State<InvoicePanel> createState() => _InvoicePanelState();
}

class _InvoicePanelState extends State<InvoicePanel> {
  late Future<List<Map<String, dynamic>>> future = _load();
  Future<Map<String, dynamic>>? overview;
  Future<List<Map<String, dynamic>>>? notifications;
  int page = 0;
  String status = 'all';
  String? selectedStudent;
  int? selectedStudentAppId;
  DateTimeRange? issueRange;
  DateTimeRange? periodRange;

  Future<List<Map<String, dynamic>>> _load() async {
    final teacherId =
        widget.teacher ? await widget.service.teacherId() : widget.teacherId;
    return widget.service.list(
        teacherId: teacherId,
        studentId: selectedStudent ?? widget.studentId,
        status: status,
        issueFrom: issueRange?.start,
        issueTo: issueRange?.end,
        periodFrom: periodRange?.start,
        periodTo: periodRange?.end,
        offset: page * 25);
  }

  @override
  void initState() {
    super.initState();
    if (widget.teacher) overview = widget.service.overview();
    if (!widget.teacher) notifications = widget.service.notifications();
  }

  @override
  void didUpdateWidget(covariant InvoicePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.studentId != widget.studentId ||
        oldWidget.teacherId != widget.teacherId) {
      page = 0;
      future = _load();
    }
  }

  void _refresh() => setState(() {
        future = _load();
        if (widget.teacher) overview = widget.service.overview();
        if (!widget.teacher) notifications = widget.service.notifications();
      });

  Future<void> _act(Future<void> Function() action) async {
    try {
      await action();
      if (mounted) _refresh();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Invoice action failed: $error')));
      }
    }
  }

  Future<void> _create() async {
    final students = widget.students ?? const <Student>[];
    if (students.isEmpty) return;
    Student student = students.first;
    DateTime start = DateTime(DateTime.now().year, DateTime.now().month, 1);
    DateTime end = DateTime.now();
    final chosen = await showDialog<(Student, DateTime, DateTime)>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
            builder: (context, setDialog) => AlertDialog(
                    title: const Text('Create invoice'),
                    content: SizedBox(
                        width: 430,
                        child:
                            Column(mainAxisSize: MainAxisSize.min, children: [
                          DropdownButtonFormField<Student>(
                              initialValue: student,
                              decoration:
                                  const InputDecoration(labelText: 'Student'),
                              items: [
                                for (final row in students)
                                  DropdownMenuItem(
                                      value: row, child: Text(row.displayName))
                              ],
                              onChanged: (value) =>
                                  setDialog(() => student = value ?? student)),
                          ListTile(
                              title: Text(
                                  'From ${DateFormat.yMMMd().format(start)}'),
                              onTap: () async {
                                final date = await showDatePicker(
                                    context: context,
                                    initialDate: start,
                                    firstDate: DateTime(2010),
                                    lastDate: DateTime(2100));
                                if (date != null) setDialog(() => start = date);
                              }),
                          ListTile(
                              title: Text(
                                  'Through ${DateFormat.yMMMd().format(end)}'),
                              onTap: () async {
                                final date = await showDatePicker(
                                    context: context,
                                    initialDate: end,
                                    firstDate: DateTime(2010),
                                    lastDate: DateTime(2100));
                                if (date != null) setDialog(() => end = date);
                              }),
                        ])),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('Cancel')),
                      ElevatedButton(
                          onPressed: start.isAfter(end)
                              ? null
                              : () =>
                                  Navigator.pop(context, (student, start, end)),
                          child: const Text('Create draft'))
                    ])));
    if (chosen == null) return;
    await _act(() async {
      final id =
          await widget.service.create(chosen.$1.id, chosen.$2, chosen.$3);
      if (id == null) {
        throw StateError('No uninvoiced billable lessons in this period.');
      }
    });
  }

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (widget.teacher) ...[
          FutureBuilder<Map<String, dynamic>>(
              future: overview,
              builder: (context, snapshot) {
                if (!snapshot.hasData) return const SizedBox.shrink();
                final groups = (snapshot.data!['currencies'] as List? ?? [])
                    .map((row) => Map<String, dynamic>.from(row as Map));
                return Wrap(spacing: 12, runSpacing: 8, children: [
                  for (final data in groups) ...[
                    for (final entry in [
                      ('Invoiced', 'invoicedCents'),
                      ('Received', 'receivedCents'),
                      ('Outstanding', 'outstandingCents'),
                      ('Overdue', 'overdueCents')
                    ])
                      Chip(
                          label: Text(
                              '${entry.$1}: ${invoiceMoney(data[entry.$2], data['currency'] as String)}')),
                    Chip(
                        label: Text('Unpaid: ${data['unpaidCount']} '
                            '${data['currency']}')),
                  ],
                ]);
              }),
          const SizedBox(height: 8),
        ] else ...[
          FutureBuilder<List<Map<String, dynamic>>>(
              future: notifications,
              builder: (context, snapshot) => snapshot.hasData &&
                      snapshot.data!.isNotEmpty
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                          const Text('Invoice notifications'),
                          for (final row in snapshot.data!)
                            ListTile(
                                dense: true,
                                leading:
                                    const Icon(Icons.notifications_outlined),
                                title: Text(row['kind'] == 'reminder'
                                    ? 'Payment reminder'
                                    : 'Invoice available'),
                                subtitle: Text('${row['created_at']}')),
                        ])
                  : const SizedBox.shrink()),
        ],
        Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (widget.teacher)
                ElevatedButton.icon(
                    onPressed: _create,
                    icon: const Icon(Icons.add),
                    label: const Text('Create invoice')),
              if (widget.teacher && (widget.students?.isNotEmpty ?? false))
                DropdownButton<int?>(
                    value: selectedStudentAppId,
                    hint: const Text('All students'),
                    items: [
                      const DropdownMenuItem(
                          value: null, child: Text('All students')),
                      for (final student in widget.students!)
                        DropdownMenuItem(
                            value: student.id, child: Text(student.displayName))
                    ],
                    onChanged: (value) async {
                      selectedStudentAppId = value;
                      selectedStudent = value == null
                          ? null
                          : await widget.service.studentId(value);
                      if (!mounted) return;
                      page = 0;
                      _refresh();
                    }),
              if (widget.teacher)
                DropdownButton<String>(
                    value: status,
                    items: [
                      for (final value in [
                        'all',
                        'draft',
                        'issued',
                        'partially_paid',
                        'paid',
                        'overdue',
                        'void'
                      ])
                        DropdownMenuItem(
                            value: value,
                            child: Text(value.replaceAll('_', ' ')))
                    ],
                    onChanged: (value) {
                      status = value ?? 'all';
                      page = 0;
                      _refresh();
                    }),
              if (widget.teacher)
                TextButton.icon(
                    icon: const Icon(Icons.date_range),
                    label: Text(issueRange == null
                        ? 'Issue dates'
                        : '${DateFormat.yMd().format(issueRange!.start)}–${DateFormat.yMd().format(issueRange!.end)}'),
                    onPressed: () async {
                      final chosen = await showDateRangePicker(
                          context: context,
                          firstDate: DateTime(2010),
                          lastDate: DateTime(2100),
                          initialDateRange: issueRange);
                      if (chosen != null && mounted) {
                        issueRange = chosen;
                        page = 0;
                        _refresh();
                      }
                    }),
              if (widget.teacher)
                TextButton.icon(
                    icon: const Icon(Icons.calendar_month),
                    label: Text(periodRange == null
                        ? 'Billing period'
                        : '${DateFormat.yMd().format(periodRange!.start)}–${DateFormat.yMd().format(periodRange!.end)}'),
                    onPressed: () async {
                      final chosen = await showDateRangePicker(
                          context: context,
                          firstDate: DateTime(2010),
                          lastDate: DateTime(2100),
                          initialDateRange: periodRange);
                      if (chosen != null && mounted) {
                        periodRange = chosen;
                        page = 0;
                        _refresh();
                      }
                    }),
              if (widget.teacher && (issueRange != null || periodRange != null))
                TextButton(
                    onPressed: () {
                      issueRange = null;
                      periodRange = null;
                      page = 0;
                      _refresh();
                    },
                    child: const Text('Clear dates')),
              IconButton(
                  onPressed: _refresh,
                  icon: const Icon(Icons.refresh),
                  tooltip: 'Refresh invoices'),
            ]),
        FutureBuilder<List<Map<String, dynamic>>>(
            future: future,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text('Could not load invoices: ${snapshot.error}'));
              }
              if (!snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              final rows = snapshot.data!;
              if (rows.isEmpty && page == 0) {
                return const Padding(
                    padding: EdgeInsets.all(20),
                    child: Text('No invoices yet.'));
              }
              return Column(children: [
                for (final invoice in rows)
                  Card(
                      child: ListTile(
                          title: Text(
                              '${invoice['invoice_number'] ?? 'Draft'} · '
                              '${(invoice['student_snapshot'] as Map?)?['name'] ?? 'Student'}'),
                          subtitle: Text(
                              '${invoice['period_start']} to ${invoice['period_end']}'
                              ' · Due ${invoice['due_date'] ?? 'pending'} · ${invoice['status']}'),
                          trailing: Text(invoiceMoney(
                              (invoice['total_cents'] as num).toInt() -
                                  (invoice['paid_cents'] as num).toInt(),
                              invoice['currency'] as String)),
                          onTap: () => showDialog<void>(
                              context: context,
                              builder: (_) => InvoiceDetailsDialog(
                                  service: widget.service,
                                  invoice: invoice,
                                  teacher: widget.teacher,
                                  onRecordPayment: widget.onRecordPayment,
                                  onChanged: _refresh)))),
                Row(children: [
                  TextButton(
                      onPressed: page == 0
                          ? null
                          : () {
                              page--;
                              _refresh();
                            },
                      child: const Text('Previous')),
                  Text('Page ${page + 1}'),
                  TextButton(
                      onPressed: rows.length < 25
                          ? null
                          : () {
                              page++;
                              _refresh();
                            },
                      child: const Text('Next')),
                ]),
              ]);
            }),
      ]);
}

class InvoiceDetailsDialog extends StatefulWidget {
  const InvoiceDetailsDialog(
      {super.key,
      required this.service,
      required this.invoice,
      required this.teacher,
      this.onRecordPayment,
      this.onChanged});
  final InvoiceService service;
  final Map<String, dynamic> invoice;
  final bool teacher;
  final Future<void> Function()? onRecordPayment;
  final VoidCallback? onChanged;

  @override
  State<InvoiceDetailsDialog> createState() => _InvoiceDetailsDialogState();
}

class _InvoiceDetailsDialogState extends State<InvoiceDetailsDialog> {
  late Future<List<Map<String, dynamic>>> items =
      widget.service.items(widget.invoice['id'] as String);
  bool busy = false;

  Future<void> _editDraft() async {
    final invoice = widget.invoice;
    final eligible = await widget.service.eligibleLessons(
        invoice['student_id'] as String,
        DateTime.parse(invoice['period_start'] as String),
        DateTime.parse(invoice['period_end'] as String));
    final current = await widget.service.items(invoice['id'] as String);
    final selected = current
        .map((item) => item['lesson_id'] as String?)
        .whereType<String>()
        .toSet();
    final instructions =
        TextEditingController(text: '${invoice['payment_instructions'] ?? ''}');
    if (!mounted) return;
    final save = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
            builder: (context, update) => AlertDialog(
                    title: const Text('Edit draft'),
                    content: SizedBox(
                        width: 480,
                        height: 430,
                        child: ListView(children: [
                          for (final lesson in eligible)
                            CheckboxListTile(
                                title: Text(
                                    '${lesson['title']} · ${lesson['lesson_date']}'),
                                subtitle: Text(
                                    '${lesson['duration_minutes'] ?? '—'} minutes · '
                                    '${lesson['price']} ${invoice['currency']} · ${lesson['status']}'),
                                value: selected.contains(lesson['id']),
                                onChanged: (value) => update(() {
                                      if (value == true) {
                                        selected.add(lesson['id'] as String);
                                      } else {
                                        selected.remove(lesson['id']);
                                      }
                                    })),
                          TextField(
                              controller: instructions,
                              maxLines: 3,
                              decoration: const InputDecoration(
                                  labelText: 'Payment instructions')),
                        ])),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(dialogContext, false),
                          child: const Text('Cancel')),
                      ElevatedButton(
                          onPressed: () => Navigator.pop(dialogContext, true),
                          child: const Text('Save draft')),
                    ])));
    if (save == true) {
      await _action(() => widget.service.setDraft(
          invoice['id'] as String, selected.toList(), instructions.text));
    }
    instructions.dispose();
  }

  Future<void> _finalize() async {
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
                title: const Text('Finalize invoice?'),
                content: const Text(
                    'The amount and lesson snapshot will be locked. '
                    'Corrections require voiding and issuing a new invoice.'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(dialogContext, false),
                      child: const Text('Cancel')),
                  ElevatedButton(
                      onPressed: () => Navigator.pop(dialogContext, true),
                      child: const Text('Finalize')),
                ]));
    if (confirmed == true) {
      await _action(
          () => widget.service.finalize(widget.invoice['id'] as String));
    }
  }

  Future<void> _void() async {
    final reason = TextEditingController();
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
                title: const Text('Void invoice?'),
                content: TextField(
                    controller: reason,
                    decoration:
                        const InputDecoration(labelText: 'Reason for voiding')),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(dialogContext, false),
                      child: const Text('Cancel')),
                  ElevatedButton(
                      onPressed: () => Navigator.pop(dialogContext, true),
                      child: const Text('Void invoice')),
                ]));
    if (confirmed == true) {
      await _action(() => widget.service
          .voidInvoice(widget.invoice['id'] as String, reason.text.trim()));
    }
    reason.dispose();
  }

  Future<void> _allocate() async {
    final payments = await widget.service
        .paymentsForStudent(widget.invoice['student_id'] as String);
    if (payments.isEmpty || !mounted) return;
    String paymentId = payments.first['id'] as String;
    final amount = TextEditingController();
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
            builder: (context, update) => AlertDialog(
                    title: const Text('Associate recorded payment'),
                    content: Column(mainAxisSize: MainAxisSize.min, children: [
                      DropdownButtonFormField<String>(
                          initialValue: paymentId,
                          items: [
                            for (final payment in payments)
                              DropdownMenuItem(
                                  value: payment['id'] as String,
                                  child: Text('${payment['payment_date']} · '
                                      '${payment['amount']} ${widget.invoice['currency']}'))
                          ],
                          onChanged: (value) =>
                              update(() => paymentId = value ?? paymentId)),
                      TextField(
                          controller: amount,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                              labelText: 'Amount to allocate')),
                    ]),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(dialogContext, false),
                          child: const Text('Cancel')),
                      ElevatedButton(
                          onPressed: () => Navigator.pop(dialogContext, true),
                          child: const Text('Allocate')),
                    ])));
    if (confirmed == true) {
      final match =
          RegExp(r'^\d+(?:\.\d{1,2})?$').firstMatch(amount.text.trim());
      if (match == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content:
                  Text('Enter a positive amount with up to two decimals.')));
        }
      } else {
        final parts = amount.text.trim().split('.');
        final cents = int.parse(parts.first) * 100 +
            (parts.length == 1 ? 0 : int.parse(parts.last.padRight(2, '0')));
        await _action(() => widget.service
            .allocate(widget.invoice['id'] as String, paymentId, cents));
      }
    }
    amount.dispose();
  }

  Future<void> _action(Future<void> Function() action) async {
    setState(() => busy = true);
    try {
      await action();
      widget.onChanged?.call();
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Invoice action failed: $error')));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _download() async {
    await _action(() async {
      final bytes = await widget.service.pdf(widget.invoice['id'] as String);
      final name = '${widget.invoice['invoice_number'] ?? 'maestro-draft'}.pdf';
      final file =
          XFile.fromData(bytes, mimeType: 'application/pdf', name: name);
      if (!kIsWeb &&
          [TargetPlatform.linux, TargetPlatform.windows, TargetPlatform.macOS]
              .contains(defaultTargetPlatform)) {
        final location = await getSaveLocation(suggestedName: name);
        if (location != null) await file.saveTo(location.path);
      } else {
        if (!mounted) return;
        final box = context.findRenderObject() as RenderBox?;
        await SharePlus.instance.share(ShareParams(
            files: [file],
            fileNameOverrides: [name],
            sharePositionOrigin: box == null
                ? null
                : box.localToGlobal(Offset.zero) & box.size));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final invoice = widget.invoice;
    final currency = invoice['currency'] as String;
    final isDraft = invoice['status'] == 'draft';
    return AlertDialog(
      title: Text('Invoice ${invoice['invoice_number'] ?? 'draft'}'),
      content: SizedBox(
          width: 600,
          height: 480,
          child: ListView(children: [
            Text(
                'Student: ${(invoice['student_snapshot'] as Map?)?['name'] ?? ''}'),
            Text(
                'Period: ${invoice['period_start']} to ${invoice['period_end']}'),
            Text('Issued: ${invoice['issue_date'] ?? 'pending'} · '
                'Due: ${invoice['due_date'] ?? 'pending'}'),
            Text(
                'Status: ${invoice['status']} · Delivery: ${invoice['delivery_status']}'),
            const Divider(),
            FutureBuilder<List<Map<String, dynamic>>>(
                future: items,
                builder: (context, snapshot) {
                  if (!snapshot.hasData) return const LinearProgressIndicator();
                  return Column(children: [
                    for (final item in snapshot.data!)
                      ListTile(
                          title: Text('${item['description']}'),
                          subtitle: Text('${item['service_date'] ?? ''} · '
                              '${item['duration_minutes'] ?? '—'} minutes'),
                          trailing: Text(
                              invoiceMoney(item['amount_cents'], currency))),
                    if (isDraft)
                      Text(
                          'Draft item total: ${invoiceMoney(snapshot.data!.fold<int>(0, (sum, item) => sum + (item['amount_cents'] as num).toInt()), currency)}'),
                  ]);
                }),
            if (!isDraft)
              FutureBuilder<List<Map<String, dynamic>>>(
                  future: widget.service.payments(invoice['id'] as String),
                  builder: (context, snapshot) => snapshot.hasData
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                              const Text('Allocated payments'),
                              for (final payment in snapshot.data!)
                                ListTile(
                                    title: Text(invoiceMoney(
                                        payment['amount_cents'], currency)),
                                    subtitle: Text('${payment['created_at']}')),
                            ])
                      : const SizedBox.shrink()),
            const Divider(),
            Text(
                'Subtotal: ${invoiceMoney(invoice['subtotal_cents'], currency)}'),
            Text(
                'Included tax: ${invoiceMoney(invoice['tax_cents'], currency)}'),
            Text('Total: ${invoiceMoney(invoice['total_cents'], currency)}'),
            Text('Paid: ${invoiceMoney(invoice['paid_cents'], currency)}'),
            Text(
                'Remaining: ${invoiceMoney((invoice['total_cents'] as num).toInt() - (invoice['paid_cents'] as num).toInt(), currency)}'),
            if ('${invoice['payment_instructions'] ?? ''}'.isNotEmpty)
              Text('Payment instructions: ${invoice['payment_instructions']}'),
          ])),
      actions: [
        TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: const Text('Close')),
        TextButton(
            onPressed: busy ? null : _download, child: const Text('PDF')),
        if (widget.teacher && isDraft)
          TextButton(
              onPressed: busy ? null : _editDraft, child: const Text('Edit')),
        if (widget.teacher && isDraft)
          TextButton(
              onPressed: busy ? null : _finalize,
              child: const Text('Finalize')),
        if (widget.teacher && !isDraft && invoice['status'] != 'void')
          TextButton(
              onPressed: busy ? null : _allocate,
              child: const Text('Associate payment')),
        if (widget.teacher &&
            !isDraft &&
            invoice['status'] != 'void' &&
            widget.onRecordPayment != null)
          TextButton(
              onPressed: busy
                  ? null
                  : () async {
                      Navigator.pop(context);
                      await widget.onRecordPayment!();
                      widget.onChanged?.call();
                    },
              child: const Text('Record payment')),
        if (widget.teacher && !isDraft && invoice['status'] != 'void')
          TextButton(
              onPressed: busy
                  ? null
                  : () => _action(
                      () => widget.service.remind(invoice['id'] as String)),
              child: const Text('Remind')),
        if (widget.teacher && !isDraft && invoice['status'] != 'void')
          TextButton(
              onPressed: busy
                  ? null
                  : () {
                      _action(
                          () => widget.service.resend(invoice['id'] as String));
                    },
              child: const Text('Send / resend')),
        if (widget.teacher && invoice['status'] != 'void')
          TextButton(onPressed: busy ? null : _void, child: const Text('Void')),
      ],
    );
  }
}
