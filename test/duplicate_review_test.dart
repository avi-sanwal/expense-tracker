import 'package:expense_log_app/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('ambiguous duplicates require a chosen original and preserve both entries', (tester) async {
    final now = DateTime.now();
    final date = DateTime.utc(now.year, now.month, now.day).toIso8601String();
    final rows = [
      for (final (id, name) in [
        ('original-a', 'Shop A'),
        ('original-b', 'Shop B'),
        ('candidate', 'Imported row'),
        ('separate', 'Another imported row'),
      ])
        <String, Object?>{
          'id': id, 'merchant_label': name, 'source': 'statement',
          'minor_units': -2451, 'currency_code': 'INR', 'currency_precision': 2,
          'source_date': date, 'source_date_precision': 'calendarDate',
          'selected_account_id': 'bank', 'selected_treatment': 'expense',
          'needs_review': 0,
          'possible_duplicate': id == 'candidate' || id == 'separate' ? 1 : 0,
        },
    ];
    final reviews = <Map<String, Object?>>[];
    final oldFactory = databaseFactoryOrNull;
    const dbChannel = MethodChannel('com.tekartik.sqflite');
    const notificationChannel = MethodChannel('com.expenselog/notifications_stream');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(notificationChannel, (_) async => null);
    messenger.setMockMethodCallHandler(dbChannel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      final values = args?['arguments'] as List? ?? [];
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('confirmed_savings_counterparty_id IS NOT NULL')) return <Map<String, Object?>>[];
          if (sql.contains('FROM ledger_entries')) {
            if (sql.contains('WHERE id = ?')) {
              return rows.where((row) => row['id'] == values.single).toList();
            }
            return rows;
          }
          if (sql.contains('FROM ledger_duplicate_reviews')) return reviews;
          if (sql.contains('FROM ledger_accounts')) {
            return [{'id': 'bank', 'type': 'bankSavings', 'alias': 'My Bank', 'currency': 'INR'}];
          }
          return <Map<String, Object?>>[];
        case 'execute':
          return sql.startsWith('BEGIN') ? {'transactionId': 1} : null;
        case 'insert':
          expect(sql, startsWith('INSERT INTO ledger_duplicate_reviews'));
          expect(args?['transactionId'], 1);
          reviews.add({'candidate_entry_id': values[0], 'original_entry_id': values[1]});
          return 1;
        case 'update':
          if (sql.startsWith('UPDATE ledger_duplicate_reviews')) {
            if (sql.contains('SET decision = NULL')) {
              expect(values, containsAll([
                reviews.single['candidate_entry_id'], reviews.single['decision'],
              ]));
              reviews.single['decision'] = null;
            } else {
              expect(reviews.single['candidate_entry_id'], values[1]);
              if (values.first == 'duplicate') expect(args?['transactionId'], 1);
              reviews.single['decision'] = values.first;
            }
            return 1;
          }
          expect(sql, startsWith('UPDATE ledger_entries'));
          expect(values, [0, 'separate', 'separate', 'separate']);
          rows.singleWhere((row) => row['id'] == 'separate')['possible_duplicate'] = 0;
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
    expect(find.textContaining('49.02 /'), findsNWidgets(2));

    Future<void> openReview(String name) async {
      final merchant = find.text(name);
      await tester.scrollUntilVisible(merchant, 100, scrollable: find.byType(Scrollable).first);
      final card = find.ancestor(of: merchant, matching: find.byType(Card));
      final review = find.descendant(of: card, matching: find.text('Review duplicate'));
      await tester.ensureVisible(review);
      await tester.pumpAndSettle();
      await tester.tap(review);
      await tester.pumpAndSettle();
    }

    await openReview('Imported row');
    final mark = find.widgetWithText(FilledButton, 'Mark duplicate');
    expect(tester.widget<FilledButton>(mark).onPressed, isNull);
    await tester.tap(find.text('Choose possible original'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2. Shop B').last);
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    expect(find.descendant(of: dialog, matching: find.text('My Bank')), findsNWidgets(2));
    expect(find.descendant(of: dialog, matching: find.text('Statement')), findsNWidgets(2));
    expect(find.descendant(of: dialog, matching: find.text('-\u20b924.51')), findsNWidgets(2));
    await tester.tap(mark);
    await tester.pumpAndSettle();
    expect(reviews.single, {
      'candidate_entry_id': 'candidate', 'original_entry_id': 'original-b', 'decision': 'duplicate',
    });
    expect(rows, hasLength(4));

    await openReview('Another imported row');
    await tester.tap(find.text('Keep separate'));
    await tester.pumpAndSettle();
    expect(reviews, hasLength(1));
    expect(rows.last['possible_duplicate'], 0);
    expect(rows, hasLength(4));

    Future<void> reopenRecordedReview() async {
      final merchant = find.text('Imported row');
      await tester.scrollUntilVisible(merchant, 100, scrollable: find.byType(Scrollable).first);
      final card = find.ancestor(of: merchant, matching: find.byType(Card));
      final reopen = find.descendant(of: card, matching: find.text('Reopen duplicate review'));
      expect(reopen, findsOneWidget);
      await tester.ensureVisible(reopen);
      await tester.pumpAndSettle();
      await tester.tap(reopen.hitTestable());
      await tester.pumpAndSettle();
      expect(reviews.single, {
        'candidate_entry_id': 'candidate', 'original_entry_id': 'original-b', 'decision': null,
      });
    }

    await reopenRecordedReview();
    await openReview('Imported row');
    await tester.tap(find.text('Keep separate'));
    await tester.pumpAndSettle();
    expect(reviews.single, {
      'candidate_entry_id': 'candidate', 'original_entry_id': 'original-b', 'decision': 'keepBoth',
    });
    final scrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(find.text('Monthly Expense Target'), -150, scrollable: scrollable);
    expect(find.textContaining('98.04 /'), findsWidgets);

    await reopenRecordedReview();
    await tester.scrollUntilVisible(find.text('Monthly Expense Target'), -150, scrollable: scrollable);
    expect(find.textContaining('73.53 /'), findsWidgets);
  });
}
