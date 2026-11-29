import 'package:expense_log_app/main.dart';
import 'package:expense_log_app/models/transaction_item.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('dashboard uses local calendar periods for UTC transaction timestamps', (tester) async {
    final now = DateTime.now();
    final monthStart = DateTime(now.year, now.month, 1).toUtc();
    final yearStart = DateTime(now.year, 1, 1).toUtc();
    TransactionItem item(int id, TransactionType type, double amount, DateTime date) => TransactionItem(
          id: id,
          amount: amount,
          type: type,
          merchant: 'Sample merchant',
          source: 'manual',
          timestamp: date,
          autoCategory: 'Other',
          finalCategory: 'Other',
        );
    final rows = [
      item(1, TransactionType.expense, 100, monthStart).toMap(),
      item(2, TransactionType.expense, 200, yearStart).toMap(),
      item(3, TransactionType.savings, 33, monthStart).toMap(),
    ];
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
    expect(find.text('${inr.format(monthlyExpense)} / ${inr.format(25000)}'), findsOneWidget);
    expect(find.text('${inr.format(300)} / ${inr.format(300000)}'), findsOneWidget);
    final savingsCard = find.ancestor(
      of: find.text('Monthly Savings & SIPs'),
      matching: find.byType(Card),
    );
    expect(find.descendant(of: savingsCard, matching: find.text(inr.format(33))), findsOneWidget);
  });
}
