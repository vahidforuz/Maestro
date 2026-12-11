import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maestro_mobile/services/backup_service.dart';

void main() {
  final snapshot = <String, dynamic>{
    'version': 1,
    'schemaVersion': BackupCodec.schemaVersion,
    'ownerTeacherId': '1b28bdca-57ec-456e-9c37-52714fd84632',
    'createdAt': '2026-12-10T15:30:00Z',
    'tables': {
      'students': [
        {'id': '70c9ece4-f75b-4323-b1af-6bd9710c61f9', 'name': 'Alice'}
      ],
      'payments': [
        {'id': '11f1b66d-0a4e-43a8-9915-7a33aa390f32', 'amount': 42.50}
      ],
    },
  };
  const passphrase = 'a longer backup passphrase';

  test('encrypted ZIP preserves records and ownership metadata', () {
    final bytes = BackupCodec.encode(snapshot, passphrase);
    expect(bytes.sublist(0, 2), [0x50, 0x4b]);
    expect(BackupCodec.decode(bytes, passphrase), snapshot);
  });

  test('wrong passphrase and corrupted ciphertext fail closed', () {
    final bytes = BackupCodec.encode(snapshot, passphrase);
    expect(() => BackupCodec.decode(bytes, 'different passphrase'),
        throwsFormatException);
    final damaged = Uint8List.fromList(bytes);
    final firstPayload = 30 +
        damaged[26] +
        (damaged[27] << 8) +
        damaged[28] +
        (damaged[29] << 8);
    damaged[firstPayload] ^= 0x1;
    expect(
        () => BackupCodec.decode(damaged, passphrase), throwsFormatException);
  });

  test('authorized attachment bytes are encrypted and checked', () {
    const id = 'bb9e9a4e-425f-4a4c-9ecf-117811759283';
    final withAttachment = <String, dynamic>{
      ...snapshot,
      'tables': <String, dynamic>{
        ...(snapshot['tables'] as Map<String, dynamic>),
        'message_attachments': [
          {'id': id, 'size_bytes': 3}
        ],
      },
    };
    final bytes =
        BackupCodec.encode(withAttachment, passphrase, messageAttachments: {
      id: Uint8List.fromList([1, 2, 3])
    });
    expect(BackupCodec.decode(bytes, passphrase), withAttachment);
    expect(() => BackupCodec.encode(withAttachment, passphrase),
        throwsFormatException);
  });

  test('incompatible snapshot and oversized archive are rejected', () {
    expect(() => BackupCodec.encode({...snapshot, 'version': 2}, passphrase),
        throwsFormatException);
    expect(
        () => BackupCodec.decode(
            Uint8List(BackupCodec.maxArchiveBytes + 1), passphrase),
        throwsFormatException);
  });

  test('import rejects an incompatible manifest version', () {
    final source =
        ZipDecoder().decodeBytes(BackupCodec.encode(snapshot, passphrase));
    final changed = Archive();
    for (final file in source.files) {
      var content = Uint8List.fromList(file.content as List<int>);
      if (file.name == 'manifest.json') {
        final manifest =
            Map<String, dynamic>.from(jsonDecode(utf8.decode(content)) as Map);
        manifest['version'] = 2;
        content = Uint8List.fromList(utf8.encode(jsonEncode(manifest)));
      }
      changed.addFile(
          ArchiveFile(file.name, content.length, content)..compress = false);
    }
    expect(
        () => BackupCodec.decode(
            Uint8List.fromList(ZipEncoder().encode(changed)!), passphrase),
        throwsFormatException);
  });

  test('backup filename includes local date and time', () {
    expect(BackupCodec.filename(DateTime(2026, 12, 10, 15, 30)),
        'Maestro_Backup_2026-12-10_153000.zip');
  });
}
