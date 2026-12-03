import 'package:expense_log_app/main.dart';
import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('dashboard uses local calendar periods for UTC transaction timestamps', (tester) async {
    // Large asset strings are decoded in an isolate outside widget fake time.
    await tester.runAsync(
      () => rootBundle.loadString(BuiltInCategoryCatalog.assetPath),
    );
    final now = DateTime.now();
    final monthStart = DateTime(now.year, now.month, 1).toUtc();
    final yearStart = DateTime(now.year, 1, 1).toUtc();
    Map<String, Object?> item(String id, String type, int amount, DateTime date) => {
      'id': id,
      'minor_units': amount,
      'currency_code': 'INR',
      'currency_precision': 2,
      'merchant_label': 'Sample merchant $id',
      'source': 'manual',
      'source_date': date.toIso8601String(),
      'source_date_precision': 'instant',
      'selected_treatment': type,
      'needs_review': id == '1' ? 1 : 0,
      'possible_duplicate': id == '4' ? 1 : 0,
    };
    final rows = [
      item('1', 'expense', -10000, monthStart),
      item('2', 'expense', -20000, yearStart),
      item('3', 'income', 3300, monthStart),
      item('4', 'expense', -70000, monthStart),
    ];
    final deleted = <Map<String, Object?>>[];
    final updatedSql = <String>[];
    final insertedSql = <String>[];
    final oldFactory = databaseFactoryOrNull;
    const databaseChannel = MethodChannel('com.tekartik.sqflite');
    const notificationChannel = MethodChannel('com.expenselog/notifications_stream');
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
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_entries')) {
            final ids = arguments?['arguments'] as List? ?? [];
            return ids.isEmpty
                ? rows
                : rows.where((row) => ids.contains(row['id'])).toList();
          }
          if (sql.contains('FROM targets')) {
            return [{'monthly_limit': 25000.0, 'yearly_limit': 300000.0}];
          }
          return <Map<String, Object?>>[];
        case 'execute':
          return null;
        case 'update':
          updatedSql.add(sql);
          final parameters = arguments!['arguments'] as List;
          if (sql.startsWith('UPDATE ledger_entries')) {
            final columns = sql.split(' SET ')[1].split(' WHERE ')[0].split(',');
            var index = 0;
            for (final assignment in columns) {
              final parts = assignment.split('=');
              final column = parts.first.trim().replaceAll('"', '');
              rows.first[column] = parts.last.trim() == '?' ? parameters[index++] : null;
            }
            return 1;
          }
          if (sql.startsWith('DELETE FROM ledger_entries')) {
            deleted.add(rows.removeAt(0));
            return 1;
          }
          if (sql.startsWith('DELETE FROM ledger_duplicate_reviews') ||
              sql.startsWith('DELETE FROM ledger_transfers')) return 0;
          throw StateError('Unexpected database write: $sql');
        case 'insert':
          insertedSql.add(sql);
          rows.insert(0, deleted.removeLast());
          return 1;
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

    final inr = NumberFormat.currency(locale: 'en_IN', symbol: '\u20b9', decimalDigits: 0);
    final monthlyExpense = now.month == 1 ? 300 : 100;
    expect(find.text('${inr.format(25000 - monthlyExpense)} left this month'), findsOneWidget);
    expect(find.text('${inr.format(monthlyExpense)} / ${inr.format(25000)}'), findsOneWidget);
    expect(find.text('${inr.format(300)} / ${inr.format(300000)}'), findsOneWidget);
    final review = find.text('Needs Review (2)');
    await tester.ensureVisible(review);
    await tester.tap(review);
    await tester.pumpAndSettle();
    final transaction = find.text('Sample merchant 1');
    await tester.scrollUntilVisible(transaction, 100);
    await tester.tap(transaction);
    await tester.pumpAndSettle();
    expect(find.text('Transaction details'), findsOneWidget);
    expect(find.text('Source: Manual entry'), findsOneWidget);
    final amount = find.byKey(const Key('ledger-confirmed-amount'));
    await tester.ensureVisible(amount);
    await tester.enterText(amount, '120');
    final save = find.text('Save and mark reviewed');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(rows.first['minor_units'], -10000);
    expect(rows.first['confirmed_amount_minor_units'], -12000);
    expect(rows.first['needs_review'], 0);
    expect(insertedSql, isEmpty);
    final duplicate = find.text('Sample merchant 4');
    await tester.scrollUntilVisible(duplicate, 100);
    expect(duplicate, findsOneWidget);
    expect(find.textContaining('Possible duplicate (excluded from totals)'), findsOneWidget);
    expect(find.text('Review duplicate'), findsOneWidget);

    final reviewedFilter = find.text('Needs Review (1)');
    await tester.ensureVisible(reviewedFilter);
    await tester.tap(reviewedFilter);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(transaction, 100);
    await tester.tap(transaction);
    await tester.pumpAndSettle();
    final delete = find.text('Delete transaction');
    await tester.ensureVisible(delete);
    await tester.tap(delete);
    await tester.pumpAndSettle();
    expect(rows.where((row) => row['id'] == '1'), isEmpty);
    expect(updatedSql.where((sql) => sql.contains('ledger_entries')), hasLength(2));
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(rows.first['id'], '1');
    expect(rows.first['minor_units'], -10000);
    expect(rows.first['confirmed_amount_minor_units'], -12000);
    expect(find.text('Transaction restored.'), findsOneWidget);
  });
}
