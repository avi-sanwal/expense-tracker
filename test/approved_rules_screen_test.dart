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
    expect(find.text('Sample private category - All accounts'), findsOneWidget);
    await tester.tap(find.byTooltip('Delete approved rule for sample shop - All accounts'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(exists, isTrue);
    await tester.tap(find.byTooltip('Delete approved rule for sample shop - All accounts'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(exists, isFalse);
    expect(find.text('No approved local rules.'), findsOneWidget);
  });
}
