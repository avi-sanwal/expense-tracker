import 'dart:async';
import 'dart:io';

import 'package:expense_log_app/core/backup/restore_coordinator.dart';
import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

import 'v1_backup_test.dart' show readBackup, sampleBackup;

void main() {
  final catalog = BuiltInCategoryCatalog.fromJsonString(
    File(BuiltInCategoryCatalog.assetPath).readAsStringSync(),
  );
  test('drains before clear and replacement, then reloads and resumes', () async {
    final backup = await readBackup(sampleBackup());
    final calls = <String>[];
    final coordinator = RestoreCoordinator(
      catalog: catalog,
      pauseNotifications: () async { calls.add('notifications'); },
      pauseTelemetry: () async { calls.add('telemetry'); },
      clearSelectedApps: () async { calls.add('clear'); },
      replace: (_) async { calls.add('replace'); },
      reload: () async { calls.add('reload'); },
      resume: ({required selectionClearAttempted, required selectionCleared, required dataReplaced, required reloadSucceeded}) async {
        expect(dataReplaced, isTrue);
        expect(reloadSucceeded, isTrue);
        calls.add('resume');
      },
    );
    final result = await coordinator.restore(backup);
    expect(result.failure, isNull);
    expect(result.selectionCleared, isTrue);
    expect(result.dataReplaced, isTrue);
    expect(result.resumed, isTrue);
    expect(calls, ['notifications', 'telemetry', 'clear', 'replace', 'reload', 'resume']);
  });

  test('reports cleared selections when replacement fails and releases only once', () async {
    final backup = await readBackup(sampleBackup());
    final pauseGate = Completer<void>();
    final calls = <String>[];
    final coordinator = RestoreCoordinator(
      catalog: catalog,
      pauseNotifications: () => pauseGate.future,
      pauseTelemetry: () async {},
      clearSelectedApps: () async { calls.add('clear'); },
      replace: (_) async { calls.add('replace'); throw StateError('private detail'); },
      reload: () async { calls.add('reload'); },
      resume: ({required selectionClearAttempted, required selectionCleared, required dataReplaced, required reloadSucceeded}) async {
        expect(dataReplaced, isFalse);
        expect(reloadSucceeded, isFalse);
        calls.add('resume');
      },
    );
    final first = coordinator.restore(backup);
    expect((await coordinator.restore(backup)).failure, RestoreFailure.busy);
    pauseGate.complete();
    final result = await first;
    expect(result.failure, RestoreFailure.replace);
    expect(result.selectionClearAttempted, isTrue);
    expect(result.selectionCleared, isTrue);
    expect(result.dataReplaced, isFalse);
    expect(result.resumed, isTrue);
    expect(calls, ['clear', 'replace', 'resume']);
  });

  test('clear failure is uncertain and prevents replacement', () async {
    final backup = await readBackup(sampleBackup());
    var replaced = false;
    final coordinator = RestoreCoordinator(
      catalog: catalog,
      pauseNotifications: () async {}, pauseTelemetry: () async {},
      clearSelectedApps: () async { throw StateError('sample'); },
      replace: (_) async { replaced = true; }, reload: () async {},
      resume: ({required selectionClearAttempted, required selectionCleared, required dataReplaced, required reloadSucceeded}) async {},
    );
    final result = await coordinator.restore(backup);
    expect(result.failure, RestoreFailure.clearSelection);
    expect(result.selectionClearAttempted, isTrue);
    expect(result.selectionCleared, isFalse);
    expect(replaced, isFalse);
  });
}
