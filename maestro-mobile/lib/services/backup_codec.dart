import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart';

/// An archive contains a clear manifest and one AES-256-GCM encrypted JSON
/// entry per table. The passphrase is never sent to Supabase or stored locally.
class BackupCodec {
  static const format = 'maestro-teacher-backup';
  static const schemaVersion = '20261210140000';
  static const maxArchiveBytes = 24 * 1024 * 1024;
  static const maxExpandedBytes = 20 * 1024 * 1024;
  static const maxArchiveEntries = 512;
  static const iterations = 210000;

  static Uint8List encode(Map<String, dynamic> snapshot, String passphrase,
      {Map<String, Uint8List> messageAttachments = const {}}) {
    if (passphrase.length < 12) {
      throw const FormatException(
          'Use a passphrase of at least 12 characters.');
    }
    if (snapshot['version'] != 1 ||
        snapshot['schemaVersion'] != schemaVersion ||
        snapshot['ownerTeacherId'] is! String ||
        snapshot['createdAt'] is! String ||
        snapshot['tables'] is! Map) {
      throw const FormatException('Unsupported backup snapshot.');
    }
    final tables = Map<String, dynamic>.from(snapshot['tables'] as Map);
    final salt = _random(16);
    final key = _derive(passphrase, salt);
    final archive = Archive();
    final entries = <String, dynamic>{};
    final mediaEntries = <String, dynamic>{};
    final names = tables.keys.toList()..sort();
    for (final name in names) {
      if (!RegExp(r'^[a-z_]+$').hasMatch(name) || tables[name] is! List) {
        throw const FormatException('Invalid backup table.');
      }
      final plain = Uint8List.fromList(utf8.encode(jsonEncode(tables[name])));
      final nonce = _random(12);
      final cipher = _crypt(true, key, nonce, _aad(snapshot, name), plain);
      final path = 'data/$name.json.gcm';
      archive
          .addFile(ArchiveFile(path, cipher.length, cipher)..compress = false);
      entries[name] = {
        'path': path,
        'nonce': base64Encode(nonce),
        'sha256': sha256.convert(cipher).toString(),
        'size': cipher.length,
      };
    }
    final attachmentRows = tables['message_attachments'];
    if (attachmentRows is List) {
      final requiredIds = <String>{};
      for (final row in attachmentRows) {
        if (row is! Map ||
            row['id'] is! String ||
            !RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(row['id'] as String)) {
          throw const FormatException('Invalid attachment metadata.');
        }
        requiredIds.add(row['id'] as String);
      }
      if (requiredIds.length != attachmentRows.length ||
          !requiredIds.containsAll(messageAttachments.keys) ||
          !messageAttachments.keys.toSet().containsAll(requiredIds)) {
        throw const FormatException(
            'Attachment files are missing from backup.');
      }
    } else if (messageAttachments.isNotEmpty) {
      throw const FormatException('Attachment metadata is missing.');
    }
    for (final id in messageAttachments.keys.toList()..sort()) {
      final bytes = messageAttachments[id]!;
      final nonce = _random(12);
      final cipher =
          _crypt(true, key, nonce, _aad(snapshot, 'media/$id'), bytes);
      final path = 'media/$id.bin.gcm';
      archive
          .addFile(ArchiveFile(path, cipher.length, cipher)..compress = false);
      mediaEntries[id] = {
        'path': path,
        'nonce': base64Encode(nonce),
        'sha256': sha256.convert(cipher).toString(),
        'size': cipher.length,
        'plainSize': bytes.length,
      };
    }
    final manifest = <String, dynamic>{
      'format': format,
      'version': 1,
      'schemaVersion': schemaVersion,
      'ownerTeacherId': snapshot['ownerTeacherId'],
      'createdAt': snapshot['createdAt'],
      'encryption': 'AES-256-GCM',
      'kdf': 'PBKDF2-HMAC-SHA256',
      'iterations': iterations,
      'salt': base64Encode(salt),
      'entries': entries,
      'media': mediaEntries,
    };
    final manifestBytes = Uint8List.fromList(utf8.encode(jsonEncode(manifest)));
    if (manifestBytes.length > 524288) {
      throw const FormatException('Backup manifest exceeds the size limit.');
    }
    archive.addFile(
        ArchiveFile('manifest.json', manifestBytes.length, manifestBytes)
          ..compress = false);
    if (archive.files.length > maxArchiveEntries ||
        archive.files.fold<int>(0, (sum, file) => sum + file.size) >
            maxExpandedBytes) {
      throw const FormatException('Backup exceeds the archive entry limit.');
    }
    final bytes = Uint8List.fromList(ZipEncoder().encode(archive)!);
    if (bytes.length > maxArchiveBytes) {
      throw const FormatException('Backup exceeds the 24 MB limit.');
    }
    return bytes;
  }

