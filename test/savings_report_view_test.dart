import 'package:expense_log_app/models/account_identity.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/reports/ledger_savings_report.dart';
import 'package:expense_log_app/ui/widgets/savings_report_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

LedgerEntry _entry(String id, String account, int amount) => LedgerEntry(
  id: id, userSelectedAccountId: account,
  observation: LedgerEntryObservation(
    amount: MinorUnitMoney(minorUnits: amount, currencyCode: 'INR', currencyPrecision: 2),
    sourceDate: DateTime(2026, 2, 1), sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
    provenance: const LedgerEntryProvenance(source: LedgerEntrySource.statement),
  ),
);

void main() {
  testWidgets('shows exact contribution and keeps an unsplit return in review', (tester) async {
    final accounts = [
      Account(id: 'bank', type: AccountType.bankSavings, currency: 'INR', alias: 'Bank'),
      Account(id: 'investment', type: AccountType.investment, currency: 'INR', alias: 'Investment'),
    ];
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(
      child: SavingsReportView(month: DateTime(2026, 2), accounts: accounts, entries: [
        _entry('deposit', 'bank', -100001), _entry('deposit-peer', 'investment', 100001),
        _entry('return', 'investment', -20000), _entry('return-peer', 'bank', 20000),
      ], transferLinks: const [
        (outgoingEntryId: 'deposit', incomingEntryId: 'deposit-peer'),
        (outgoingEntryId: 'return', incomingEntryId: 'return-peer'),
      ]),
    ))));
    expect(find.text('Net contributions - February 2026'), findsOneWidget);
    expect(find.text('INR: \u20b91,000.01'), findsOneWidget);
    expect(find.text('Included movements'), findsOneWidget);
    expect(find.text('Bank to Investment'), findsOneWidget);
    expect(find.text('Needs review (1)'), findsOneWidget);
    expect(find.textContaining('Principal unconfirmed'), findsOneWidget);
    expect(find.text('Investment to Bank'), findsOneWidget);
  });

  testWidgets('explains an empty month', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SavingsReportView(
      month: DateTime(2026, 2), entries: const [], accounts: const [], transferLinks: const [],
    ))));
    expect(find.text('No confirmed contributions in this month.'), findsOneWidget);
    expect(find.textContaining('Needs review'), findsNothing);
  });

  testWidgets('formats a confirmed negative net contribution exactly', (tester) async {
    final bank = Account(id: 'bank', type: AccountType.bankSavings, currency: 'INR');
    final investment = Account(id: 'investment', type: AccountType.investment, currency: 'INR');
    final observed = _entry('return', 'investment', -100001);
    final confirmed = LedgerEntry(
      id: observed.id, observation: observed.observation,
      userSelectedAccountId: 'investment', userSelectedTreatment: LedgerEntryTreatment.transfer,
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SavingsReportView(
      month: DateTime(2026, 2), entries: const [], accounts: const [], transferLinks: const [],
      additionalMovements: [LedgerSavingsMovement(
        id: 'return', anchor: confirmed, fromAccount: investment, toAccount: bank,
        principal: MinorUnitMoney(minorUnits: 100001, currencyCode: 'INR', currencyPrecision: 2),
      )],
    ))));
    expect(find.text('INR: -\u20b91,000.01'), findsOneWidget);
  });

  testWidgets('distinguishes the same currency at different precisions', (tester) async {
    final bank = Account(id: 'bank', type: AccountType.bankSavings, currency: 'USD');
    final investment = Account(id: 'investment', type: AccountType.investment, currency: 'USD');
    LedgerSavingsMovement movement(int precision, int minorUnits) {
      final amount = MinorUnitMoney(minorUnits: -minorUnits, currencyCode: 'USD', currencyPrecision: precision);
      return LedgerSavingsMovement(
        id: 'movement-$precision',
        anchor: LedgerEntry(id: 'entry-$precision', userSelectedAccountId: 'bank',
          userSelectedTreatment: LedgerEntryTreatment.transfer,
          observation: LedgerEntryObservation(amount: amount, sourceDate: DateTime(2026, 2, 1),
            sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
            provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual))),
        fromAccount: bank, toAccount: investment,
        principal: MinorUnitMoney(minorUnits: minorUnits, currencyCode: 'USD', currencyPrecision: precision),
      );
    }
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(
      child: SavingsReportView(month: DateTime(2026, 2), entries: const [], accounts: const [],
        transferLinks: const [], additionalMovements: [movement(2, 100), movement(3, 1000)]),
    ))));
    expect(find.text('USD \u00b7 2 decimals: USD 1'), findsOneWidget);
    expect(find.text('USD \u00b7 3 decimals: USD 1'), findsOneWidget);
  });
}
