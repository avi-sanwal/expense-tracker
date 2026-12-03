import 'package:expense_log_app/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('stale recorded duplicate resolution shows a safe error', (tester) async {
    final rows = [
      for (final (id, merchant) in [('candidate', 'Stale Candidate'), ('original', 'Original')])
        <String, Object?>{
          'id': id, 'merchant_label': merchant, 'source': 'notification',
          'minor_units': -10000, 'currency_code': 'INR', 'currency_precision': 2,
          'source_date': DateTime.now().toUtc().toIso8601String(),
          'source_date_precision': 'instant', 'selected_treatment': 'expense',
          'needs_review': 0, 'possible_duplicate': id == 'candidate' ? 1 : 0,
        },
    ];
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
          if (sql.contains('FROM ledger_entries')) return rows;
          if (sql.contains('FROM ledger_duplicate_reviews')) {
            return [{'candidate_entry_id': 'candidate', 'original_entry_id': 'original'}];
          }
          return <Map<String, Object?>>[];
        case 'update':
          expect(sql, startsWith('UPDATE ledger_duplicate_reviews'));
          expect(args?['arguments'], ['keepBoth', 'candidate']);
          return 0;
        case 'execute': return null;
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
    await tester.tap(review);
    await tester.pumpAndSettle();
    expect(find.text('Possible original'), findsOneWidget);
    await tester.tap(find.text('Keep separate'));
    await tester.pumpAndSettle();

    expect(find.text('Could not update this transaction. Please try again.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
