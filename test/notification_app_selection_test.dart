import 'package:expense_log_app/ui/screens/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('com.expenselog/notifications_control');

  testWidgets('saves only the notification apps selected by the user', (tester) async {
    List<String>? savedPackages;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getNotificationApps':
          return [
            {'packageName': 'sample.bank', 'label': 'Bank', 'selected': false},
            {'packageName': 'sample.chat', 'label': 'Chat', 'selected': false},
          ];
        case 'setNotificationApps':
          savedPackages = List<String>.from(call.arguments as List);
          return null;
        default:
          return null;
      }
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SettingsScreen(
          monthlyLimit: 100,
          yearlyLimit: 1200,
          analyticsQueueCount: 0,
          onUpdated: () {},
        ),
      ),
    ));

    await tester.tap(find.text('Select notification apps'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bank'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(savedPackages, ['sample.bank']);
  });
}
