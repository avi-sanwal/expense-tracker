import 'dart:io';

import 'package:expense_log_app/ui/widgets/merchant_choices.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  testWidgets('capture available merchant choices with no selection', (tester) async {
    await tester.runAsync(() async {
      final font = await File('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf').readAsBytes();
      final loader = FontLoader('PreviewSans')..addFont(Future.value(font.buffer.asByteData()));
      await loader.load();
      final icons = await File(Platform.environment['MATERIAL_ICON_FONT']!).readAsBytes();
      final iconLoader = FontLoader('MaterialIcons')..addFont(Future.value(icons.buffer.asByteData()));
      await iconLoader.load();
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute': return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM app_preferences')) return [{'id': 1, 'setup_completed': 0, 'setup_step': 'welcome',
            'assistance_choice': null, 'telemetry_endpoint': null, 'merchant_lookup_choice': null, 'merchant_share_choice': null}];
      }
      throw StateError('Unexpected database operation');
    });
    addTearDown(() { messenger.setMockMethodCallHandler(channel, null); databaseFactory = previousFactory; });
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF059669)),
        useMaterial3: true, fontFamily: 'PreviewSans'),
      home: Scaffold(appBar: AppBar(title: const Text('Merchant information')),
        body: const SingleChildScrollView(padding: EdgeInsets.all(16), child: MerchantChoices(
          availability: MerchantFeaturesAvailability(origin: 'https://example.invalid', lookup: true, sharing: true)))),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Live merchant lookup'), findsOneWidget);
    expect(find.text('Share merchant corrections'), findsOneWidget);
    await expectLater(find.byType(Scaffold), matchesGoldenFile('goldens/merchant-choices.png'));
  });
}
