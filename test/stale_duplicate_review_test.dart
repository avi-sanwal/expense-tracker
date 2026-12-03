import 'package:expense_log_app/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('replacing the original after comparison rejects a stale duplicate decision', (tester) async {
    final rows = [
      for (final (id, merchant) in [
        ('candidate', 'Stale Candidate'),
        ('original', 'Displayed Original'),
        ('replacement', 'Replacement Original'),
      ])
        <String, Object?>{
          'id': id, 'merchant_label': merchant, 'source': 'notification',
          'minor_units': -10000, 'currency_code': 'INR', 'currency_precision': 2,
          'source_date': DateTime.now().toUtc().toIso8601String(),
          'source_date_precision': 'instant', 'selected_treatment': 'expense',
          'needs_review': 0, 'possible_duplicate': id == 'candidate' ? 1 : 0,
        },
    ];
    final reviewRow = <String, Object?>{
      'candidate_entry_id': 'candidate', 'original_entry_id': 'original',
    };
    final oldFactory = databaseFactoryOrNull;
    const dbChannel = MethodChannel('com.tekartik.sqflite');
    const notificationChannel = MethodChannel('com.expenselog/notifications_stream');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(notificationChannel, (_) async => null);
    messenger.setMockMethodCallHandler(dbChannel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('confirmed_savings_counterparty_id IS NOT NULL')) return <Map<String, Object?>>[];
          if (sql.contains('FROM ledger_entries')) return rows;
          if (sql.contains('FROM ledger_duplicate_reviews')) {
            return [Map<String, Object?>.of(reviewRow)];
          }
          return <Map<String, Object?>>[];
        case 'update':
          expect(sql, startsWith('UPDATE ledger_duplicate_reviews'));
          final values = args!['arguments'] as List;
          expect(values.take(2), ['duplicate', 'candidate']);
          if (sql.contains('original_entry_id = ?') &&
              values[2] != reviewRow['original_entry_id']) return 0;
          reviewRow['decision'] = values.first;
          return 1;
        case 'execute':
          return sql.startsWith('BEGIN') ? {'transactionId': 1} : null;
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
    final review = find.text('Review duplicate');
    await tester.scrollUntilVisible(review, 100, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(review);
    await tester.pumpAndSettle();
    await tester.tap(review.hitTestable());
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    expect(find.descendant(of: dialog, matching: find.text('Displayed Original')), findsOneWidget);
    reviewRow['original_entry_id'] = 'replacement';
    await tester.tap(find.text('Mark duplicate'));
    await tester.pumpAndSettle();

    expect(find.text('Could not update this transaction. Please try again.'), findsOneWidget);
    expect(reviewRow['original_entry_id'], 'replacement');
    expect(reviewRow['decision'], isNull);
    expect(tester.takeException(), isNull);
  });
}