  static Map<String, dynamic> decode(Uint8List bytes, String passphrase) {
    if (bytes.length > maxArchiveBytes || bytes.length < 22) {
      throw const FormatException('Backup file size is invalid.');
    }
    _checkStoredZip(bytes);
    final archive = ZipDecoder().decodeBytes(bytes);
    if (archive.files.length < 2 || archive.files.length > maxArchiveEntries) {
      throw const FormatException('Invalid backup archive.');
    }
    var expanded = 0;
    final files = <String, ArchiveFile>{};
    for (final file in archive.files) {
      if (!file.isFile ||
          (file.name != 'manifest.json' &&
              !RegExp(r'^data/[a-z_]+\.json\.gcm$').hasMatch(file.name) &&
              !RegExp(r'^media/[0-9a-fA-F-]{36}\.bin\.gcm$')
                  .hasMatch(file.name)) ||
          files.containsKey(file.name)) {
        throw const FormatException('Invalid backup archive entry.');
      }
      expanded += file.size;
      if (expanded > maxExpandedBytes) {
        throw const FormatException('Backup expands beyond the size limit.');
      }
      files[file.name] = file;
    }
    final manifestFile = files['manifest.json'];
    if (manifestFile == null || manifestFile.size > 524288) {
      throw const FormatException('Backup manifest is missing or oversized.');
    }
    final manifest = jsonDecode(
        utf8.decode(Uint8List.fromList(manifestFile.content as List<int>)));
    if (manifest is! Map ||
        manifest['format'] != format ||
        manifest['version'] != 1 ||
        manifest['schemaVersion'] != schemaVersion ||
        manifest['encryption'] != 'AES-256-GCM' ||
        manifest['kdf'] != 'PBKDF2-HMAC-SHA256' ||
        manifest['iterations'] != iterations ||
        manifest['ownerTeacherId'] is! String ||
        manifest['createdAt'] is! String ||
        manifest['entries'] is! Map ||
        manifest['media'] is! Map) {
      throw const FormatException('Incompatible backup version or manifest.');
    }
    final entries = Map<String, dynamic>.from(manifest['entries'] as Map);
    final mediaEntries = Map<String, dynamic>.from(manifest['media'] as Map);
    if (entries.length + mediaEntries.length != files.length - 1) {
      throw const FormatException('Backup entries do not match the manifest.');
    }
    final salt = base64Decode(manifest['salt'] as String);
    if (salt.length != 16) throw const FormatException('Invalid backup salt.');
    final key = _derive(passphrase, salt);
    final tables = <String, dynamic>{};
    for (final item in entries.entries) {
      final name = item.key;
      if (!RegExp(r'^[a-z_]+$').hasMatch(name) || item.value is! Map) {
        throw const FormatException('Invalid backup table entry.');
      }
      final entry = Map<String, dynamic>.from(item.value as Map);
      final path = 'data/$name.json.gcm';
      final file = files[path];
      if (entry['path'] != path || file == null || entry['size'] != file.size) {
        throw const FormatException('Backup entry is missing.');
      }
      final cipher = Uint8List.fromList(file.content as List<int>);
      if (sha256.convert(cipher).toString() != entry['sha256']) {
        throw const FormatException('Backup checksum failed.');
      }
      final nonce = base64Decode(entry['nonce'] as String);
      if (nonce.length != 12) {
        throw const FormatException('Invalid backup nonce.');
      }
      final plain = _crypt(false, key, nonce, _aad(manifest, name), cipher);
      final value = jsonDecode(utf8.decode(plain));
      if (value is! List) {
        throw const FormatException('Invalid backup records.');
      }
      tables[name] = value;
    }
    final attachmentRows = tables['message_attachments'];
    final attachmentSizes = <String, int>{};
    if (attachmentRows is List) {
      final ids = attachmentRows.map((row) {
        if (row is! Map || row['id'] is! String) {
          throw const FormatException('Invalid attachment metadata.');
        }
        attachmentSizes[row['id'] as String] =
            (row['size_bytes'] as num).toInt();
        return row['id'] as String;
      }).toSet();
      if (ids.length != attachmentRows.length ||
          ids.length != mediaEntries.length ||
          !ids.containsAll(mediaEntries.keys)) {
        throw const FormatException(
            'Attachment files are missing from backup.');
      }
    } else if (mediaEntries.isNotEmpty) {
      throw const FormatException('Attachment metadata is missing.');
    }
    for (final item in mediaEntries.entries) {
      final id = item.key;
      if (!RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(id) || item.value is! Map) {
        throw const FormatException('Invalid attachment entry.');
      }
      final entry = Map<String, dynamic>.from(item.value as Map);
      final path = 'media/$id.bin.gcm';
      final file = files[path];
      if (entry['path'] != path || file == null || entry['size'] != file.size) {
        throw const FormatException('Attachment entry is missing.');
      }
      final cipher = Uint8List.fromList(file.content as List<int>);
      if (sha256.convert(cipher).toString() != entry['sha256']) {
        throw const FormatException('Attachment checksum failed.');
      }
      final nonce = base64Decode(entry['nonce'] as String);
      if (nonce.length != 12) {
        throw const FormatException('Invalid attachment nonce.');
      }
      final plain =
          _crypt(false, key, nonce, _aad(manifest, 'media/$id'), cipher);
      if (plain.length != entry['plainSize'] ||
          plain.length != attachmentSizes[id]) {
        throw const FormatException('Attachment size is invalid.');
      }
    }
    return {
      'version': 1,
      'schemaVersion': schemaVersion,
      'ownerTeacherId': manifest['ownerTeacherId'],
      'createdAt': manifest['createdAt'],
      'tables': tables,
    };
  }

