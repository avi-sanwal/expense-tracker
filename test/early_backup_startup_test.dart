import 'dart:convert';
import 'dart:io';

import 'package:expense_log_app/main.dart';
import 'package:expense_log_app/ui/screens/setup_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  testWidgets('restore after Back clears selected apps before replacing and reloads targets', (tester) async {
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    const dbChannel = MethodChannel('com.tekartik.sqflite');
    const control = MethodChannel('com.expenselog/notifications_control');
    const documents = MethodChannel('com.expenselog/backup_document');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final directory = Directory.systemTemp.createTempSync('expense_backup_test_');
    final file = File('${directory.path}/sample.json')..writeAsStringSync(jsonEncode({
      'format': 'expense-log-v1', 'version': 1,
      'targets': {'monthly': 12000, 'yearly': 144000},
      'categories': [], 'accounts': [], 'instruments': [], 'entries': [],
      'duplicate_reviews': [], 'transfers': [], 'payment_components': [],
      'refund_links': [], 'category_rules': [],
    }));
    var step = 'welcome';
    var monthly = 25000.0;
    var yearly = 300000.0;
    String? telemetry = 'previous consent';
    String? lookup = 'allow';
    String? sharing = 'allow';
    var selected = <String>['sample.bank'];
    var failClear = true;
    final events = <String>[];
    var restoredCommitted = false;
    var readWhilePreviewOpen = false;
    var transactionId = 0;
    messenger.setMockMethodCallHandler(dbChannel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      final values = List<Object?>.from(args?['arguments'] as List? ?? []);
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute':
          if (sql.startsWith('BEGIN')) return {'transactionId': ++transactionId};
          if (sql.startsWith('COMMIT')) {
            events.add('commit');
            if (events.contains('replace')) restoredCommitted = true;
          }
          return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.startsWith('PRAGMA table_info')) return [
            {'name': 'confirmed_savings_counterparty_id'},
            {'name': 'automatic_category_id'}, {'name': 'category_override'},
            {'name': 'category_needs_review'},
          ];
          if (sql.contains('FROM app_preferences')) return [{
            'id': 1, 'setup_completed': 0, 'setup_step': step,
            'assistance_choice': null, 'telemetry_endpoint': telemetry,
            'merchant_lookup_choice': lookup, 'merchant_share_choice': sharing,
          }];
          if (sql.contains('FROM targets')) {
            if (restoredCommitted && find.text('Restore preview').evaluate().isNotEmpty) {
              readWhilePreviewOpen = true;
            }
            return [{'monthly_limit': monthly, 'yearly_limit': yearly}];
          }
          return <Map<String, Object?>>[];
        case 'update':
          if (sql.startsWith('DELETE FROM ledger_')) events.add('replace');
          if (sql.startsWith('UPDATE targets')) {
            monthly = (values[0] as num).toDouble();
            yearly = (values[1] as num).toDouble();
          }
          if (sql.startsWith('UPDATE app_preferences') && sql.contains('setup_step = ?')) {
            step = values.first as String;
          }
          if (sql.startsWith('UPDATE app_preferences') && sql.contains('telemetry_endpoint')) {
            telemetry = null; lookup = null; sharing = null;
          }
          return 1;
        case 'insert': return 1;
        case 'closeDatabase': return null;
        default: throw StateError('Unexpected database operation');
      }
    });
    messenger.setMockMethodCallHandler(control, (call) async {
      switch (call.method) {
        case 'hasNotificationAccess': return true;
        case 'getSelectedNotificationAppLabels': return selected.isEmpty ? <String>[] : ['Sample bank'];
        case 'setNotificationApps':
          if (failClear) {
            events.add('clear-failed');
            throw PlatformException(code: 'unavailable');
          }
          selected = List<String>.from(call.arguments as List);
          events.add('clear');
          return null;
        default: throw StateError('Unexpected notification operation');
      }
    });
    messenger.setMockMethodCallHandler(documents, (call) async {
      if (call.method == 'pick') return {'status': 'ready', 'path': file.path};
      if (call.method == 'release') return {'status': 'released'};
      throw StateError('Unexpected document operation');
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(dbChannel, null);
      messenger.setMockMethodCallHandler(control, null);
      messenger.setMockMethodCallHandler(documents, null);
      databaseFactory = previousFactory;
      directory.deleteSync(recursive: true);
    });

    Future<void> choose() async {
      await tester.runAsync(() async {
        await tester.tap(find.text('Choose backup to restore'));
        for (var i = 0; i < 100 && find.text('Restore preview').evaluate().isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });
      await tester.pumpAndSettle();
      expect(find.text('Restore preview'), findsOneWidget);
    }

    Future<void> tapAction(String label) async {
      final action = find.text(label);
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      await tester.tap(action);
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(const ExpenseLogApp());
    await tester.pumpAndSettle();
    await tapAction('Continue');
    expect(find.text('Selected apps: Sample bank'), findsOneWidget);
    await tapAction('Back');
    events.clear();
    final openRestore = find.text('Restore from backup');
    await tester.ensureVisible(openRestore);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(openRestore);
      for (var i = 0; i < 100 && find.text('Choose backup to restore').evaluate().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
    expect(find.text('Choose backup to restore'), findsOneWidget);
    await choose();
    await tapAction('Cancel restore');
    expect(selected, ['sample.bank']);
    expect(monthly, 25000);
    expect(events, isEmpty);
    await choose();
    await tapAction('Restore and replace');
    expect(events, ['clear-failed']);
    expect(monthly, 25000);
    expect(find.textContaining('Your data was not replaced.'), findsOneWidget);
    failClear = false;
    events.clear();
    await tapAction('Restore and replace');
    expect(events.first, 'clear');
    expect(events, contains('replace'));
    expect(events.indexOf('clear'), lessThan(events.indexOf('replace')));
    expect(readWhilePreviewOpen, isTrue);
    expect(selected, isEmpty);
    expect(telemetry, isNull);
    expect(lookup, isNull);
    expect(sharing, isNull);
    expect(find.text('Welcome to Expense Log'), findsOneWidget);
    await tester.runAsync(() async {
      for (var i = 0; i < 100; i++) {
        final setup = find.byType(SetupScreen);
        if (setup.evaluate().isNotEmpty && !tester.widget<SetupScreen>(setup).restoreBusy) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
    expect(tester.widget<SetupScreen>(find.byType(SetupScreen)).restoreBusy, isFalse);
    expect(find.text('Continue').hitTestable(), findsOneWidget);
    await tapAction('Continue');
    await tapAction('Continue');
    await tapAction('Skip assistance');
    await tapAction('Skip accounts');
    await tapAction('Skip statement');
    expect(find.widgetWithText(TextFormField, 'Monthly limit (\u20b9)'), findsOneWidget);
    expect(tester.widget<TextFormField>(find.widgetWithText(TextFormField, 'Monthly limit (\u20b9)')).controller!.text, '12000');
  });
}
