import 'package:expense_log_app/main.dart';
import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'support/ledger_category_asset.dart';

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

  testWidgets('stored partial loan payment appears in dashboard and reports', (
    tester,
  ) async {
    await HeuristicCategoriser.loadFromAsset();
    installLedgerCategoryAsset();
    final now = DateTime.now();
    final sourceDate = '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-01';
    const entryId = '6e6e1521-bb7b-4df1-9c07-63a95ed87b01';
    final entry = <String, Object?>{
      'id': entryId,
      'minor_units': -10000,
      'currency_code': 'INR',
      'currency_precision': 2,
      'source_date': sourceDate,
      'source_date_precision': 'calendarDate',
      'source': 'manual',
      'merchant_label': 'Sample Loan Payment',
      'selected_treatment': 'expense',
      'needs_review': 0,
      'possible_duplicate': 0,
    };
    final components = [
      for (final (kind, units) in [
        ('principal', -5000),
        ('interest', -200),
        ('fee', -125),
      ])
        <String, Object?>{
          'entry_id': entryId,
          'kind': kind,
          'minor_units': units,
          'effective_minor_units': -10000,
          'effective_currency_code': 'INR',
          'effective_currency_precision': 2,
        },
    ];
    const databaseChannel = MethodChannel('com.tekartik.sqflite');
    const notificationChannel =
        MethodChannel('com.expenselog/notifications_stream');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previousFactory = databaseFactoryOrNull;
    var readComponents = false;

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
          if (sql.contains('FROM ledger_payment_components AS component')) {
            readComponents = true;
            return components;
          }
          if (sql.contains('FROM ledger_entries')) return [entry];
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
    expect(readComponents, isTrue);
    final monthlyTarget = find.text('Monthly Expense Target');
    final card = find.ancestor(of: monthlyTarget, matching: find.byType(Card));
    expect(
      find.descendant(of: card, matching: find.textContaining(RegExp(r'\b3\.25\s*/'))),
      findsOneWidget,
    );
    final review = find.text('Needs Review (1)');
    await tester.scrollUntilVisible(review, 100);
    await tester.tap(review);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Sample Loan Payment'), 100);
    expect(find.text('Sample Loan Payment'), findsOneWidget);
    expect(find.textContaining('Unresolved payment: -\u20b946.75'), findsOneWidget);

    await tester.tap(find.text('Reports'));
    await tester.pumpAndSettle();
    final confirmed = find.text('Confirmed expenses \u00b7 INR');
    expect(confirmed, findsOneWidget);
    final reportCard = find.ancestor(of: confirmed, matching: find.byType(Card));
    expect(find.descendant(of: reportCard, matching: find.text('\u20b93.25')), findsOneWidget);
  });
}
