import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/teacher.dart';
import '../services/invoice_service.dart';
import '../widgets/maestro_card.dart';

class InvoiceSettingsCard extends StatefulWidget {
  const InvoiceSettingsCard(
      {super.key, required this.client, required this.teacher});
  final SupabaseClient client;
  final Teacher teacher;

  @override
  State<InvoiceSettingsCard> createState() => _InvoiceSettingsCardState();
}

class _InvoiceSettingsCardState extends State<InvoiceSettingsCard> {
  late Future<void> loading = _load();
  final studio = TextEditingController();
  final address = TextEditingController();
  final email = TextEditingController();
  final phone = TextEditingController();
  final prefix = TextEditingController(text: 'INV');
  final nextNumber = TextEditingController(text: '1');
  final instructions = TextEditingController();
  final tax = TextEditingController(text: '0');
  final taxLabel = TextEditingController();
  final billingDay = TextEditingController(text: '1');
  final billingAnchor = TextEditingController();
  final dueDays = TextEditingController(text: '15');
  final reminderOffsets = TextEditingController(text: '-3,0,3,7');
  bool enabled = false;
  bool reminders = false;
  bool includeCompleted = true;
  bool includeMissed = true;
  bool includeFuturePrepaid = false;
  String frequency = 'manual';
  String delivery = 'draft';
  bool saving = false;
  String? error;

  Future<void> _load() async {
    final id = await InvoiceService(widget.client).teacherId();
    final row = await widget.client
        .from('invoice_settings')
        .select()
        .eq('teacher_id', id)
        .maybeSingle();
    if (!mounted) return;
    if (row == null) {
      studio.text = widget.teacher.studioName;
      email.text = widget.teacher.email ?? '';
      phone.text = widget.teacher.telephone ?? '';
      address.text = widget.teacher.address ?? '';
      return;
    }
    void put(TextEditingController controller, String key) =>
        controller.text = '${row[key] ?? ''}';
    put(studio, 'studio_name');
    put(address, 'billing_address');
    put(email, 'contact_email');
    put(phone, 'phone');
    put(prefix, 'number_prefix');
    put(nextNumber, 'next_number');
    put(instructions, 'payment_instructions');
    put(tax, 'tax_basis_points');
    put(taxLabel, 'tax_label');
    put(billingDay, 'billing_day');
    put(billingAnchor, 'billing_anchor');
    put(dueDays, 'due_days');
    reminderOffsets.text =
        ((row['reminder_offsets'] as List?) ?? [-3, 0, 3, 7]).join(',');
    enabled = row['enabled'] == true;
    reminders = row['reminders_enabled'] == true;
    includeCompleted = row['include_completed'] == true;
    includeMissed = row['include_missed'] == true;
    includeFuturePrepaid = row['include_future_prepaid'] == true;
    frequency = row['frequency'] as String? ?? 'manual';
    delivery = row['delivery_mode'] as String? ?? 'draft';
  }

