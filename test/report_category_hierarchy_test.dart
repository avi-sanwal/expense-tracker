import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/ui/screens/reports_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ledger_category_asset.dart';

void main() {
  testWidgets('groups signed entries and separates same-name category UUIDs', (tester) async {
    installLedgerCategoryAsset();
    final now = DateTime.now();
    final current = DateTime(now.year, now.month, 1);
    final previous = DateTime(now.year, now.month - 1, 1);
    final categories = [
      (id: 'public', name: 'Lessons', primaryLabel: 'Learning', reportingLabelOverride: null, isBuiltIn: true),
      (id: 'private', name: 'Lessons', primaryLabel: 'Learning', reportingLabelOverride: null, isBuiltIn: false),
    ];
    LedgerEntry entry(String id, int units, DateTime date, String? category, {
      LedgerEntryTreatment treatment = LedgerEntryTreatment.expense, String currency = 'INR',
    }) => LedgerEntry(id: id, userSelectedCategoryId: category, userSelectedTreatment: treatment,
      observation: LedgerEntryObservation(
        amount: MinorUnitMoney(minorUnits: units, currencyCode: currency, currencyPrecision: 2),
        sourceDate: date, sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        merchantLabel: id, provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual),
      ));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ReportsScreen(
      categories: categories,
      entries: [
        entry('old purchase', -10000, previous, 'private'),
        entry('private refund', 8000, current, null, treatment: LedgerEntryTreatment.refund),
        entry('public purchase', -3000, current, 'public'),
        entry('unknown purchase', -500, current, null),
        entry('dollar purchase', -700, current, 'public', currency: 'USD'),
      ],
      refundLinks: const [(refundEntryId: 'private refund', expenseEntryId: 'old purchase', componentKind: null)],
      duplicateReviews: const [], transferLinks: const [], monthlyLimit: 1000, onRefresh: () {},
    ))));
    await tester.pumpAndSettle();
    final group = find.text('Learning: -₹50');
    await tester.ensureVisible(group);
    await tester.pumpAndSettle();
    expect(find.text('Uncategorized: ₹5', skipOffstage: false), findsOneWidget);
    await tester.tap(group);
    await tester.pumpAndSettle();
    final private = find.byKey(const ValueKey('report-category-private'));
    final public = find.byKey(const ValueKey('report-category-public'));
    expect(find.text('Lessons (Private): -₹80'), findsOneWidget);
    expect(find.text('Lessons (Built-in): ₹30'), findsOneWidget);
    await tester.ensureVisible(private);
    await tester.pumpAndSettle();
    await tester.tap(private);
    await tester.pumpAndSettle();
    expect(find.text('private refund'), findsOneWidget);
    expect(find.text('public purchase'), findsNothing);
    await tester.ensureVisible(public);
    await tester.pumpAndSettle();
    await tester.tap(public);
    await tester.pumpAndSettle();
    expect(find.text('public purchase'), findsOneWidget);
    expect(find.text('private refund'), findsNothing);
    expect(find.text('dollar purchase'), findsNothing);
    expect(find.text('old purchase'), findsNothing);
  });
}
