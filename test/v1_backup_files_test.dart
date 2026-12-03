import 'dart:convert';
import 'dart:async';
import 'dart:io';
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
    final invalid = V1BackupFiles(chooseStream: () async => BackupInput(
      stream: Stream.value(utf8.encode('{')), release: () async {},
    ));
    await expectLater(invalid.choose(), throwsFormatException);
  });

  test('limits streamed data and reports platform failure without raw details', () async {
    final oversized = V1BackupFiles(chooseStream: () async => BackupInput(
        stream: Stream.value(List<int>.filled(V1Backup.maxBytes + 1, 32)), release: () async {}));
    await expectLater(oversized.choose(), throwsFormatException);
    final unavailable = V1BackupFiles(chooseStream: () async =>
        throw PlatformException(code: 'sample', message: 'private detail'));
    await expectLater(unavailable.choose(), throwsA(isA<BackupFileUnavailable>()));
    final backup = await readBackup(sampleBackup());
    final saveFailure = V1BackupFiles(chooseStream: () async => null,
      saveFile: (_) async => throw PlatformException(code: 'sample', message: 'private detail'));
    await expectLater(saveFailure.save(backup), throwsA(isA<BackupFileUnavailable>()));
  });

  test('Android picked input is released after success and malformed input', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('com.expenselog/backup_document');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final directory = await Directory.systemTemp.createTemp('backup-input-test');
    final file = File('${directory.path}/sample.json');
    var releases = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'pick') return {'status': 'ready', 'path': file.path};
      if (call.method == 'release') {
        expect(call.arguments, {'path': file.path});
        releases++;
        return {'status': 'released'};
      }
      throw StateError('Unexpected operation');
    });
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      await directory.delete(recursive: true);
    });
    final backup = await readBackup(sampleBackup());
    await file.writeAsString(backup.encode());
    final files = V1BackupFiles(chooseStream: chooseAndroidBackup);
    expect((await files.choose())?.encode(), backup.encode());
    expect(releases, 1);
    await file.writeAsString('{');
    await expectLater(files.choose(), throwsFormatException);
    expect(releases, 2);
  });

  test('Android cancellation and refusal are safe, and release is awaited', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('com.expenselog/backup_document');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final directory = await Directory.systemTemp.createTemp('backup-input-test');
    final file = File('${directory.path}/sample.json');
    await file.writeAsString('{');
    var status = 'cancelled';
    final releaseStarted = Completer<void>();
    final releaseDone = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'pick') return {'status': status, if (status == 'ready') 'path': file.path};
      if (call.method == 'release') {
        releaseStarted.complete();
        await releaseDone.future;
        return {'status': 'cleanup_failed'};
      }
      throw StateError('Unexpected operation');
    });
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      await directory.delete(recursive: true);
    });
    final files = V1BackupFiles(chooseStream: chooseAndroidBackup);
    expect(await files.choose(), isNull);
    status = 'too_large';
    await expectLater(files.choose(), throwsA(isA<BackupFileUnavailable>()));
    status = 'ready';
    final choice = files.choose();
    await releaseStarted.future;
    releaseDone.complete();
    await expectLater(choice, throwsA(isA<BackupFileUnavailable>()));
  });
}
