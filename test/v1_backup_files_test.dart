import 'dart:convert';
import 'dart:typed_data';

import 'package:expense_log_app/core/backup/v1_backup_files.dart';
import 'package:expense_log_app/models/v1_backup.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'v1_backup_test.dart' show readBackup, sampleBackup;

void main() {
  test('picker cancellation is distinct from saved data and invalid input', () async {
    final backup = await readBackup(sampleBackup());
    Uint8List? saved;
    final files = V1BackupFiles(
      chooseStream: () async => null,
      saveFile: (bytes) async { saved = bytes; return true; },
    );
    expect(await files.choose(), isNull);
    expect(await files.save(backup), isTrue);
    expect(jsonDecode(utf8.decode(saved!)), jsonDecode(backup.encode()));
    final cancelled = V1BackupFiles(chooseStream: () async => null, saveFile: (_) async => false);
    expect(await cancelled.save(backup), isFalse);
    final invalid = V1BackupFiles(chooseStream: () async => Stream.value(utf8.encode('{')));
    await expectLater(invalid.choose(), throwsFormatException);
  });

  test('limits streamed data and reports platform failure without raw details', () async {
    final oversized = V1BackupFiles(chooseStream: () async =>
        Stream.value(List<int>.filled(V1Backup.maxBytes + 1, 32)));
    await expectLater(oversized.choose(), throwsFormatException);
    final unavailable = V1BackupFiles(chooseStream: () async =>
        throw PlatformException(code: 'sample', message: 'private detail'));
    await expectLater(unavailable.choose(), throwsA(isA<BackupFileUnavailable>()));
    final backup = await readBackup(sampleBackup());
    final saveFailure = V1BackupFiles(chooseStream: () async => null,
      saveFile: (_) async => throw PlatformException(code: 'sample', message: 'private detail'));
    await expectLater(saveFailure.save(backup), throwsA(isA<BackupFileUnavailable>()));
  });
}