  @override
  void dispose() {
    for (final c in [
      studio,
      address,
      email,
      phone,
      prefix,
      nextNumber,
      instructions,
      tax,
      taxLabel,
      billingDay,
      billingAnchor,
      dueDays,
      reminderOffsets
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      saving = true;
      error = null;
    });
    try {
      final offsets = reminderOffsets.text
          .split(',')
          .map((s) => int.parse(s.trim()))
          .toList();
      await widget.client.rpc('maestro_save_invoice_settings', params: {
        'p_settings': {
          'enabled': enabled,
          'currency': widget.teacher.currency,
          'studioName': studio.text.trim(),
          'billingAddress': address.text.trim(),
          'contactEmail': email.text.trim(),
          'phone': phone.text.trim(),
          'numberPrefix': prefix.text.trim(),
          'nextNumber': int.parse(nextNumber.text.trim()),
          'paymentInstructions': instructions.text.trim(),
          'taxBasisPoints': int.parse(tax.text.trim()),
          'taxLabel': taxLabel.text.trim(),
          'frequency': frequency,
          'billingDay': int.parse(billingDay.text.trim()),
          'billingAnchor': billingAnchor.text.trim(),
          'dueDays': int.parse(dueDays.text.trim()),
          'deliveryMode': delivery,
          'includeCompleted': includeCompleted,
          'includeMissed': includeMissed,
          'includeCancelled': false,
          'includeFuturePrepaid': includeFuturePrepaid,
          'remindersEnabled': reminders,
          'reminderOffsets': offsets,
        },
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Invoicing settings saved.')));
      }
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Widget field(String label, TextEditingController controller,
          {TextInputType? keyboardType}) =>
      Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: TextField(
              controller: controller,
              keyboardType: keyboardType,
              decoration: InputDecoration(labelText: label)));

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
      future: loading,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return MaestroCard(
              child: Text('Invoicing settings unavailable: ${snapshot.error}'));
        }
        if (snapshot.connectionState != ConnectionState.done) {
          return const MaestroCard(child: LinearProgressIndicator());
        }
        return MaestroCard(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Invoicing Settings',
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          SwitchListTile(
              title: const Text('Automatic invoicing'),
              value: enabled,
              onChanged: (value) => setState(() => enabled = value)),
          Text('Currency: ${widget.teacher.currency} (studio currency)'),
          field('Studio name', studio),
          field('Billing address', address),
          field('Contact email', email),
          field('Phone', phone),
          field('Invoice number prefix', prefix),
          field('Next invoice number', nextNumber,
              keyboardType: TextInputType.number),
          field('Payment instructions', instructions),
          field('Included tax rate in basis points (0 = none)', tax,
              keyboardType: TextInputType.number),
          field('Tax label', taxLabel),
          DropdownButtonFormField<String>(
              initialValue: frequency,
              decoration: const InputDecoration(labelText: 'Billing frequency'),
              items: const [
                DropdownMenuItem(value: 'manual', child: Text('Manual only')),
                DropdownMenuItem(
                    value: 'after_lesson', child: Text('After each lesson')),
                DropdownMenuItem(value: 'weekly', child: Text('Weekly')),
                DropdownMenuItem(
                    value: 'biweekly', child: Text('Every two weeks')),
                DropdownMenuItem(value: 'monthly', child: Text('Monthly')),
              ],
              onChanged: (value) =>
                  setState(() => frequency = value ?? frequency)),
          field('Billing day (1=Monday weekly; 1–28 monthly)', billingDay,
              keyboardType: TextInputType.number),
          if (frequency == 'biweekly')
            field('Biweekly anchor date (YYYY-MM-DD)', billingAnchor),
          field('Due within days (0, 7, 15, 30 or custom)', dueDays,
              keyboardType: TextInputType.number),
          DropdownButtonFormField<String>(
              initialValue: delivery,
              decoration: const InputDecoration(labelText: 'Delivery'),
              items: const [
                DropdownMenuItem(
                    value: 'send', child: Text('Generate and send')),
                DropdownMenuItem(
                    value: 'draft',
                    child: Text('Generate drafts for approval')),
                DropdownMenuItem(
                    value: 'manual',
                    child: Text('Manual generation and sending')),
              ],
              onChanged: (value) =>
                  setState(() => delivery = value ?? delivery)),
          CheckboxListTile(
              title: const Text('Completed lessons'),
              value: includeCompleted,
              onChanged: (v) => setState(() => includeCompleted = v ?? false)),
          CheckboxListTile(
              title: const Text('Missed lessons charged by current policy'),
              value: includeMissed,
              onChanged: (v) => setState(() => includeMissed = v ?? false)),
          CheckboxListTile(
              title: const Text('Future prepaid lessons'),
              subtitle:
                  const Text('Invoices may include future scheduled charges.'),
              value: includeFuturePrepaid,
              onChanged: (v) =>
                  setState(() => includeFuturePrepaid = v ?? false)),
          SwitchListTile(
              title: const Text('Payment reminders'),
              value: reminders,
              onChanged: (value) => setState(() => reminders = value)),
          if (reminders)
            field('Reminder days relative to due date, comma separated',
                reminderOffsets),
          if (error != null)
            Text(error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          Align(
              alignment: Alignment.centerRight,
              child: ElevatedButton(
                  onPressed: saving ? null : _save,
                  child: const Text('Save invoicing settings'))),
        ]));
      });
}
