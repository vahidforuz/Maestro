import 'dart:async';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maestro_mobile/screens/backup_restore_card.dart';
import 'package:maestro_mobile/services/backup_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _BackupFixture extends BackupService {
  _BackupFixture(super.client);

  bool authorized = true;
  Future<bool>? authorization;
  Future<DateTime?>? history;
  Future<Map<String, dynamic>>? snapshotResult;
  Object? snapshotError;
  int snapshots = 0;
  int marks = 0;
  int merges = 0;

  @override
  Future<bool> isAuthorizedTeacher() =>
      authorization ?? Future.value(authorized);

  @override
  Future<DateTime?> lastBackup() => history ?? Future.value(null);

  @override
  Future<Map<String, dynamic>> createSnapshot() async {
    snapshots++;
    if (snapshotError != null) throw snapshotError!;
    return snapshotResult ?? _snapshot;
  }

  @override
  Future<Map<String, Uint8List>> downloadMessageAttachments(
          Map<String, dynamic> snapshot) async =>
      {};

  @override
  Future<void> markCreated() async {
    marks++;
  }

  @override
  Future<Map<String, dynamic>> preview(Map<String, dynamic> backup) async => {
        'students': 0,
        'lessons': 0,
        'payments': 0,
        'invoices': 0,
        'otherRecords': 0,
      };

  @override
  Future<Map<String, dynamic>> merge(Map<String, dynamic> backup) async {
    merges++;
    return {'inserted': 0};
  }
}

final _snapshot = <String, dynamic>{
  'version': 1,
  'schemaVersion': BackupCodec.schemaVersion,
  'ownerTeacherId': '1b28bdca-57ec-456e-9c37-52714fd84632',
  'createdAt': '2026-12-10T15:30:00Z',
  'tables': <String, dynamic>{'students': <dynamic>[]},
};

