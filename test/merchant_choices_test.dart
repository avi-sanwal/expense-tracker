import 'package:expense_log_app/models/app_preferences.dart';
import 'package:expense_log_app/ui/screens/settings_screen.dart';
import 'package:expense_log_app/ui/screens/setup_screen.dart';
import 'package:expense_log_app/ui/widgets/merchant_choices.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('merchant choices are hidden by default in setup and settings', (tester) async {
    await tester.pumpWidget(MaterialApp(home: SetupScreen(monthlyLimit: 10, yearlyLimit: 100,
      telemetryRecipient: null, initialStep: SetupStep.assistance,
      onProgress: ({required step, monthlyLimit, yearlyLimit, assistanceChoice, required saveAssistanceChoice}) async {},
      onFinish: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async {})));
    expect(find.text('Live merchant lookup'), findsNothing);
    expect(find.text('Share merchant corrections'), findsNothing);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SettingsScreen(monthlyLimit: 10, yearlyLimit: 100, onUpdated: () {}))));
    expect(find.text('Live merchant lookup'), findsNothing);
    expect(find.text('Share merchant corrections'), findsNothing);
  });

  testWidgets('available choices start unset and save independently with disclosure', (tester) async {
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final row = <String, Object?>{'id': 1, 'setup_completed': 0, 'setup_step': 'welcome',
      'assistance_choice': null, 'telemetry_endpoint': null, 'merchant_lookup_choice': null, 'merchant_share_choice': null};
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      final values = (args?['arguments'] as List<Object?>?) ?? [];
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute': return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM app_preferences')) return [Map<String, Object?>.from(row)];
          throw StateError('Unexpected query');
        case 'update':
          final column = RegExp(r'SET (merchant_(?:lookup|share)_choice) = \?', caseSensitive: false).firstMatch(sql)?.group(1);
          if (column == null) throw StateError('Unexpected update');
          row[column] = values.first;
          return 1;
        default: throw StateError('Unexpected database call');
      }
    });
    addTearDown(() { messenger.setMockMethodCallHandler(channel, null); databaseFactory = previousFactory; });
    const availability = MerchantFeaturesAvailability(origin: 'https://example.invalid', lookup: true, sharing: true);
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SingleChildScrollView(child: MerchantChoices(availability: availability)))));
    await tester.pumpAndSettle();
    expect(find.text('Live merchant lookup'), findsOneWidget);
    expect(find.text('Share merchant corrections'), findsOneWidget);
    expect(find.textContaining('example.invalid'), findsWidgets);
    expect(find.textContaining('Preview'), findsWidgets);
    expect(find.textContaining('hash of its public catalog ID'), findsOneWidget);
    expect(find.textContaining('hash of a public catalog ID'), findsOneWidget);
    final semantics = tester.ensureSemantics();
    try {
      await tester.ensureVisible(find.text('Allow').first);
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Allow live merchant lookup'), findsOneWidget);
      expect(find.bySemanticsLabel('Skip live merchant lookup'), findsOneWidget);
      await tester.ensureVisible(find.text('Skip').last);
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Allow merchant correction sharing'), findsOneWidget);
      expect(find.bySemanticsLabel('Skip merchant correction sharing'), findsOneWidget);
    } finally {
      semantics.dispose();
    }
    expect(find.text('When enough reports agree, the category may appear in live lookups before a maintainer verifies it.'), findsOneWidget);
    final radio = tester.widgetList<RadioListTile<MerchantChoice>>(find.byType(RadioListTile<MerchantChoice>));
    expect(radio.every((tile) => tile.groupValue == null), isTrue);
    await tester.ensureVisible(find.text('Allow').first);
    await tester.tap(find.text('Allow').first);
    await tester.pumpAndSettle();
    expect(row['merchant_lookup_choice'], 'allow');
    expect(row['merchant_share_choice'], isNull);
    await tester.ensureVisible(find.text('Skip').last);
    await tester.tap(find.text('Skip').last);
    await tester.pumpAndSettle();
    expect(row['merchant_lookup_choice'], 'allow');
    expect(row['merchant_share_choice'], 'skip');
    const lookupOnly = MerchantFeaturesAvailability(origin: 'https://example.invalid', lookup: true);
    await tester.pumpWidget(MaterialApp(home: SetupScreen(monthlyLimit: 10, yearlyLimit: 100,
      telemetryRecipient: null, initialStep: SetupStep.assistance, merchantAvailability: lookupOnly,
      onProgress: ({required step, monthlyLimit, yearlyLimit, assistanceChoice, required saveAssistanceChoice}) async {},
      onFinish: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async {})));
    await tester.pumpAndSettle();
    expect(find.text('Live merchant lookup'), findsOneWidget);
    expect(find.text('Share merchant corrections'), findsNothing);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SettingsScreen(monthlyLimit: 10, yearlyLimit: 100,
      merchantAvailability: lookupOnly, onUpdated: () {}))));
    await tester.pumpAndSettle();
    expect(find.text('Live merchant lookup'), findsOneWidget);
    expect(find.text('Share merchant corrections'), findsNothing);
  });
}
