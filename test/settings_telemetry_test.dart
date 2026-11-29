import 'package:expense_log_app/ui/screens/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('telemetry has an off-by-default switch and explains who receives it', (tester) async {
    var enabled = false;
    final choices = <bool>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(builder: (context, setState) => SettingsScreen(
          monthlyLimit: 25000,
          yearlyLimit: 300000,
          onUpdated: () {},
          telemetryRecipient: 'analytics.example.test',
          telemetryEnabled: enabled,
          onTelemetryChanged: (value) async {
            choices.add(value);
            setState(() => enabled = value);
          },
        )),
      ),
    ));

    final label = find.text('Share category corrections');
    final control = find.widgetWithText(SwitchListTile, 'Share category corrections');
    await tester.scrollUntilVisible(control, 160, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(control).value, isFalse);
    expect(find.textContaining('analytics.example.test'), findsOneWidget);
    await tester.tap(label.hitTestable());
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(control).value, isTrue);
    await tester.tap(label.hitTestable());
    await tester.pumpAndSettle();
    expect(choices, [true, false]);
    expect(tester.widget<SwitchListTile>(control).value, isFalse);
  });

  testWidgets('a build without a recipient exposes no telemetry switch or manual upload', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: SettingsScreen(
        monthlyLimit: 25000,
        yearlyLimit: 300000,
        onUpdated: () {},
      )),
    ));
    await tester.scrollUntilVisible(find.text('Save backup file'), 220,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(find.text('Analytics Endpoint URL'), findsNothing);
    expect(find.textContaining('Sync Anonymised Analytics'), findsNothing);
    expect(find.text('Share category corrections'), findsNothing);
  });
}
