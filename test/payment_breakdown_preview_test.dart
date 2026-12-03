import 'dart:io';

import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/ui/widgets/payment_breakdown_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('capture a partial payment breakdown', (tester) async {
    await tester.runAsync(() async {
      final font = await File('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf')
          .readAsBytes();
      final loader = FontLoader('PreviewSans')
        ..addFont(Future.value(font.buffer.asByteData()));
      await loader.load();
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
      home: Scaffold(
        body: Builder(builder: (context) => TextButton(
          onPressed: () => showPaymentBreakdownDialog(
            context,
            amount: MinorUnitMoney(
              minorUnits: -100000,
              currencyCode: 'INR',
              currencyPrecision: 2,
            ),
            components: const [],
          ),
          child: const Text('Open'),
        )),
      ),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Principal'), '800');
    await tester.enterText(find.widgetWithText(TextField, 'Interest'), '50');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(AlertDialog),
      matchesGoldenFile('goldens/payment-breakdown-preview.png'),
    );
  });
}
