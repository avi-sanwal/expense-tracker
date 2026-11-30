import 'package:expense_log_app/ui/screens/setup_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _tap(WidgetTester tester, String label) async {
  final action = find.text(label);
  await tester.ensureVisible(action);
  await tester.pumpAndSettle();
  await tester.tap(action.hitTestable());
  await tester.pumpAndSettle();
}

Widget _setup({String? recipient = 'telemetry.example.com', required SetupCompletion onFinish}) =>
    MaterialApp(
      home: SetupScreen(
        monthlyLimit: 25000,
        yearlyLimit: 300000,
        telemetryRecipient: recipient,
        onFinish: onFinish,
      ),
    );

void main() {
  const notificationChannel = MethodChannel('com.expenselog/notifications_control');

  testWidgets('setup defaults keep telemetry off and notification access untouched', (tester) async {
    final platformCalls = <String>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(notificationChannel, (call) async {
      platformCalls.add(call.method);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(notificationChannel, null));

    ({double monthly, double yearly, bool telemetry})? saved;
    await tester.pumpWidget(_setup(onFinish: ({
      required monthlyLimit, required yearlyLimit, required telemetryEnabled,
    }) async {
      saved = (monthly: monthlyLimit, yearly: yearlyLimit, telemetry: telemetryEnabled);
    }));

    await _tap(tester, 'Continue');
    expect(find.textContaining('telemetry.example.com'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isFalse);
    await _tap(tester, 'Finish setup');

    expect(saved, (monthly: 25000.0, yearly: 300000.0, telemetry: false));
    expect(platformCalls, isEmpty);
  });

  testWidgets('setup validates budget inputs and can retry a failed save', (tester) async {
    var attempts = 0;
    double? savedMonthly;
    await tester.pumpWidget(_setup(onFinish: ({
      required monthlyLimit, required yearlyLimit, required telemetryEnabled,
    }) async {
      if (attempts++ == 0) throw Exception('Simulated storage failure');
      savedMonthly = monthlyLimit;
    }));

    final monthly = find.widgetWithText(TextFormField, 'Monthly limit (\u20b9)');
    await tester.enterText(monthly, 'Infinity');
    await _tap(tester, 'Continue');
    expect(find.text('Enter a valid limit greater than zero.'), findsOneWidget);
    expect(attempts, 0);

    await tester.enterText(monthly, '22500.50');
    await _tap(tester, 'Continue');
    await _tap(tester, 'Finish setup');
    expect(find.text('Could not save setup. Please try again.'), findsOneWidget);
    await _tap(tester, 'Finish setup');
    expect(savedMonthly, 22500.50);
  });

  testWidgets('telemetry opt-in requires a configured recipient and an explicit choice', (tester) async {
    bool? enabled;
    Future<void> save({
      required double monthlyLimit,
      required double yearlyLimit,
      required bool telemetryEnabled,
    }) async {
      enabled = telemetryEnabled;
    }

    await tester.pumpWidget(_setup(recipient: null, onFinish: save));
    await _tap(tester, 'Continue');
    expect(find.byType(SwitchListTile), findsNothing);
    await _tap(tester, 'Finish setup');
    expect(enabled, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(_setup(onFinish: save));
    await _tap(tester, 'Continue');
    await _tap(tester, 'Share category corrections');
    await _tap(tester, 'Finish setup');
    expect(enabled, isTrue);
  });

  testWidgets('notification setup asks for access and selected apps only when requested', (tester) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var platformSettingsOpened = false;
    List<String>? savedApps;
    messenger.setMockMethodCallHandler(notificationChannel, (call) async {
      switch (call.method) {
        case 'openNotificationSettings':
          platformSettingsOpened = true;
          return null;
        case 'getNotificationApps':
          return [
            {'packageName': 'sample.bank', 'label': 'Bank', 'selected': false},
            {'packageName': 'sample.chat', 'label': 'Chat', 'selected': false},
          ];
        case 'setNotificationApps':
          savedApps = List<String>.from(call.arguments as List);
          return null;
        default:
          throw StateError('Unexpected call ${call.method}');
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(notificationChannel, null));

    await tester.pumpWidget(_setup(onFinish: ({
      required monthlyLimit, required yearlyLimit, required telemetryEnabled,
    }) async {}));
    await _tap(tester, 'Continue');
    expect(platformSettingsOpened, isFalse);
    await _tap(tester, 'Select notification apps');
    await _tap(tester, 'Bank');
    await _tap(tester, 'Save');
    expect(savedApps, ['sample.bank']);
    expect(platformSettingsOpened, isFalse);
    await _tap(tester, 'Open Android settings');
    expect(platformSettingsOpened, isTrue);
  });
}
