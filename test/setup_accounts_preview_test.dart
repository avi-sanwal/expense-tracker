import 'dart:io';

import 'package:expense_log_app/models/app_preferences.dart';
import 'package:expense_log_app/ui/screens/setup_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  testWidgets('capture optional accounts setup and management', (tester) async {
    await tester.runAsync(() async {
      final font = await File('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf').readAsBytes();
      await (FontLoader('PreviewSans')..addFont(Future.value(font.buffer.asByteData()))).load();
      final icons = await File(Platform.environment['MATERIAL_ICON_FONT']!).readAsBytes();
      await (FontLoader('MaterialIcons')..addFont(Future.value(icons.buffer.asByteData()))).load();
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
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
          if (sql.contains('FROM ledger_accounts')) return [
            {'id': 'sample-account', 'type': 'bankSavings', 'currency': 'INR',
              'alias': 'Daily account', 'institution': 'Sample bank', 'suffix': '0042'},
          ];
          if (sql.contains('FROM ledger_instruments')) return <Map<String, Object?>>[];
      }
      throw StateError('Unexpected database operation');
    });
    addTearDown(() { messenger.setMockMethodCallHandler(channel, null); databaseFactory = previous; });
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF059669)),
        useMaterial3: true, fontFamily: 'PreviewSans'),
      home: SetupScreen(
        monthlyLimit: 25000, yearlyLimit: 300000, telemetryRecipient: null,
        initialStep: SetupStep.accounts,
        onProgress: ({required step, monthlyLimit, yearlyLimit, assistanceChoice, required saveAssistanceChoice}) async {},
        onFinish: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async {},
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Set up accounts'), findsOneWidget);
    await expectLater(find.byType(Scaffold), matchesGoldenFile('goldens/setup-accounts.png'));
    await tester.tap(find.text('Manage accounts'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Daily account'), findsOneWidget);
    await expectLater(find.byType(Scaffold).last, matchesGoldenFile('goldens/setup-manage-accounts.png'));
  });
}
