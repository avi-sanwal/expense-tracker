import 'package:expense_log_app/main.dart';
import 'package:expense_log_app/models/transaction_item.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('stale duplicate resolution shows an error instead of crashing', (tester) async {
    final candidate = TransactionItem(
      id: 1,
      amount: 100,
      type: TransactionType.expense,
      merchant: 'Stale Candidate',
      source: 'notification',
      timestamp: DateTime.now(),
      autoCategory: 'Other',
      finalCategory: 'Other',
      possibleDuplicate: true,
    ).toMap();
    final oldFactory = databaseFactoryOrNull;
    const dbChannel = MethodChannel('com.tekartik.sqflite');
    const notificationChannel = MethodChannel('com.expenselog/notifications_stream');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(notificationChannel, (_) async => null);
    messenger.setMockMethodCallHandler(dbChannel, (call) async {
      final arguments = call.arguments as Map<Object?, Object?>?;
      final sql = arguments?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 4}];
          if (sql.contains('FROM transactions')) return [candidate];
          if (sql.contains('FROM targets')) {
            return [{'monthly_limit': 25000.0, 'yearly_limit': 300000.0}];
          }
          return <Map<String, Object?>>[];
        case 'update':
          return 0;
        case 'execute':
          return null;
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
    await tester.scrollUntilVisible(find.text('Stale Candidate'), 200, scrollable: find.byType(Scrollable).first);
    final card = find.ancestor(of: find.text('Stale Candidate'), matching: find.byType(Card));
    final keep = find.descendant(of: card, matching: find.text('Keep'));
    await tester.ensureVisible(keep);
    await tester.pumpAndSettle();
    await tester.tap(keep);
    await tester.pumpAndSettle();

    expect(find.text('Could not update this transaction. Please try again.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
