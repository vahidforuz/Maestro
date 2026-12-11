import 'dart:async';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/backup_service.dart';
import '../widgets/maestro_card.dart';

class BackupRestoreCard extends StatefulWidget {
  const BackupRestoreCard(
      {super.key,
      required this.client,
      required this.onRestored,
      this.service,
      this.pickFile,
      this.saveFile,
      this.passphrasePrompt});
  final SupabaseClient client;
  final VoidCallback onRestored;
  final BackupService? service;
  final Future<XFile?> Function()? pickFile;
  final Future<bool> Function(Uint8List bytes, String name)? saveFile;
  final Future<String?> Function(bool creating)? passphrasePrompt;

  @override
  State<BackupRestoreCard> createState() => _BackupRestoreCardState();
}

class _BackupRestoreCardState extends State<BackupRestoreCard> {
  late final BackupService _service =
      widget.service ?? BackupService(widget.client);
  DateTime? _lastBackup;
  bool _busy = false;
  bool _checkingAccess = true;
  bool _authorized = false;
  String _progress = '';
  String? _error;
  bool _historyError = false;
  Future<void> Function()? _retry;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  Future<void> _initialize() async {
    setState(() {
      _checkingAccess = true;
      _error = null;
      _historyError = false;
      _retry = null;
    });
    try {
      final authorized = await _service.isAuthorizedTeacher();
      if (!mounted) return;
      setState(() {
        _authorized = authorized;
        _checkingAccess = false;
      });
      if (!authorized) {
        _fail('Only an authenticated teacher can use backups.', _initialize);
        return;
      }
      // History is optional and must never hold up either action.
      unawaited(_loadLastBackup());
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _authorized = false;
        _checkingAccess = false;
      });
      _fail(
          'Could not verify teacher access: ${_errorText(error)}', _initialize);
    }
  }

  Future<void> _loadLastBackup() async {
    try {
      final value = await _service.lastBackup();
      if (mounted) {
        setState(() {
          _lastBackup = value;
          if (_historyError) {
            _error = null;
            _retry = null;
            _historyError = false;
          }
        });
      }
    } catch (error) {
      if (mounted) {
        _historyError = true;
        _fail('Could not load the last backup date: ${_errorText(error)}',
            _loadLastBackup);
      }
    }
  }

  String _errorText(Object error) {
    if (error is TimeoutException) {
      return 'The server did not respond in time. Check your connection and retry.';
    }
    if (error is PostgrestException) {
      if (error.code == 'PGRST202' ||
          error.code == '42883' ||
          error.code == '42703' ||
          error.code == '42P01') {
        return 'The Backup & Restore database migration is missing. Apply the pending migration and retry.';
      }
      if (error.code == '42501') return 'Teacher access was denied.';
      return error.message;
    }
    if (error is FormatException) return error.message;
    return error.toString();
  }

  void _fail(String message, Future<void> Function() retry) {
    if (!mounted) return;
    setState(() {
      _error = message;
      _retry = retry;
    });
    _message(message);
  }

  void _message(String value) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(value)));
  }

  Future<String?> _passphrase({required bool creating}) async {
    final controller = TextEditingController();
    final confirmation = TextEditingController();
    try {
      return await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(creating ? 'Encrypt backup' : 'Unlock backup'),
          content: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(creating
                ? 'Choose a passphrase of at least 12 characters. Keep it safe: it is required to import this file.'
                : 'Enter the passphrase used when this backup was created.'),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              obscureText: true,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Backup passphrase'),
            ),
            if (creating)
              TextField(
                controller: confirmation,
                obscureText: true,
                decoration:
                    const InputDecoration(labelText: 'Confirm passphrase'),
              ),
          ])),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () {
                  if (creating && controller.text != confirmation.text) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                        content: Text('Passphrases do not match.')));
                    return;
                  }
                  Navigator.pop(context, controller.text);
                },
                child: const Text('Continue')),
          ],
        ),
      );
    } finally {
      // The dialog's last frame may still reference the controller.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        controller.dispose();
        confirmation.dispose();
      });
    }
  }

  Future<bool> _save(Uint8List bytes, String name) async {
    FileSaveLocation? location;
    try {
      location = await getSaveLocation(
        suggestedName: name,
        acceptedTypeGroups: const [
          XTypeGroup(label: 'ZIP archive', extensions: ['zip'])
        ],
      );
    } on UnsupportedError {
      return _share(bytes, name);
    } on Exception {
      return _share(bytes, name);
    }
    if (location == null) return false;
    await XFile.fromData(bytes, name: name, mimeType: 'application/zip')
        .saveTo(location.path);
    return true;
  }

  Future<bool> _share(Uint8List bytes, String name) async {
    final result = await SharePlus.instance.share(ShareParams(
      files: [XFile.fromData(bytes, name: name, mimeType: 'application/zip')],
      fileNameOverrides: [name],
    ));
    if (result.status == ShareResultStatus.unavailable) {
      _message('Backup shared. Confirm that the destination saved the file.');
      return false;
    }
    return result.status == ShareResultStatus.success;
  }

  Future<void> _create() async {
    if (_busy || !_authorized) return;
    setState(() {
      _busy = true;
      _progress = 'Preparing backup…';
      _error = null;
      _historyError = false;
      _retry = null;
    });
    try {
      final passphrase = widget.passphrasePrompt == null
          ? await _passphrase(creating: true)
          : await widget.passphrasePrompt!(true);
      if (passphrase == null) return;
      if (passphrase.length < 12) {
        _fail('Use a passphrase of at least 12 characters.', _create);
        return;
      }
      if (!mounted) return;
      setState(() => _progress = 'Collecting teacher data…');
      final snapshot = await _service.createSnapshot();
      if (!mounted) return;
      setState(() => _progress = 'Collecting authorized attachments…');
      final attachments = await _service.downloadMessageAttachments(snapshot);
      if (!mounted) return;
      setState(() => _progress = 'Encrypting ZIP archive…');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final bytes = BackupCodec.encode(snapshot, passphrase,
          messageAttachments: attachments);
      if (!mounted) return;
      setState(() => _progress = 'Saving backup…');
      final name = BackupCodec.filename(DateTime.now());
      final saved = widget.saveFile == null
          ? await _save(bytes, name)
          : await widget.saveFile!(bytes, name);
      if (saved) {
        try {
          await _service.markCreated();
          _message('Backup saved successfully.');
          unawaited(_loadLastBackup());
        } catch (error) {
          _fail(
              'Backup saved, but its date could not be recorded: '
              '${_errorText(error)}',
              _loadLastBackup);
        }
      }
    } catch (error) {
      _fail('Could not create backup: ${_errorText(error)}', _create);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = '';
        });
      }
    }
  }

  Future<bool> _confirmImport(
      Map<String, dynamic> backup, Map<String, dynamic> preview) async {
    final created = DateTime.tryParse(backup['createdAt']?.toString() ?? '');
    final financialConflicts =
        (preview['financialConflicts'] as num?)?.toInt() ?? 0;
    final otherConflicts = (preview['otherConflicts'] as num?)?.toInt() ?? 0;
    final duplicates = (preview['duplicates'] as num?)?.toInt() ?? 0;
    final missingAttachments =
        (preview['unrestorableAttachments'] as num?)?.toInt() ?? 0;
    final unrestorableMessages =
        (preview['unrestorableMessages'] as num?)?.toInt() ?? 0;
    final referenceOnly =
        (preview['referenceOnlyRecords'] as num?)?.toInt() ?? 0;
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Import backup'),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                  child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                      'Created: ${created == null ? 'Unknown' : DateFormat.yMMMd().add_jm().format(created.toLocal())}'),
                  const SizedBox(height: 12),
                  Text('Students: ${preview['students']}'),
                  Text('Lessons: ${preview['lessons']}'),
                  Text('Payments: ${preview['payments']}'),
                  Text('Invoices: ${preview['invoices']}'),
                  Text('Other records: ${preview['otherRecords']}'),
                  Text('Financial conflicts: $financialConflicts'),
                  Text('Other conflicts: $otherConflicts'),
                  Text('Existing matching records: $duplicates'),
                  if (financialConflicts > 0)
                    const Text(
                        'Import is blocked until financial conflicts are resolved.'),
                  if (missingAttachments > 0)
                    Text(
                        '$missingAttachments attachment references have no matching file in this studio. Import is blocked to keep message history intact.'),
                  if (unrestorableMessages > 0)
                    Text(
                        '$unrestorableMessages messages from students or parents are absent here. Import cannot create messages on their behalf.'),
                  if (otherConflicts > 0)
                    const Text(
                        'Existing nonfinancial records will be kept unchanged.'),
                  if (referenceOnly > 0) ...[
                    const SizedBox(height: 10),
                    Text(
                        '$referenceOnly reference or media records are included in the archive but cannot be restored automatically.'),
                  ],
                  const SizedBox(height: 12),
                  const ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.merge_outlined),
                    title: Text('Merge with existing data'),
                    subtitle:
                        Text('Add missing records and keep existing records.'),
                  ),
                  const ListTile(
                    contentPadding: EdgeInsets.zero,
                    enabled: false,
                    leading: Icon(Icons.warning_amber_outlined),
                    title: Text('Replace existing data'),
                    subtitle: Text(
                        'Unavailable while shared students and linked accounts cannot be replaced atomically.'),
                  ),
                ],
              )),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Cancel')),
              FilledButton(
                onPressed: financialConflicts > 0 ||
                        missingAttachments > 0 ||
                        unrestorableMessages > 0
                    ? null
                    : () => Navigator.pop(context, true),
                child: const Text('Merge backup'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _import() async {
    if (_busy || !_authorized) return;
    setState(() {
      _busy = true;
      _progress = 'Choosing backup file…';
      _error = null;
      _historyError = false;
      _retry = null;
    });
    try {
      final file = widget.pickFile == null
          ? await openFile(acceptedTypeGroups: const [
              XTypeGroup(label: 'Maestro backup', extensions: ['zip'])
            ])
          : await widget.pickFile!();
      if (file == null) return;
      if (await file.length() > BackupCodec.maxArchiveBytes) {
        _fail('Backup exceeds the 24 MB limit.', _import);
        return;
      }
      if (!mounted) return;
      final passphrase = widget.passphrasePrompt == null
          ? await _passphrase(creating: false)
          : await widget.passphrasePrompt!(false);
      if (passphrase == null) return;
      setState(() {
        _progress = 'Checking backup…';
      });
      final backup = BackupCodec.decode(await file.readAsBytes(), passphrase);
      final preview = await _service.preview(backup);
      if (!mounted) return;
      setState(() => _progress = 'Reviewing backup…');
      if (!await _confirmImport(backup, preview)) return;
      if (!mounted) return;
      setState(() => _progress = 'Restoring records…');
      final result = await _service.merge(backup);
      widget.onRestored();
      _message('Backup imported. ${result['inserted']} records added.');
    } catch (error) {
      _fail('Could not import backup: ${_errorText(error)}', _import);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = '';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => MaestroCard(
          child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Backup & Restore',
              style: Theme.of(context)
                  .textTheme
                  .titleMedium
                  ?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          Text(_lastBackup == null
              ? 'No successful backup recorded.'
              : 'Last successful backup: ${DateFormat.yMMMd().add_jm().format(_lastBackup!.toLocal())}'),
          const SizedBox(height: 12),
          Wrap(spacing: 10, runSpacing: 10, children: [
            FilledButton.icon(
                onPressed:
                    _busy || _checkingAccess || !_authorized ? null : _create,
                icon: const Icon(Icons.download_outlined),
                label: const Text('Create Backup')),
            OutlinedButton.icon(
                onPressed:
                    _busy || _checkingAccess || !_authorized ? null : _import,
                icon: const Icon(Icons.upload_outlined),
                label: const Text('Import Backup')),
          ]),
          if (_checkingAccess) ...[
            const SizedBox(height: 12),
            const Text('Checking teacher access…'),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
            if (_retry != null)
              TextButton.icon(
                onPressed: _busy ? null : _retry,
                icon: const Icon(Icons.refresh),
                label: const Text('Retry'),
              ),
          ],
          if (_busy) ...[
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
            const SizedBox(height: 6),
            Text(_progress),
          ],
        ],
      ));
}
