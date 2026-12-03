import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/models/ledger_payment_split.dart';
import 'package:expense_log_app/ui/widgets/payment_breakdown_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('partial payment is exact, validates, saves, and reopens', (
    tester,
  ) async {
    final amount = MinorUnitMoney(
      minorUnits: -1123,
      currencyCode: 'USD',
      currencyPrecision: 3,
    );
    List<LedgerPaymentComponent>? saved;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(builder: (context) => TextButton(
          onPressed: () async {
            saved = await showPaymentBreakdownDialog(
              context,
              amount: amount,
              components: saved ?? [],
            );
          },
          child: const Text('Open'),
        )),
      ),
    ));

    Future<void> enter(String label, String value) async {
      await tester.enterText(find.widgetWithText(TextField, label), value);
      await tester.pumpAndSettle();
    }

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Payment breakdown'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Save breakdown')).onPressed, isNull);
    expect(find.textContaining('No components entered.'), findsOneWidget);
    await enter('Principal', '0');
    await tester.tap(find.text('Save breakdown'));
    await tester.pumpAndSettle();
    expect(find.text('Payment breakdown'), findsOneWidget);
    expect(saved, isNull);
    expect(find.textContaining('Enter positive amounts'), findsOneWidget);
    await enter('Principal', '');
    final semantics = tester.ensureSemantics();
    try {
      await enter('Principal', '0.100');
      expect(find.ancestor(
        of: find.textContaining('1.023'),
        matching: find.byWidgetPredicate((widget) => widget is Semantics && widget.properties.liveRegion == true),
      ), findsWidgets);
      await enter('Interest', '0.200');
      expect(find.textContaining('Unresolved'), findsOneWidget);
      expect(find.textContaining('0.823'), findsOneWidget);
      expect(find.ancestor(
        of: find.textContaining('0.823'),
        matching: find.byWidgetPredicate((widget) => widget is Semantics && widget.properties.liveRegion == true),
      ), findsWidgets);
    } finally {
      semantics.dispose();
    }

    await enter('Fees', '0.0001');
    await tester.tap(find.text('Save breakdown'));
    await tester.pumpAndSettle();
    expect(find.text('Payment breakdown'), findsOneWidget);
    expect(saved, isNull);

    await enter('Fees', '0');
    await tester.tap(find.text('Save breakdown'));
    await tester.pumpAndSettle();
    expect(find.text('Payment breakdown'), findsOneWidget);
    expect(saved, isNull);

    await enter('Fees', '0.824');
    await tester.tap(find.text('Save breakdown'));
    await tester.pumpAndSettle();
    expect(find.text('Payment breakdown'), findsOneWidget);
    expect(saved, isNull);

    await enter('Fees', '');
    await tester.tap(find.text('Save breakdown'));
    await tester.pumpAndSettle();
    expect(find.text('Payment breakdown'), findsNothing);
    expect(saved, isNotNull);
    expect({for (final component in saved!) component.kind: component.amount.minorUnits}, {
      LedgerPaymentComponentKind.principal: -100,
      LedgerPaymentComponentKind.interest: -200,
    });
    expect(saved!.every((component) =>
        component.amount.currencyCode == 'USD' &&
        component.amount.currencyPrecision == 3), isTrue);

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.textContaining('0.823'), findsOneWidget);
    expect(double.parse(tester.widget<TextField>(
      find.widgetWithText(TextField, 'Principal'),
    ).controller!.text), 0.1);
    expect(double.parse(tester.widget<TextField>(
      find.widgetWithText(TextField, 'Interest'),
    ).controller!.text), 0.2);
    final existing = saved;
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(saved, isNull);

    saved = existing;
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Remove breakdown'), findsOneWidget);
    await tester.tap(find.text('Remove breakdown'));
    await tester.pumpAndSettle();
    expect(find.text('Payment breakdown'), findsNothing);
    expect(saved, isNotNull);
    expect(saved, isEmpty);
  });
}
