import 'package:expense_log_app/main.dart';
import 'package:expense_log_app/models/transaction_item.dart';
import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('dashboard uses local calendar periods for UTC transaction timestamps', (tester) async {
    await HeuristicCategoriser.loadFromAsset();
    final now = DateTime.now();
    final monthStart = DateTime(now.year, now.month, 1).toUtc();
    final yearStart = DateTime(now.year, 1, 1).toUtc();
    TransactionItem item(int id, TransactionType type, double amount, DateTime date) => TransactionItem(
          id: id,
          amount: amount,
          type: type,
          merchant: 'Sample merchant $id',
          source: 'manual',
          timestamp: date,
          autoCategory: 'Other',
          finalCategory: 'Other',
          needsReview: id == 1,
          possibleDuplicate: id == 4,
        );
    final rows = [
      item(1, TransactionType.expense, 100, monthStart).toMap(),
      item(2, TransactionType.expense, 200, yearStart).toMap(),
      item(3, TransactionType.savings, 33, monthStart).toMap(),
      item(4, TransactionType.expense, 700, monthStart).toMap(),
    ];
    final deleted = <Map<String, dynamic>>[];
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
          if (sql.contains('FROM transactions')) return rows;
          if (sql.contains('FROM targets')) {
            return [{'monthly_limit': 25000.0, 'yearly_limit': 300000.0}];
          }
          return <Map<String, Object?>>[];
        case 'execute':
          return null;
        case 'update':
          updatedSql.add(sql);
          final parameters = arguments!['arguments'] as List;
          if (sql.startsWith('UPDATE transactions')) {
            final columns = sql.split(' SET ')[1].split(' WHERE ')[0].split(',');
            for (var index = 0; index < columns.length; index++) {
              final column = columns[index].split('=')[0].trim().replaceAll('"', '');
              rows.first[column] = parameters[index];
            }
            return 1;
          }
          if (sql.startsWith('DELETE FROM transactions')) {
            deleted.add(rows.removeAt(0));
            return 1;
          }
          if (sql.startsWith('DELETE FROM analytics_queue')) return 0;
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
    final savingsCard = find.ancestor(
      of: find.text('Monthly Savings & SIPs'),
      matching: find.byType(Card),
    );
    expect(find.descendant(of: savingsCard, matching: find.text(inr.format(33))), findsOneWidget);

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
    final learn = tester.widget<CheckboxListTile>(find.byType(CheckboxListTile));
    expect(learn.value, isFalse);
    await tester.enterText(find.byType(TextFormField), '120');
    final save = find.text('Save and mark reviewed');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(rows.first['amount'], 120);
    expect(rows.first['needs_review'], 0);
    expect(insertedSql, isEmpty);
    final duplicate = find.text('Sample merchant 4');
    await tester.scrollUntilVisible(duplicate, 100);
    expect(duplicate, findsOneWidget);
    expect(find.textContaining('Possible duplicate (excluded from totals)'), findsOneWidget);
    expect(find.text('Keep'), findsOneWidget);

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
    expect(rows.where((row) => row['id'] == 1), isEmpty);
    expect(updatedSql.where((sql) => sql.contains('transactions')), hasLength(2));
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(rows.first['id'], 1);
    expect(rows.first['amount'], 120);
    expect(find.text('Transaction restored.'), findsOneWidget);
  });
}
