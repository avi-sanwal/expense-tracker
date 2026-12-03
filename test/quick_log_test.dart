import 'dart:io';

import 'package:expense_log_app/main.dart';
import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  testWidgets('Quick Log validates manual input and saves after alert review', (
    tester,
  ) async {
    HeuristicCategoriser.loadFromJsonString(
      File('assets/rules/categorisation_rules.json').readAsStringSync(),
    );
    final saved = <List<Object?>>[];
    const databaseChannel = MethodChannel('com.tekartik.sqflite');
    const notificationChannel = MethodChannel('com.expenselog/notifications_stream');
    final oldFactory = databaseFactoryOrNull;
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
          if (sql == 'PRAGMA user_version') {
            return [{'user_version': 4}];
          }
          if (sql.contains('FROM targets')) {
            return [{'monthly_limit': 25000.0, 'yearly_limit': 300000.0}];
          }
          return <Map<String, Object?>>[];
        case 'execute':
          return null;
        case 'insert':
          saved.add(List<Object?>.from(arguments?['arguments'] as List));
          return saved.length;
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
    await tester.tap(find.text('Log'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Save Manual Entry'));
    await tester.tap(find.text('Save Manual Entry'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a merchant or description.'), findsOneWidget);
    expect(
      find.text(
        'Enter a positive rupee amount with no fractional paise, such as 12.50.',
      ),
      findsOneWidget,
    );
    expect(saved, isEmpty);

    await tester.enterText(find.byType(TextField).first, 'Sample manual entry');
    await tester.enterText(find.byType(TextField).last, 'Infinity');
    await tester.tap(find.text('Save Manual Entry'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Enter a positive rupee amount with no fractional paise, such as 12.50.',
      ),
      findsOneWidget,
    );
    expect(saved, isEmpty);

    await tester.enterText(find.byType(TextField).last, '24.501');
    await tester.tap(find.text('Save Manual Entry'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Enter a positive rupee amount with no fractional paise, such as 12.50.',
      ),
      findsOneWidget,
    );
    expect(saved, isEmpty);

    for (final invalidAmount in ['0', '-1']) {
      await tester.enterText(find.byType(TextField).last, invalidAmount);
      await tester.tap(find.text('Save Manual Entry'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Enter a positive rupee amount with no fractional paise, such as 12.50.',
        ),
        findsOneWidget,
      );
      expect(saved, isEmpty);
    }

    await tester.enterText(find.byType(TextField).last, '24.50');
    await tester.tap(find.text('Save Manual Entry'));
    await tester.pumpAndSettle();
    expect(saved.single, containsAll([24.5, 'Sample manual entry', 'manual']));
    expect(find.text('Expense saved.'), findsOneWidget);

    await tester.tap(find.text('Log'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paste alert'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Sample invalid alert');
    await tester.tap(find.text('Preview Alert'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not read a transaction'), findsOneWidget);
    expect(saved, hasLength(1));

    await tester.enterText(
      find.byType(TextField),
      'Rs. 459.50 debited towards SAMPLE HOTEL',
    );
    await tester.tap(find.text('Preview Alert'));
    await tester.pumpAndSettle();
    expect(find.text('SAMPLE HOTEL'), findsOneWidget);
    expect(find.text('\u20b9459.50'), findsOneWidget);
    expect(saved, hasLength(1));

    await tester.tap(find.text('Save Alert'));
    await tester.pumpAndSettle();
    expect(saved.last, containsAll([459.5, 'SAMPLE HOTEL', 'alert']));
    expect(saved, hasLength(2));
  });
}
