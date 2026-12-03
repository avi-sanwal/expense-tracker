import 'package:expense_log_app/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('finishing first-run setup prevents it from reopening', (tester) async {
    final originalFactory = databaseFactoryOrNull;
    const databaseChannel = MethodChannel('com.tekartik.sqflite');
    const notificationChannel = MethodChannel('com.expenselog/notifications_stream');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var completed = false;
    var setupStep = 'welcome';
    var targetWrites = 0;

    databaseFactory = databaseFactorySqflitePlugin;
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
          if (sql.contains('FROM app_preferences')) {
            return [{'id': 1, 'setup_completed': completed ? 1 : 0,
              'setup_step': setupStep, 'telemetry_endpoint': null}];
          }
          if (sql.contains('FROM targets')) {
            return [{'monthly_limit': 25000.0, 'yearly_limit': 300000.0}];
          }
          return <Map<String, Object?>>[];
        case 'update':
        case 'insert':
          if (sql.contains('app_preferences') && sql.contains('setup_step = ?')) {
            setupStep = (arguments?['arguments'] as List).first as String;
          }
          if (sql.contains('app_preferences') && sql.contains('setup_completed = ?')) completed = true;
          if (sql.contains('targets')) targetWrites++;
          return 1;
        case 'execute':
          return null;
        default:
          throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      databaseFactory = originalFactory;
      messenger.setMockMethodCallHandler(databaseChannel, null);
      messenger.setMockMethodCallHandler(notificationChannel, null);
    });

    await tester.pumpWidget(const ExpenseLogApp());
    await tester.pumpAndSettle();
    expect(find.text('Set up Expense Log'), findsOneWidget);
    await tester.tap(find.text('Skip setup'));
    await tester.pumpAndSettle();
    expect(completed, isTrue);
    expect(targetWrites, 1);
    expect(find.text('Personal Expense Log'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(const ExpenseLogApp());
    await tester.pumpAndSettle();
    expect(find.text('Personal Expense Log'), findsOneWidget);
    expect(find.text('Set up Expense Log'), findsNothing);
    expect(targetWrites, 1);
  });

  testWidgets('resumed setup checks ledger and opens Review after finishing', (tester) async {
    final originalFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    const databaseChannel = MethodChannel('com.tekartik.sqflite');
    const notificationChannel = MethodChannel('com.expenselog/notifications_stream');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var completed = false;
    messenger.setMockMethodCallHandler(notificationChannel, (_) async => null);
    messenger.setMockMethodCallHandler(databaseChannel, (call) async {
      final arguments = call.arguments as Map<Object?, Object?>?;
      final sql = arguments?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute':
          if (sql.startsWith('BEGIN')) return {'transactionId': 1};
          return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM app_preferences')) return [{'id': 1, 'setup_completed': completed ? 1 : 0,
            'setup_step': 'options', 'telemetry_endpoint': null}];
          if (sql.contains('FROM targets')) return [{'monthly_limit': 25000.0, 'yearly_limit': 300000.0}];
          if (sql.contains('FROM ledger_entries') &&
              sql.contains('confirmed_savings_counterparty_id IS NOT NULL')) return <Map<String, Object?>>[];
          if (sql.contains('FROM ledger_entries')) return [{'id': 'review-entry', 'source': 'statement',
            'needs_review': 1, 'possible_duplicate': 0}];
          return <Map<String, Object?>>[];
        case 'update':
          if (sql.contains('app_preferences') && sql.contains('setup_completed = ?')) completed = true;
          return 1;
        default: throw StateError('Unexpected database operation');
      }
    });
    addTearDown(() {
      databaseFactory = originalFactory;
      messenger.setMockMethodCallHandler(databaseChannel, null);
      messenger.setMockMethodCallHandler(notificationChannel, null);
    });
    await tester.pumpWidget(const ExpenseLogApp());
    await tester.pumpAndSettle();
    expect(find.text('Finish setup'), findsOneWidget);
    await tester.tap(find.text('Finish and review'));
    await tester.pumpAndSettle();
    expect(completed, isTrue);
    final chip = find.widgetWithText(FilterChip, 'Needs Review (1)');
    expect(chip, findsOneWidget);
    expect(tester.widget<FilterChip>(chip).selected, isTrue);
  });
}
