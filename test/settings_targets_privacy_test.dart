import 'package:expense_log_app/core/logging/app_logger.dart';
import 'package:expense_log_app/ui/screens/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  testWidgets('Settings rejects nonfinite targets and saves without logging amounts', (tester) async {
    final writes = <List<Object?>>[];
    _mockTargetUpdates((values) { writes.add(values); return 1; });
    var updates = 0;
    await _openSettings(tester, () => updates++);
    final monthly = find.widgetWithText(TextField, 'Monthly Limit (\u20b9)');
    final yearly = find.widgetWithText(TextField, 'Yearly Limit (\u20b9)');
    final save = find.widgetWithText(FilledButton, 'Save Targets');

    await tester.enterText(monthly, 'NaN');
    await tester.enterText(yearly, 'Infinity');
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('Please enter valid positive numbers for targets.'), findsOneWidget);
    expect(writes, isEmpty);
    expect(updates, 0);

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.enterText(monthly, '23456.78');
    await tester.enterText(yearly, '287654.32');
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect(writes, [[23456.78, 287654.32]]);
    expect(updates, 1);
    expect(find.text('Targets saved locally.'), findsOneWidget);
    final log = AppLogger.entries.singleWhere((entry) => entry.module == 'SettingsScreen');
    expect(log.message, 'Updated targets.');
    expect(log.reason, isNull);
  });

  testWidgets('Settings shows a local error when target storage fails', (tester) async {
    _mockTargetUpdates((_) => throw PlatformException(
      code: 'sqlite_error', message: 'Sample failure for amount 23456.78',
    ));
    var updates = 0;
    await _openSettings(tester, () => updates++);
    await tester.tap(find.widgetWithText(FilledButton, 'Save Targets'));
    await tester.pumpAndSettle();

    expect(find.text('Could not save targets. Please try again.'), findsOneWidget);
    expect(find.text('Targets saved locally.'), findsNothing);
    expect(updates, 0);
    expect(
      AppLogger.entries.where((entry) => entry.module == 'SettingsScreen')
          .map((entry) => entry.formatLine()).join(),
      isNot(contains('23456.78')),
    );
  });
}

Future<void> _openSettings(WidgetTester tester, VoidCallback onUpdated) async {
  AppLogger.clear();
  addTearDown(AppLogger.clear);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(body: SettingsScreen(
      monthlyLimit: 23456.78,
      yearlyLimit: 287654.32,
      onUpdated: onUpdated,
    )),
  ));
  await tester.pumpAndSettle();
}

void _mockTargetUpdates(int Function(List<Object?> values) update) {
  const channel = MethodChannel('com.tekartik.sqflite');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final previousFactory = databaseFactoryOrNull;
  databaseFactory = databaseFactorySqflitePlugin;
  messenger.setMockMethodCallHandler(channel, (call) async {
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
        break;
      case 'update':
        if (sql.startsWith('UPDATE targets')) {
          return update(List<Object?>.from(args!['arguments'] as List));
        }
        break;
    }
    throw StateError('Unexpected target test database operation: ${call.method}');
  });
  addTearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    databaseFactory = previousFactory;
  });
}
