import 'dart:async';
import 'dart:io';

import 'package:expense_log_app/core/backup/restore_coordinator.dart';
import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:expense_log_app/ui/screens/early_backup_restore_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'v1_backup_test.dart' show sampleBackup, readBackup;

Future<void> tapAction(WidgetTester tester, String label) async {
  final action = find.text(label);
  await tester.ensureVisible(action);
  await tester.pumpAndSettle();
  await tester.tap(action);
  await tester.pumpAndSettle();
}

void main() {
  final catalog = BuiltInCategoryCatalog.fromJsonString(
    File(BuiltInCategoryCatalog.assetPath).readAsStringSync());

  testWidgets('reading and restoring have visible live progress', (tester) async {
    final backup = (await tester.runAsync(() => readBackup(sampleBackup())))!;
    final choose = Completer<void>();
    final restore = Completer<void>();
    final coordinator = RestoreCoordinator(
      catalog: catalog, pauseNotifications: () async {}, pauseTelemetry: () async {},
      clearSelectedApps: () async {}, replace: (_) => restore.future,
      reload: () async { throw StateError('sample'); },
      resume: ({required selectionClearAttempted, required selectionCleared,
        required dataReplaced, required reloadSucceeded}) async {},
    );
    await tester.pumpWidget(MaterialApp(home: EarlyBackupRestoreScreen(
      catalog: catalog, chooseBackup: () async { await choose.future; return backup; },
      coordinator: coordinator,
    )));
    await tester.tap(find.text('Choose backup to restore'));
    await tester.pump();
    expect(find.text('Reading backup...'), findsOneWidget);
    expect(find.ancestor(of: find.text('Reading backup...'), matching:
        find.byWidgetPredicate((widget) => widget is Semantics && widget.properties.liveRegion == true)), findsOneWidget);
    choose.complete();
    await tester.pumpAndSettle();
    final action = find.text('Restore and replace');
    await tester.ensureVisible(action);
    await tester.pumpAndSettle();
    await tester.tap(action);
    await tester.pump();
    expect(find.text('Restoring backup...'), findsOneWidget);
    expect(find.ancestor(of: find.text('Restoring backup...'), matching:
        find.byWidgetPredicate((widget) => widget is Semantics && widget.properties.liveRegion == true)), findsOneWidget);
    restore.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('preview is required and replacement failure reports cleared selections', (tester) async {
    final data = sampleBackup();
    final entry = (data['entries'] as List).single;
    entry['automatic_category_id'] = entry['selected_category_id'];
    entry['category_override'] = true;
    entry['confirmed_savings_counterparty_id'] = null;
    final backup = (await tester.runAsync(() => readBackup(data)))!;
    final calls = <String>[];
    final coordinator = RestoreCoordinator(
      catalog: catalog,
      pauseNotifications: () async {}, pauseTelemetry: () async {},
      clearSelectedApps: () async { calls.add('clear'); },
      replace: (_) async { calls.add('replace'); throw StateError('private'); },
      reload: () async {},
      resume: ({required selectionClearAttempted, required selectionCleared,
        required dataReplaced, required reloadSucceeded}) async {},
    );
    await tester.pumpWidget(MaterialApp(home: EarlyBackupRestoreScreen(
      catalog: catalog, chooseBackup: () async => backup, coordinator: coordinator,
    )));
    expect(find.text('Restore and replace'), findsNothing);
    await tester.tap(find.text('Choose backup to restore'));
    await tester.pumpAndSettle();
    expect(find.text('Restore preview'), findsOneWidget);
    expect(calls, isEmpty);
    await tapAction(tester, 'Restore and replace');
    expect(calls, ['clear', 'replace']);
    expect(find.text('Restore failed. Your data was not replaced. The notification app selection was cleared; choose apps again if needed.'), findsOneWidget);
    expect(find.textContaining('private'), findsNothing);
  });

  testWidgets('a cancelled chooser does not show a restore action', (tester) async {
    final coordinator = RestoreCoordinator(
      catalog: catalog, pauseNotifications: () async {}, pauseTelemetry: () async {},
      clearSelectedApps: () async {}, replace: (_) async {}, reload: () async {},
      resume: ({required selectionClearAttempted, required selectionCleared,
        required dataReplaced, required reloadSucceeded}) async {},
    );
    await tester.pumpWidget(MaterialApp(home: EarlyBackupRestoreScreen(
      catalog: catalog, chooseBackup: () async => null, coordinator: coordinator,
    )));
    await tester.tap(find.text('Choose backup to restore'));
    await tester.pumpAndSettle();
    expect(find.text('Restore and replace'), findsNothing);
  });

  testWidgets('reload failure reports that replacement already completed', (tester) async {
    final data = sampleBackup();
    final entry = (data['entries'] as List).single;
    entry['automatic_category_id'] = entry['selected_category_id'];
    entry['category_override'] = true;
    entry['confirmed_savings_counterparty_id'] = null;
    final backup = (await tester.runAsync(() => readBackup(data)))!;
    var replaced = false;
    final coordinator = RestoreCoordinator(
      catalog: catalog, pauseNotifications: () async {}, pauseTelemetry: () async {},
      clearSelectedApps: () async {}, replace: (_) async { replaced = true; },
      reload: () async { throw StateError('private'); },
      resume: ({required selectionClearAttempted, required selectionCleared,
        required dataReplaced, required reloadSucceeded}) async {},
    );
    await tester.pumpWidget(MaterialApp(home: EarlyBackupRestoreScreen(
      catalog: catalog, chooseBackup: () async => backup, coordinator: coordinator,
    )));
    await tester.tap(find.text('Choose backup to restore'));
    await tester.pumpAndSettle();
    await tapAction(tester, 'Restore and replace');
    expect(replaced, isTrue);
    expect(find.text('Backup restored, but the app could not refresh. Restart the app and check notification settings.'), findsOneWidget);
    expect(find.text('Restore and replace'), findsNothing);
    expect(find.textContaining('private'), findsNothing);
  });

  testWidgets('clear failure prevents replacement and reports uncertain selection', (tester) async {
    final data = sampleBackup();
    final entry = (data['entries'] as List).single;
    entry['automatic_category_id'] = entry['selected_category_id'];
    entry['category_override'] = true;
    entry['confirmed_savings_counterparty_id'] = null;
    final backup = (await tester.runAsync(() => readBackup(data)))!;
    var replaced = false;
    final coordinator = RestoreCoordinator(
      catalog: catalog, pauseNotifications: () async {}, pauseTelemetry: () async {},
      clearSelectedApps: () async { throw StateError('private'); },
      replace: (_) async { replaced = true; }, reload: () async {},
      resume: ({required selectionClearAttempted, required selectionCleared,
        required dataReplaced, required reloadSucceeded}) async {},
    );
    await tester.pumpWidget(MaterialApp(home: EarlyBackupRestoreScreen(
      catalog: catalog, chooseBackup: () async => backup, coordinator: coordinator,
    )));
    await tester.tap(find.text('Choose backup to restore'));
    await tester.pumpAndSettle();
    await tapAction(tester, 'Restore and replace');
    expect(replaced, isFalse);
    expect(find.text('Could not clear the notification app selection. Your data was not replaced. The selection may have changed; choose apps again if needed.'), findsOneWidget);
  });
}