void main() {
  late SupabaseClient client;
  late _BackupFixture service;

  setUp(() {
    client = SupabaseClient('https://example.invalid', 'test-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false));
    service = _BackupFixture(client);
  });
  tearDown(() => client.dispose());

  Future<void> showCard(WidgetTester tester,
      {Future<XFile?> Function()? pickFile,
      Future<bool> Function(Uint8List, String)? saveFile,
      VoidCallback? onRestored}) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: BackupRestoreCard(
      client: client,
      service: service,
      onRestored: onRestored ?? () {},
      pickFile: pickFile,
      saveFile: saveFile,
      passphrasePrompt: (_) async => 'a long backup passphrase',
    ))));
    await tester.pump();
  }

  FilledButton createButton(WidgetTester tester) => tester
      .widget<FilledButton>(find.widgetWithText(FilledButton, 'Create Backup'));
  OutlinedButton importButton(WidgetTester tester) =>
      tester.widget<OutlinedButton>(
          find.widgetWithText(OutlinedButton, 'Import Backup'));

  testWidgets('history can still be loading with both buttons enabled',
      (tester) async {
    final history = Completer<DateTime?>();
    service.history = history.future;
    await showCard(tester, saveFile: (_, __) async => true);
    expect(createButton(tester).onPressed, isNotNull);
    expect(importButton(tester).onPressed, isNotNull);
    expect(find.text('No successful backup recorded.'), findsOneWidget);
    history.complete(null);
    await tester.pump();
  });

  testWidgets('initial access check completes and enables both buttons',
      (tester) async {
    final access = Completer<bool>();
    service.authorization = access.future;
    await showCard(tester);
    expect(createButton(tester).onPressed, isNull);
    expect(importButton(tester).onPressed, isNull);
    expect(find.text('Checking teacher access…'), findsOneWidget);
    access.complete(true);
    await tester.pumpAndSettle();
    expect(createButton(tester).onPressed, isNotNull);
    expect(importButton(tester).onPressed, isNotNull);
  });

  testWidgets('history failure displays retry without disabling actions',
      (tester) async {
    final history = Completer<DateTime?>();
    service.history = history.future;
    await showCard(tester);
    history.completeError(Exception('history unavailable'));
    await tester.pumpAndSettle();
    expect(find.textContaining('history unavailable'), findsWidgets);
    expect(createButton(tester).onPressed, isNotNull);
    expect(importButton(tester).onPressed, isNotNull);
    service.history = Future.value(null);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsNothing);
  });

  testWidgets('teacher with no previous backup can create a ZIP',
      (tester) async {
    Uint8List? saved;
    await showCard(tester, saveFile: (bytes, name) async {
      expect(name, endsWith('.zip'));
      saved = bytes;
      return true;
    });
    expect(createButton(tester).onPressed, isNotNull);
    await tester.tap(find.text('Create Backup'));
    await tester.pumpAndSettle();
    expect(saved, isNotNull);
    expect(BackupCodec.decode(saved!, 'a long backup passphrase'), _snapshot);
    expect(service.marks, 1);
    expect(createButton(tester).onPressed, isNotNull);
    expect(importButton(tester).onPressed, isNotNull);
  });

  testWidgets('picker cancellation clears busy state', (tester) async {
    var picks = 0;
    await showCard(tester, pickFile: () async {
      picks++;
      return null;
    });
    await tester.tap(find.text('Import Backup'));
    await tester.pumpAndSettle();
    expect(picks, 1);
    expect(createButton(tester).onPressed, isNotNull);
    expect(importButton(tester).onPressed, isNotNull);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('successful import restores and re-enables buttons',
      (tester) async {
    var refreshed = false;
    final bytes = BackupCodec.encode(_snapshot, 'a long backup passphrase');
    await showCard(tester,
        pickFile: () async => XFile.fromData(bytes, name: 'Maestro.zip'),
        onRestored: () => refreshed = true);
    await tester.tap(find.text('Import Backup'));
    await tester.pumpAndSettle();
    expect(find.text('Merge backup'), findsOneWidget);
    await tester.tap(find.text('Merge backup'));
    await tester.pumpAndSettle();
    expect(service.merges, 1);
    expect(refreshed, isTrue);
    expect(createButton(tester).onPressed, isNotNull);
    expect(importButton(tester).onPressed, isNotNull);
  });

  testWidgets('connection failure and timeout expose retry and recover',
      (tester) async {
    service.snapshotError = Exception('connection unavailable');
    await showCard(tester, saveFile: (_, __) async => true);
    await tester.tap(find.text('Create Backup'));
    await tester.pumpAndSettle();
    expect(find.textContaining('connection unavailable'), findsWidgets);
    expect(find.text('Retry'), findsOneWidget);
    expect(createButton(tester).onPressed, isNotNull);

    service.snapshotError = TimeoutException('timeout');
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.textContaining('did not respond in time'), findsWidgets);
    expect(importButton(tester).onPressed, isNotNull);

    service.snapshotError = null;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(createButton(tester).onPressed, isNotNull);
  });

  testWidgets('unauthorized account cannot use either action', (tester) async {
    service.authorized = false;
    await showCard(tester);
    expect(createButton(tester).onPressed, isNull);
    expect(importButton(tester).onPressed, isNull);
    expect(find.textContaining('Only an authenticated teacher'), findsWidgets);
    expect(find.text('Retry'), findsOneWidget);
    service.authorized = true;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(createButton(tester).onPressed, isNotNull);
    expect(importButton(tester).onPressed, isNotNull);
  });

  test('a stalled Supabase RPC times out', () async {
    final stalledClient = SupabaseClient('https://example.invalid', 'test-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((_) => Completer<http.Response>().future));
    addTearDown(stalledClient.dispose);
    final timedService = BackupService(stalledClient,
        networkTimeout: const Duration(milliseconds: 10));
    await expectLater(
        timedService.createSnapshot(), throwsA(isA<TimeoutException>()));
  });
}
