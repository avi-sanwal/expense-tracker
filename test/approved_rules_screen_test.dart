import 'package:expense_log_app/ui/screens/category_rules_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  testWidgets('approved local rules show their category and scope and require deletion confirmation', (tester) async {
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previous = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    var exists = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>? ?? {};
      final sql = args['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute': return sql.startsWith('BEGIN') ? {'transactionId': 1} : null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_category_rules')) return exists ? [{
            'normalized_key': 'sample shop', 'account_id': null,
            'category_id': 'private-id', 'origin': 'userWritten',
          }] : <Map<String, Object?>>[];
          if (sql.contains('FROM ledger_categories')) return [{
            'id': 'private-id', 'name': 'Sample private category', 'primary_label': 'Personal',
            'is_builtin': 0, 'reporting_label_override': null,
          }];
          if (sql.contains('FROM ledger_accounts')) return <Map<String, Object?>>[];
        case 'update':
          if (sql.startsWith('DELETE FROM ledger_category_rules')) {
            if (!exists) return 0;
            exists = false;
            return 1;
          }
      }
      throw StateError('Unexpected database operation');
    });
    addTearDown(() { messenger.setMockMethodCallHandler(channel, null); databaseFactory = previous; });
    await tester.pumpWidget(const MaterialApp(home: CategoryRulesScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Approved local rules'), findsOneWidget);
    expect(find.text('sample shop'), findsOneWidget);
    expect(find.text('Category: Sample private category'), findsOneWidget);
    expect(find.text('Scope: All accounts'), findsOneWidget);
    await tester.tap(find.byTooltip('Delete approved rule. Merchant: "sample shop". Category: "Sample private category". Scope: "All accounts"'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(exists, isTrue);
    await tester.tap(find.byTooltip('Delete approved rule. Merchant: "sample shop". Category: "Sample private category". Scope: "All accounts"'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(exists, isFalse);
    expect(find.text('No approved local rules.'), findsOneWidget);
  });

  testWidgets('identical labels use private ordinals and delete the chosen slot', (tester) async {
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previous = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    final rules = <Map<String, Object?>>[
      {'normalized_key': 'sample', 'account_id': 'account-0001', 'category_id': 'category-0001', 'origin': 'userWritten'},
      {'normalized_key': 'sample', 'account_id': 'account-0002', 'category_id': 'category-0002', 'origin': 'userWritten'},
    ];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>? ?? {};
      final sql = args['sql'] as String? ?? '';
      final values = args['arguments'] as List? ?? [];
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute': return sql.startsWith('BEGIN') ? {'transactionId': 1} : null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_category_rules')) return rules.map(Map<String, Object?>.of).toList();
          if (sql.contains('FROM ledger_categories')) return [
            for (final id in ['category-0001', 'category-0002'])
              {'id': id, 'name': 'Lessons', 'primary_label': 'Personal', 'is_builtin': 0},
            {'id': 'category-9999', 'name': 'Lessons (1)', 'primary_label': 'Personal', 'is_builtin': 0},
          ];
          if (sql.contains('FROM ledger_accounts')) return [
            for (final id in ['account-0001', 'account-0002'])
              {'id': id, 'type': 'bankSavings', 'currency': 'INR', 'alias': 'Bank', 'suffix': '1234'},
            {'id': 'account-9999', 'type': 'bankSavings', 'currency': 'INR', 'alias': 'Bank - ending 1234 (1)', 'suffix': null},
          ];
        case 'update':
          if (sql.startsWith('DELETE FROM ledger_category_rules')) {
            final before = rules.length;
            rules.removeWhere((row) => values.contains(row['account_id']) && values.contains(row['category_id']));
            return before - rules.length;
          }
      }
      throw StateError('Unexpected database operation');
    });
    addTearDown(() { messenger.setMockMethodCallHandler(channel, null); databaseFactory = previous; });
    await tester.pumpWidget(const MaterialApp(home: CategoryRulesScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Category: Lessons (2)'), findsOneWidget);
    expect(find.text('Scope: Bank - ending 1234 (2)'), findsOneWidget);
    expect(find.text('Category: Lessons (3)'), findsOneWidget);
    expect(find.text('Scope: Bank - ending 1234 (3)'), findsOneWidget);
    for (final id in ['account-0001', 'account-0002', 'category-0001', 'category-0002']) {
      expect(find.textContaining(id), findsNothing);
    }
    await tester.tap(find.byTooltip('Delete approved rule. Merchant: "sample". Category: "Lessons (3)". Scope: "Bank - ending 1234 (3)"'));
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byType(AlertDialog), matching: find.textContaining('Category: Lessons (3)')), findsOneWidget);
    expect(find.descendant(of: find.byType(AlertDialog), matching: find.textContaining('Scope: Bank - ending 1234 (3)')), findsOneWidget);
    expect(find.textContaining('account-0002'), findsNothing);
    expect(find.textContaining('category-0002'), findsNothing);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(rules.single['account_id'], 'account-0001');
  });

  testWidgets('delete actions distinguish category and scope containing separators', (tester) async {
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previous = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>? ?? {};
      final sql = args['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute': return sql.startsWith('BEGIN') ? {'transactionId': 1} : null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_category_rules')) return [
            {'normalized_key': 'sample', 'account_id': 'account-1', 'category_id': 'category-1', 'origin': 'userWritten'},
            {'normalized_key': 'sample', 'account_id': 'account-2', 'category_id': 'category-2', 'origin': 'userWritten'},
          ];
          if (sql.contains('FROM ledger_categories')) return [
            {'id': 'category-1', 'name': 'A', 'primary_label': 'Personal', 'is_builtin': 0},
            {'id': 'category-2', 'name': 'A - B', 'primary_label': 'Personal', 'is_builtin': 0},
          ];
          if (sql.contains('FROM ledger_accounts')) return [
            {'id': 'account-1', 'type': 'bankSavings', 'currency': 'INR', 'alias': 'B - C'},
            {'id': 'account-2', 'type': 'bankSavings', 'currency': 'INR', 'alias': 'C'},
          ];
      }
      throw StateError('Unexpected database operation');
    });
    addTearDown(() { messenger.setMockMethodCallHandler(channel, null); databaseFactory = previous; });
    await tester.pumpWidget(const MaterialApp(home: CategoryRulesScreen()));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Delete approved rule. Merchant: "sample". Category: "A". Scope: "B - C"'), findsOneWidget);
    expect(find.byTooltip('Delete approved rule. Merchant: "sample". Category: "A - B". Scope: "C"'), findsOneWidget);
    await tester.tap(find.byTooltip('Delete approved rule. Merchant: "sample". Category: "A - B". Scope: "C"'));
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byType(AlertDialog), matching: find.textContaining('Category: A - B\nScope: C')), findsOneWidget);
  });
}
