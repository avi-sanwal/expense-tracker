import 'package:expense_log_app/models/app_preferences.dart';
import 'package:expense_log_app/ui/screens/setup_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  testWidgets('account step opens existing accounts and persists navigation', (tester) async {
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previous = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute': return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_accounts') || sql.contains('FROM ledger_instruments')) return <Map<String, Object?>>[];
      }
      throw StateError('Unexpected database operation');
    });
    addTearDown(() { messenger.setMockMethodCallHandler(channel, null); databaseFactory = previous; });
    var savedStep = SetupStep.accounts;
    Widget screen() => MaterialApp(home: SetupScreen(
      monthlyLimit: 25000, yearlyLimit: 300000, telemetryRecipient: null,
      initialStep: savedStep,
      onProgress: ({required step, monthlyLimit, yearlyLimit, assistanceChoice, required saveAssistanceChoice}) async {
        savedStep = step;
      },
      onFinish: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async {},
    ));
    await tester.pumpWidget(screen());
    expect(find.text('Set up accounts'), findsOneWidget);
    await tester.tap(find.text('Manage accounts'));
    await tester.pumpAndSettle();
    expect(find.text('Add account'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Set up accounts'), findsOneWidget);
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Import a statement'), findsOneWidget);
    expect(savedStep, SetupStep.statement);
    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(savedStep, SetupStep.accounts);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(screen());
    expect(find.text('Set up accounts'), findsOneWidget);
    await tester.tap(find.text('Skip accounts'));
    await tester.pumpAndSettle();
    expect(savedStep, SetupStep.statement);
  });
}
