import 'package:expense_log_app/main.dart';
import 'package:expense_log_app/models/transaction_item.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:sqflite/sqflite.dart';

Map<String, Object?> sampleRow(int id, String merchant, double amount,
    TransactionType type, {bool duplicate = false, bool categoryReview = false}) {
  return {
    ...TransactionItem(
      id: id,
      amount: amount,
      type: type,
      merchant: merchant,
      source: 'notification',
      timestamp: DateTime.now(),
      autoCategory: 'Other',
      finalCategory: 'Other',
      needsReview: categoryReview,
    ).toMap(),
    'possible_duplicate': duplicate ? 1 : 0,
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('duplicate status survives the transaction map round trip', () {
    final row = sampleRow(1, 'Sample', 10, TransactionType.expense, duplicate: true);
    expect(TransactionItem.fromMap(row).toMap(), containsPair('possible_duplicate', 1));
  });

  testWidgets('review excludes candidates from totals until kept, and permits deletion', (tester) async {
    final rows = [
      sampleRow(1, 'Existing', 100, TransactionType.expense),
      sampleRow(2, 'Candidate', 120, TransactionType.expense, duplicate: true, categoryReview: true),
      sampleRow(3, 'Candidate Saving', 15, TransactionType.savings, duplicate: true),
    ];
    final statements = <String>[];
    final oldFactory = databaseFactoryOrNull;
    const dbChannel = MethodChannel('com.tekartik.sqflite');
    const notificationChannel = MethodChannel('com.expenselog/notifications_stream');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(notificationChannel, (_) async => null);
    messenger.setMockMethodCallHandler(dbChannel, (call) async {
      final arguments = call.arguments as Map<Object?, Object?>?;
      final sql = arguments?['sql'] as String? ?? '';
      final values = List<Object?>.from(arguments?['arguments'] as List? ?? []);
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
          statements.add(sql);
          return null;
        case 'insert':
          if (sql.contains('INTO app_preferences')) return 1;
          throw StateError('Unexpected insert: $sql');
        case 'update':
          if (sql.startsWith('DELETE FROM analytics_queue')) return 0;
          if (sql.startsWith('DELETE FROM transactions')) {
            rows.removeWhere((r) => r['id'] == values.last);
            return 1;
          }
          final row = rows.singleWhere((r) => r['id'] == values.last);
          if (sql.contains('possible_duplicate')) row['possible_duplicate'] = values.first;
          return 1;
        case 'delete':
          if (sql.contains('analytics_queue')) return 0;
          rows.removeWhere((r) => r['id'] == values.last);
          return 1;
        default:
          throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      databaseFactory = oldFactory;
      messenger.setMockMethodCallHandler(dbChannel, null);
      messenger.setMockMethodCallHandler(notificationChannel, null);
    });

    await tester.pumpWidget(const MaterialApp(home: AppShell()));
    await tester.pumpAndSettle();
    final inr = NumberFormat.currency(locale: 'en_IN', symbol: '\u20b9', decimalDigits: 0);
    expect(find.text('${inr.format(100)} / ${inr.format(25000)}'), findsOneWidget);
    expect(find.text('${inr.format(100)} / ${inr.format(300000)}'), findsOneWidget);
    final savings = find.ancestor(of: find.text('Monthly Savings & SIPs'), matching: find.byType(Card));
    expect(find.descendant(of: savings, matching: find.text(inr.format(0))), findsOneWidget);

    await tester.scrollUntilVisible(find.text('Candidate'), 200, scrollable: find.byType(Scrollable).first);
    final card = find.ancestor(of: find.text('Candidate'), matching: find.byType(Card));
    final keep = find.descendant(of: card, matching: find.text('Keep'));
    await tester.ensureVisible(keep);
    await tester.pumpAndSettle();
    await tester.tap(keep);
    await tester.pumpAndSettle();
    expect(rows.singleWhere((r) => r['id'] == 2)['possible_duplicate'], 0);
    expect(rows.singleWhere((r) => r['id'] == 2)['needs_review'], 1);
    await tester.scrollUntilVisible(find.text('Monthly Expense Target'), -200,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('${inr.format(220)} / ${inr.format(25000)}'), findsOneWidget);
    expect(find.text('${inr.format(220)} / ${inr.format(300000)}'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('Candidate Saving'), 200, scrollable: find.byType(Scrollable).first);
    final savingsCard = find.ancestor(of: find.text('Candidate Saving'), matching: find.byType(Card));
    final delete = find.descendant(of: savingsCard, matching: find.text('Delete'));
    await tester.ensureVisible(delete);
    await tester.pumpAndSettle();
    await tester.tap(delete);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Delete')));
    await tester.pumpAndSettle();
    expect(rows.any((r) => r['id'] == 3), isFalse);
    expect(statements.any((sql) => sql.contains('ALTER TABLE transactions') && sql.contains('possible_duplicate')), isTrue);
  });
}
