import 'package:expense_log_app/ui/screens/setup_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('welcome offers an explicit backup restore before setup', (tester) async {
    await tester.pumpWidget(MaterialApp(home: SetupScreen(
      monthlyLimit: 25000,
      yearlyLimit: 300000,
      telemetryRecipient: null,
      onProgress: ({required step, monthlyLimit, yearlyLimit, assistanceChoice,
          required saveAssistanceChoice}) async {},
      onFinish: ({required monthlyLimit, required yearlyLimit,
          required telemetryEnabled}) async {},
    )));
    expect(find.text('Restore from backup'), findsOneWidget);
    expect(find.text('Welcome to Expense Log'), findsOneWidget);
  });
}
