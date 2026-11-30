import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:expense_log_app/ui/screens/setup_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('capture the first-run optional features', (tester) async {
    const preview = ValueKey('preview');
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(430, 860);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.runAsync(() async {
      final fontFile = File(Platform.environment['EXPENSE_PREVIEW_FONT']!);
      final loader = FontLoader('Preview Sans');
      loader.addFont(fontFile.readAsBytes().then(ByteData.sublistView));
      await loader.load();
    });

    await tester.pumpWidget(RepaintBoundary(
      key: preview,
      child: MaterialApp(
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF059669)),
          useMaterial3: true,
          fontFamily: 'Preview Sans',
        ),
        home: SetupScreen(
          monthlyLimit: 25000,
          yearlyLimit: 300000,
          telemetryRecipient: null,
          onFinish: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async {},
        ),
      ),
    ));
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Offline AI'), findsOneWidget);
    final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(preview));
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      try {
        final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        await File('offline-ai-first-run.png').writeAsBytes(Uint8List.sublistView(data));
      } finally {
        image.dispose();
      }
    });
  });
}
