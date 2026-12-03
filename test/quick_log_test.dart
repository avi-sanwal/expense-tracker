import 'dart:io';

import 'package:expense_log_app/main.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

Map<String, Object?> _decodeInsert(
  String sql,
  List<Object?> arguments,
) {
  final insert = RegExp(
    r'INSERT(?: OR \w+)? INTO "?(\w+)"?\s*\(([^)]+)\)\s*VALUES\s*\(([^)]+)\)',
    caseSensitive: false,
  ).firstMatch(sql);
  if (insert == null) throw StateError('Unexpected insert statement.');
  final columns = insert.group(2)!
      .split(',')
      .map((column) => column.replaceAll('"', '').trim())
      .toList();
  final expressions = insert.group(3)!.split(',');
  var argumentIndex = 0;
  final values = expressions.map((expression) {
    final token = expression.trim();
    if (token == '?') return arguments[argumentIndex++];
    if (token.toUpperCase() == 'NULL') return null;
    throw StateError('Unexpected insert value token.');
  });
  return Map<String, Object?>.fromIterables(columns, values);
}

void main() {
  testWidgets('Quick Log validates manual input and saves after alert review', (
    tester,
  ) async {
    HeuristicCategoriser.loadFromJsonString(
      File('assets/rules/categorisation_rules.json').readAsStringSync(),
    );
    final writes = <({String sql, List<Object?> arguments})>[];
    const databaseChannel = MethodChannel('com.tekartik.sqflite');
    const notificationChannel = MethodChannel('com.expenselog/notifications_stream');
    final oldFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(notificationChannel, (_) async => null);
    messenger.setMockMethodCallHandler(databaseChannel, (call) async {
      final arguments = call.arguments as Map<Object?, Object?>?;
      final sql = arguments?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') {
            return [{'user_version': 1}];
          }
          if (sql.contains('FROM targets')) {
            return [{'monthly_limit': 25000.0, 'yearly_limit': 300000.0}];
          }
          return <Map<String, Object?>>[];
        case 'execute':
          return null;
        case 'insert':
          writes.add((
            sql: sql,
            arguments: List<Object?>.from(arguments?['arguments'] as List),
          ));
          return writes.length;
        default:
          throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      databaseFactory = oldFactory;
      messenger.setMockMethodCallHandler(databaseChannel, null);
      messenger.setMockMethodCallHandler(notificationChannel, null);
    });

    await tester.pumpWidget(const MaterialApp(home: AppShell()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Log'));
    await tester.pumpAndSettle();
    expect(find.text('Treatment: Expense'), findsOneWidget);
    await tester.ensureVisible(find.text('Save Manual Entry'));
    await tester.tap(find.text('Save Manual Entry'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a merchant or description.'), findsOneWidget);
    expect(
      find.text(
        'Enter a positive rupee amount with no fractional paise, such as 12.50.',
      ),
      findsOneWidget,
    );
    expect(writes, isEmpty, reason: 'invalid manual input must not write');

    await tester.enterText(find.byType(TextField).first, 'Sample manual entry');
    await tester.enterText(find.byType(TextField).last, 'Infinity');
    await tester.tap(find.text('Save Manual Entry'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Enter a positive rupee amount with no fractional paise, such as 12.50.',
      ),
      findsOneWidget,
    );
    expect(writes, isEmpty, reason: 'invalid manual input must not write');

    await tester.enterText(find.byType(TextField).last, '24.501');
    await tester.tap(find.text('Save Manual Entry'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Enter a positive rupee amount with no fractional paise, such as 12.50.',
      ),
      findsOneWidget,
    );
    expect(writes, isEmpty, reason: 'invalid manual input must not write');

    for (final invalidAmount in ['0', '-1']) {
      await tester.enterText(find.byType(TextField).last, invalidAmount);
      await tester.tap(find.text('Save Manual Entry'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Enter a positive rupee amount with no fractional paise, such as 12.50.',
        ),
        findsOneWidget,
      );
      expect(writes, isEmpty, reason: 'invalid manual input must not write');
    }

    await tester.enterText(find.byType(TextField).last, '24.51');
    await tester.tap(find.text('Save Manual Entry'));
    await tester.pumpAndSettle();
    final manualWrites = writes
        .where((write) => write.sql.contains('ledger_entries'))
        .toList();
    expect(manualWrites, hasLength(1));
    expect(
      writes.where((write) => write.sql.contains('transactions')),
      isEmpty,
      reason: 'manual Quick Log has no legacy transaction fallback',
    );
    final manualWrite = manualWrites.single;
    final entry = _decodeInsert(manualWrite.sql, manualWrite.arguments);
    expect(entry['minor_units'], -2451);
    expect(entry['currency_code'], 'INR');
    expect(entry['currency_precision'], 2);
    expect(entry['source'], 'manual');
    expect(
      entry['source_date_precision'],
      LedgerEntryDatePrecision.calendarDate.name,
    );
    final sourceDate = entry['source_date']! as String;
    expect(sourceDate, matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')));
    final capturedAt = DateTime.parse(entry['captured_at']! as String);
    expect(capturedAt.isUtc, isTrue);
    final capturedLocalDate = capturedAt.toLocal();
    expect(
      sourceDate,
      '${capturedLocalDate.year.toString().padLeft(4, '0')}-'
      '${capturedLocalDate.month.toString().padLeft(2, '0')}-'
      '${capturedLocalDate.day.toString().padLeft(2, '0')}',
    );
    expect(entry['selected_treatment'], LedgerEntryTreatment.expense.name);
    expect(entry['selected_account_id'], isNull);
    expect(entry['selected_category_id'], isNull);
    expect(entry['needs_review'], 0);
    expect(entry['merchant_label'], 'Sample manual entry');
    expect(
      entry['id'],
      matches(RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
      )),
    );
    expect(find.text('Expense saved.'), findsOneWidget);

    await tester.tap(find.text('Log'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paste alert'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Sample invalid alert');
    await tester.tap(find.text('Preview Alert'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not read a transaction'), findsOneWidget);
    expect(writes.where((write) => write.sql.contains('transactions')), isEmpty);

    await tester.enterText(
      find.byType(TextField),
      'Rs. 459.50 debited towards SAMPLE HOTEL',
    );
    await tester.tap(find.text('Preview Alert'));
    await tester.pumpAndSettle();
    expect(find.text('SAMPLE HOTEL'), findsOneWidget);
    expect(find.text('\u20b9459.50'), findsOneWidget);
    expect(
      writes.where((write) => write.sql.contains('ledger_entries')),
      hasLength(1),
      reason: 'preview must not save a pasted alert',
    );

    await tester.tap(find.text('Save Alert'));
    await tester.pumpAndSettle();
    final alertWrites = writes
        .where((write) => write.sql.contains('ledger_entries'))
        .toList();
    expect(alertWrites, hasLength(2));
    expect(
      writes.where((write) => write.sql.contains('transactions')),
      isEmpty,
      reason: 'pasted alerts use the ledger without a legacy fallback',
    );
    final alertWrite = alertWrites.last;
    final alertEntry = _decodeInsert(alertWrite.sql, alertWrite.arguments);
    expect(alertEntry['minor_units'], -45950);
    expect(alertEntry['source'], 'pastedAlert');
    expect(alertEntry['source_date'], isNull);
    expect(alertEntry['source_date_precision'], isNull);
    expect(alertEntry['selected_treatment'], isNull);
    expect(alertEntry['selected_account_id'], isNull);
    expect(alertEntry['selected_category_id'], isNull);
    expect(alertEntry['needs_review'], 1);
    expect(alertEntry['possible_duplicate'], 0);
    expect(alertEntry['merchant_label'], 'SAMPLE HOTEL');
  });
}
