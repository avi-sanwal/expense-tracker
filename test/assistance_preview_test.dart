import 'dart:io';

import 'package:expense_log_app/models/app_preferences.dart';
import 'package:expense_log_app/ui/screens/setup_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('capture unselected assistance choices', (tester) async {
    await tester.runAsync(() async {
      final font = await File('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf').readAsBytes();
      final loader = FontLoader('PreviewSans')
        ..addFont(Future.value(font.buffer.asByteData()));
      await loader.load();
      final icons = await File(Platform.environment['MATERIAL_ICON_FONT']!).readAsBytes();
      final iconLoader = FontLoader('MaterialIcons')
        ..addFont(Future.value(icons.buffer.asByteData()));
      await iconLoader.load();
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF059669)),
        useMaterial3: true,
        fontFamily: 'PreviewSans',
      ),
      home: SetupScreen(
        monthlyLimit: 25000,
        yearlyLimit: 300000,
        telemetryRecipient: null,
        initialStep: SetupStep.assistance,
        onProgress: ({required step, monthlyLimit, yearlyLimit, assistanceChoice, required saveAssistanceChoice}) async {},
        onFinish: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async {},
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Choose assistance'), findsOneWidget);
    for (final label in ['On-device Qwen', 'Cloud', 'None']) {
      final choice = find.widgetWithText(RadioListTile<AssistanceChoice>, label);
      expect(choice, findsOneWidget);
      expect(tester.widget<RadioListTile<AssistanceChoice>>(choice).groupValue, isNull);
    }
    await expectLater(find.byType(Scaffold), matchesGoldenFile('goldens/assistance-preview.png'));
  });
}
