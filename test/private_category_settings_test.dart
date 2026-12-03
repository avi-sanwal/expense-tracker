import 'package:expense_log_app/ui/screens/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  testWidgets('manage private categories and reporting labels from Settings', (tester) async {
    final fixture = _CategoryDatabase();
    fixture.install();
    await tester.pumpWidget(MaterialApp(home: Scaffold(
      body: SettingsScreen(monthlyLimit: 100, yearlyLimit: 1000, onUpdated: () {}),
    )));
    await tester.pumpAndSettle();

    Future<void> tapVisible(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tapVisible(find.text('Categories'));
    expect(find.text('Private categories'), findsOneWidget);
    expect(find.text('Built-in categories'), findsOneWidget);
    await tapVisible(find.text('Add private category'));
    await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Lessons');
    await tester.enterText(find.widgetWithText(TextField, 'Reporting label'), 'Family');
    await tapVisible(find.text('Save'));
    final id = fixture.rows.values.singleWhere((row) => row['name'] == 'Lessons')['id'] as String;
    final row = find.byKey(ValueKey('category-$id'));
    expect(row, findsOneWidget);

    Finder action(String tooltip) => find.descendant(of: row, matching: find.byTooltip(tooltip));
    await tapVisible(action('Edit category'));
    await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Music lessons');
    await tapVisible(find.text('Save'));
    expect(fixture.rows[id]!['name'], 'Music lessons');
    expect(find.byKey(ValueKey('category-$id')), findsOneWidget);

    await tapVisible(action('Edit reporting label'));
    expect(find.text('Picker name stays the same'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Reporting label'), 'Learning');
    await tapVisible(find.text('Cancel'));
    expect(fixture.rows[id]!['reporting_label_override'], isNull);
    await tapVisible(action('Edit reporting label'));
    await tester.enterText(find.widgetWithText(TextField, 'Reporting label'), 'Learning');
    await tapVisible(find.text('Save'));
    expect(fixture.rows[id]!['reporting_label_override'], 'Learning');
    await tapVisible(action('Edit reporting label'));
    await tapVisible(find.text('Use default'));
    expect(fixture.rows[id]!['reporting_label_override'], isNull);

    fixture.referencedIds.add(id);
    await tapVisible(action('Delete category'));
    await tapVisible(find.text('Delete'));
    expect(find.text('This category is used by transactions. Change those transactions before deleting it.'), findsOneWidget);
    expect(fixture.rows.containsKey(id), isTrue);
    fixture.referencedIds.clear();
    await tapVisible(action('Delete category'));
    await tapVisible(find.text('Delete'));
    expect(fixture.rows.containsKey(id), isFalse);
  });
}

class _CategoryDatabase {
  final rows = <String, Map<String, Object?>>{
    'built-in': {'id': 'built-in', 'name': 'Food', 'primary_label': 'Food', 'is_builtin': 1, 'reporting_label_override': null},
  };
  final referencedIds = <String>{};
  int nextTransaction = 0;

  void install() {
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previous = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      final values = List<Object?>.from(args?['arguments'] as List? ?? const []);
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute':
          if (sql.startsWith('BEGIN')) return {'transactionId': ++nextTransaction};
          return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_categories')) {
            return rows.values.where((row) =>
                (!sql.contains('WHERE') || values.contains(row['id'])) &&
                (!sql.contains('is_builtin = 0') || row['is_builtin'] == 0))
                .map(Map<String, Object?>.of).toList();
          }
        case 'insert':
          if (sql.contains('INTO ledger_categories')) {
            final columns = RegExp(r'\(([^)]+)\)').firstMatch(sql)!.group(1)!
                .split(',').map((column) => column.trim()).toList();
            final row = <String, Object?>{for (var i = 0; i < columns.length; i++) columns[i]: values[i]};
            rows[row['id'] as String] = row;
            return 1;
          }
        case 'update':
          if (sql.startsWith('UPDATE ledger_categories')) {
            final assignments = RegExp(r'SET\s+(.+?)\s+WHERE', caseSensitive: false)
                .firstMatch(sql)!.group(1)!.split(',');
            final count = assignments.where((part) => part.split('=')[1].trim() == '?').length;
            final row = rows[values[count]];
            if (row == null || (sql.contains('is_builtin = 0') && row['is_builtin'] != 0)) return 0;
            var index = 0;
            for (final assignment in assignments) {
              final parts = assignment.split('=');
              row[parts[0].trim()] = parts[1].trim() == '?' ? values[index++] : null;
            }
            return 1;
          }
          if (sql.startsWith('DELETE FROM ledger_categories')) {
            final id = values.first as String;
            if (referencedIds.contains(id)) return 0;
            return rows.remove(id) == null ? 0 : 1;
          }
      }
      throw StateError('Unexpected database operation: ${call.method}');
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      databaseFactory = previous;
    });
  }
}
