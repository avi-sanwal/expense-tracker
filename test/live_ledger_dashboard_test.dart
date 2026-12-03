import 'package:expense_log_app/main.dart';
import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  testWidgets('dashboard reads its monthly expense from the ledger', (
    tester,
  ) async {
    await HeuristicCategoriser.loadFromAsset();
    final now = DateTime.now();
    final sourceDate = '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-01';
    const merchant = 'Sample Ledger Shop';
    final entry = <String, Object?>{
      'id': 'db28759b-d72f-44e8-8e5d-62d760a98e77',
      'minor_units': -2451,
      'currency_code': 'INR',
      'currency_precision': 2,
      'source_date': sourceDate,
      'source_date_precision': 'calendarDate',
      'source': 'manual',
      'merchant_label': merchant,
      'selected_treatment': 'expense',
      'needs_review': 0,
      'possible_duplicate': 0,
    };
    const databaseChannel = MethodChannel('com.tekartik.sqflite');
    const notificationChannel =
        MethodChannel('com.expenselog/notifications_stream');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previousFactory = databaseFactoryOrNull;
    var readLedger = false;
    var readLegacyTransactions = false;

    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(notificationChannel, (_) async => null);
    messenger.setMockMethodCallHandler(databaseChannel, (call) async {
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
          if (sql.contains('FROM targets')) {
            return [{'monthly_limit': 25000.0, 'yearly_limit': 300000.0}];
          }
          if (sql.contains('confirmed_savings_counterparty_id IS NOT NULL')) return <Map<String, Object?>>[];
          if (sql.contains('FROM ledger_entries')) {
            readLedger = true;
            return [entry];
          }
          if (sql.contains('FROM transactions')) {
            readLegacyTransactions = true;
          }
          return <Map<String, Object?>>[];
        default:
          throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(databaseChannel, null);
      messenger.setMockMethodCallHandler(notificationChannel, null);
      databaseFactory = previousFactory;
    });

    await tester.pumpWidget(const MaterialApp(home: AppShell()));
    await tester.pumpAndSettle();

    final monthlyTarget = find.text('Monthly Expense Target');
    expect(monthlyTarget, findsOneWidget);
    expect(readLedger, isTrue, reason: 'Dashboard must read the ledger');
    expect(readLegacyTransactions, isFalse);
    final card = find.ancestor(of: monthlyTarget, matching: find.byType(Card));
    expect(
      find.descendant(
        of: card,
        matching: find.textContaining(RegExp(r'\b24\.51\s*/')),
      ),
      findsOneWidget,
    );
    final transaction = find.text(merchant);
    await tester.scrollUntilVisible(transaction, 100);
    expect(transaction, findsOneWidget);
  });
}
