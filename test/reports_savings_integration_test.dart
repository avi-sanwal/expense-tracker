import 'package:expense_log_app/models/account_identity.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/ai_advisor/offline_model_service.dart';
import 'package:expense_log_app/ui/screens/reports_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';

import 'support/ledger_category_asset.dart';

LedgerEntry _entry(String id, String account, int units, DateTime day, {bool confirmedTransfer = false}) => LedgerEntry(
  id: id, userSelectedAccountId: account,
  userSelectedTreatment: confirmedTransfer ? LedgerEntryTreatment.transfer : null,
  observation: LedgerEntryObservation(
    amount: MinorUnitMoney(minorUnits: units, currencyCode: 'INR', currencyPrecision: 2),
    sourceDate: day, sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
    provenance: const LedgerEntryProvenance(source: LedgerEntrySource.statement),
  ),
);

void main() {
  testWidgets('possible reciprocal one-sided transfers remain in savings review', (tester) async {
    installLedgerCategoryAsset();
    final now = DateTime.now();
    final accounts = [
      Account(id: 'bank', type: AccountType.bankSavings, currency: 'INR', alias: 'Bank'),
      Account(id: 'fd', type: AccountType.fixedDeposit, currency: 'INR', alias: 'Deposit'),
    ];
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ReportsScreen(
      entries: [
        _entry('out', 'bank', -1200, now, confirmedTransfer: true),
        _entry('in', 'fd', 1200, now, confirmedTransfer: true),
      ],
      categories: const [], accounts: accounts, duplicateReviews: const [],
      savingsCounterparties: const {'out': 'fd', 'in': 'bank'},
      transferLinks: const [], monthlyLimit: 1000, onRefresh: () {},
    ))));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Savings & Investments'), 160);
    expect(find.text('No confirmed contributions in this month.'), findsOneWidget);
    expect(find.text('Needs review (2)'), findsOneWidget);
    expect(find.textContaining('Possible matching transfer'), findsNWidgets(2));
  });

  testWidgets('savings follows report month without entering spending totals', (tester) async {
    installLedgerCategoryAsset();
    final model = OfflineModelService();
    addTearDown(model.dispose);
    final now = DateTime.now();
    final thisMonth = DateTime(now.year, now.month, 1);
    final previousMonth = DateTime(now.year, now.month - 1, 1);
    final accounts = [
      Account(id: 'bank', type: AccountType.bankSavings, currency: 'INR', alias: 'Bank'),
      Account(id: 'fd', type: AccountType.fixedDeposit, currency: 'INR', alias: 'Deposit'),
    ];
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ReportsScreen(
      entries: [
        _entry('out', 'bank', -100001, thisMonth), _entry('in', 'fd', 100001, thisMonth),
        _entry('old-out', 'bank', -2200, previousMonth), _entry('old-in', 'fd', 2200, previousMonth),
        _entry('one-sided', 'bank', -1234, thisMonth, confirmedTransfer: true),
        _entry('unresolved-return', 'fd', -2000, thisMonth, confirmedTransfer: true),
      ],
      categories: const [], accounts: accounts, duplicateReviews: const [],
      savingsCounterparties: const {'one-sided': 'fd', 'unresolved-return': 'bank'},
      transferLinks: const [
        (outgoingEntryId: 'out', incomingEntryId: 'in'),
        (outgoingEntryId: 'old-out', incomingEntryId: 'old-in'),
      ],
      monthlyLimit: 1000, onRefresh: () {}, offlineModel: model,
    ))));
    await tester.pumpAndSettle();
    expect(find.text('No confirmed expenses in this month.'), findsWidgets);
    await tester.scrollUntilVisible(find.text('Savings & Investments'), 160);
    expect(find.text('INR: \u20b91,012.35'), findsOneWidget);
    await tester.scrollUntilVisible(find.textContaining('Principal unconfirmed'), 120);
    expect(find.textContaining('Principal unconfirmed'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('This month'), -160);
    await tester.tap(find.text('This month'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(DateFormat.yMMMM().format(previousMonth)).last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Savings & Investments'), 160);
    expect(find.text('INR: \u20b922'), findsOneWidget);
    expect(find.text('INR: \u20b91,012.35'), findsNothing);
  });
}