  static String filename(DateTime time) {
    String two(int n) => n.toString().padLeft(2, '0');
    return 'Maestro_Backup_${time.year}-${two(time.month)}-${two(time.day)}_'
        '${two(time.hour)}${two(time.minute)}${two(time.second)}.zip';
  }

  // Inspect the central directory before asking the ZIP decoder to read any
  // entry. This rejects compression bombs, ZIP64 and encrypted ZIP members.
  static void _checkStoredZip(Uint8List bytes) {
    final view = ByteData.sublistView(bytes);
    int u16(int offset) => view.getUint16(offset, Endian.little);
    int u32(int offset) => view.getUint32(offset, Endian.little);
    var end = -1;
    for (var i = bytes.length - 22; i >= max(0, bytes.length - 65557); i--) {
      if (u32(i) == 0x06054b50 && i + 22 + u16(i + 20) == bytes.length) {
        end = i;
        break;
      }
    }
    if (end < 0 ||
        u16(end + 4) != 0 ||
        u16(end + 6) != 0 ||
        u16(end + 8) != u16(end + 10) ||
        u16(end + 10) > maxArchiveEntries) {
      throw const FormatException('Invalid ZIP directory.');
    }
    final directorySize = u32(end + 12);
    final directoryOffset = u32(end + 16);
    if (directoryOffset + directorySize != end) {
      throw const FormatException('Invalid ZIP directory bounds.');
    }
    var cursor = directoryOffset;
    var total = 0;
    for (var i = 0; i < u16(end + 10); i++) {
      if (cursor + 46 > end || u32(cursor) != 0x02014b50) {
        throw const FormatException('Invalid ZIP entry.');
      }
      final flags = u16(cursor + 8);
      final method = u16(cursor + 10);
      final compressed = u32(cursor + 20);
      final expanded = u32(cursor + 24);
      final nameLength = u16(cursor + 28);
      final extraLength = u16(cursor + 30);
      final commentLength = u16(cursor + 32);
      if ((flags & 1) != 0 ||
          method != 0 ||
          compressed != expanded ||
          expanded > maxExpandedBytes) {
        throw const FormatException('Unsupported or oversized ZIP entry.');
      }
      total += expanded;
      if (total > maxExpandedBytes ||
          cursor + 46 + nameLength + extraLength + commentLength > end) {
        throw const FormatException('Backup expands beyond the size limit.');
      }
      cursor += 46 + nameLength + extraLength + commentLength;
    }
    if (cursor != end) throw const FormatException('Invalid ZIP directory.');
  }

  static Uint8List _aad(Map source, String name) => Uint8List.fromList(
      utf8.encode('$format|1|$schemaVersion|${source['ownerTeacherId']}|'
          '${source['createdAt']}|$name'));

  static Uint8List _random(int length) {
    final random = Random.secure();
    return Uint8List.fromList(
        List.generate(length, (_) => random.nextInt(256)));
  }

  static Uint8List _derive(String passphrase, Uint8List salt) {
    final kdf = PBKDF2KeyDerivator(HMac(SHA256Digest(), 64))
      ..init(Pbkdf2Parameters(salt, iterations, 32));
    return kdf.process(Uint8List.fromList(utf8.encode(passphrase)));
  }

  static Uint8List _crypt(bool encrypt, Uint8List key, Uint8List nonce,
      Uint8List aad, Uint8List input) {
    try {
      final cipher = GCMBlockCipher(AESEngine())
        ..init(encrypt, AEADParameters(KeyParameter(key), 128, nonce, aad));
      return cipher.process(input);
    } catch (_) {
      throw const FormatException('Incorrect passphrase or damaged backup.');
    }
  }
}
