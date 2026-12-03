import 'dart:io';

import 'package:expense_log_app/models/app_preferences.dart';
import 'package:expense_log_app/ui/screens/setup_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('capture setup welcome, notifications and targets', (tester) async {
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
    const channel = MethodChannel('com.expenselog/notifications_control');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'hasNotificationAccess': return false;
        case 'getNotificationApps': return [
          {'packageName': 'sample.bank', 'label': 'Sample bank', 'selected': true},
        ];
        default: throw StateError('Unexpected notification operation');
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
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
        initialStep: SetupStep.welcome,
        onProgress: ({required step, monthlyLimit, yearlyLimit}) async {},
        onFinish: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async {},
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Welcome to Expense Log'), findsOneWidget);
    await expectLater(find.byType(Scaffold), matchesGoldenFile('goldens/setup-welcome.png'));
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Notification access'), findsOneWidget);
    expect(find.text('Notification access: Not granted'), findsOneWidget);
    expect(find.text('Selected apps: Sample bank'), findsOneWidget);
    await expectLater(find.byType(Scaffold), matchesGoldenFile('goldens/setup-notifications.png'));
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Set spending targets'), findsOneWidget);
    await expectLater(find.byType(Scaffold), matchesGoldenFile('goldens/setup-targets.png'));
  });
}
