import 'dart:io';

import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:expense_log_app/ui/widgets/quick_log_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  testWidgets('Quick Log saves one expense to the ledger in exact paise', (
    tester,
  ) async {
    HeuristicCategoriser.loadFromJsonString(
      File('assets/rules/categorisation_rules.json').readAsStringSync(),
    );
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final oldFactory = databaseFactoryOrNull;
    final ledgerRows = <Map<String, Object?>>[];
    var oldTransactionInserts = 0;

    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          return {'id': 1};
        case 'execute':
          if (sql.startsWith('BEGIN')) return {'transactionId': 1};
          return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          return <Map<String, Object?>>[];
        case 'insert':
          if (sql.startsWith('INSERT INTO transactions ')) {
            oldTransactionInserts++;
          }
          final ledgerInsert = RegExp(
            r'^INSERT INTO ledger_entries\s*\(([^)]+)\)\s*VALUES\s*\(([^)]+)\)',
          ).firstMatch(sql);
          if (ledgerInsert != null) {
            final columns = ledgerInsert.group(1)!.split(',').map((c) => c.trim());
            final tokens = ledgerInsert.group(2)!.split(',');
            final values = List<Object?>.from(args!['arguments'] as List);
            var valueIndex = 0;
            final row = Map<String, Object?>.fromIterables(columns, tokens.map((token) {
              switch (token.trim().toUpperCase()) {
                case '?': return values[valueIndex++];
                case 'NULL': return null;
                default: throw StateError('Unexpected ledger insert value token.');
              }
            }));
            expect(valueIndex, values.length);
            ledgerRows.add(row);
          }
          return 1;
        default:
          throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      databaseFactory = oldFactory;
      messenger.setMockMethodCallHandler(channel, null);
    });

    String? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showQuickLogSheet(context, learnedRules: {});
              },
              child: const Text('Open Quick Log'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open Quick Log'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, 'Sample manual entry');
    await tester.enterText(find.byType(TextField).last, '24.51');
    final save = find.text('Save Manual Entry');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect(result, 'Expense saved.');
    expect(oldTransactionInserts, 0, reason: 'Quick Log must use the ledger');
    expect(ledgerRows, hasLength(1));
    expect(ledgerRows.single['minor_units'], isA<int>());
    expect(ledgerRows.single['minor_units'], -2451);
    expect(ledgerRows.single['currency_code'], 'INR');
    expect(ledgerRows.single['currency_precision'], 2);
    expect(ledgerRows.single['source'], 'manual');
  });
}
