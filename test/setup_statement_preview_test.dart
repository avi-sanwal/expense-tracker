import 'dart:io';

import 'package:expense_log_app/models/app_preferences.dart';
import 'package:expense_log_app/ui/screens/setup_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('capture optional statement setup', (tester) async {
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
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF059669)),
        useMaterial3: true,
        fontFamily: 'PreviewSans',
      ),
      home: SetupScreen(
        monthlyLimit: 25000,
        yearlyLimit: 300000,
        telemetryRecipient: null,
        initialStep: SetupStep.statement,
        onProgress: ({required step, monthlyLimit, yearlyLimit, assistanceChoice, required saveAssistanceChoice}) async {},
        onFinish: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async {},
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Import a statement'), findsOneWidget);
    expect(find.text('Choose statement'), findsOneWidget);
    expect(find.text('Skip statement'), findsOneWidget);
    await expectLater(find.byType(SetupScreen), matchesGoldenFile('goldens/setup-statement.png'));
  });
}
