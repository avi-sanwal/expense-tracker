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
    await enter('Principal', '0.100');
    await enter('Interest', '0.200');
    expect(find.textContaining('Unresolved'), findsOneWidget);
    expect(find.textContaining('0.823'), findsOneWidget);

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
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(saved, isNull);
  });
}
