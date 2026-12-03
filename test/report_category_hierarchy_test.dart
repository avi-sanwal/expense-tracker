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
    final reportScrollable = find.descendant(
      of: find.byType(ReportsScreen), matching: find.byType(Scrollable),
    ).first;
    await tester.scrollUntilVisible(private, 150, scrollable: reportScrollable);
    await tester.pumpAndSettle();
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

  testWidgets('collision labels distinguish private categories and special groups', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      installLedgerCategoryAsset();
      final now = DateTime.now();
      LedgerEntry entry(String id, String? category) => LedgerEntry(
        id: id, userSelectedCategoryId: category, userSelectedTreatment: LedgerEntryTreatment.expense,
        observation: LedgerEntryObservation(
          amount: MinorUnitMoney(minorUnits: -500, currencyCode: 'INR', currencyPrecision: 2),
          sourceDate: DateTime(now.year, now.month, 1),
          sourceDatePrecision: LedgerEntryDatePrecision.calendarDate, merchantLabel: id,
          provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual),
        ),
      );
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: ReportsScreen(
        categories: const [
          (id: 'category-0001', name: 'Lessons', primaryLabel: 'Uncategorized', reportingLabelOverride: null, isBuiltIn: false),
          (id: 'category-0002', name: 'Lessons', primaryLabel: 'Uncategorized', reportingLabelOverride: null, isBuiltIn: false),
        ],
        entries: [entry('first entry', 'category-0001'), entry('second entry', 'category-0002'), entry('unassigned entry', null)],
        duplicateReviews: const [], transferLinks: const [], monthlyLimit: 1000, onRefresh: () {},
      ))));
      await tester.pumpAndSettle();
      final group = find.text('Uncategorized (reporting label): ₹10');
      final special = find.text('Uncategorized: ₹5');
      await tester.ensureVisible(group);
      await tester.pumpAndSettle();
      expect(special, findsOneWidget);
      await tester.tap(group);
      await tester.pumpAndSettle();
      expect(find.text('Lessons (Private) (ID 0001): ₹5'), findsOneWidget);
      expect(find.text('Lessons (Private) (ID 0002): ₹5'), findsOneWidget);
      final second = find.byKey(const ValueKey('report-category-category-0002'));
      await tester.ensureVisible(second);
      await tester.pumpAndSettle();
      await tester.tap(second);
      await tester.pumpAndSettle();
      expect(find.text('second entry'), findsOneWidget);
      expect(find.text('first entry'), findsNothing);
      expect(find.text('unassigned entry'), findsNothing);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('marker-like reporting labels remain distinct and open their own entries', (tester) async {
    installLedgerCategoryAsset();
    final now = DateTime.now();
    LedgerEntry entry(String id, String? category) => LedgerEntry(
      id: id, userSelectedCategoryId: category, userSelectedTreatment: LedgerEntryTreatment.expense,
      observation: LedgerEntryObservation(
        amount: MinorUnitMoney(minorUnits: -500, currencyCode: 'INR', currencyPrecision: 2),
        sourceDate: DateTime(now.year, now.month, 1), sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        merchantLabel: id, provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual),
      ),
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ReportsScreen(
      categories: const [
        (id: 'plain', name: 'Plain category', primaryLabel: 'Uncategorized', reportingLabelOverride: null, isBuiltIn: false),
        (id: 'marker', name: 'Marker category', primaryLabel: 'Uncategorized (reporting label)', reportingLabelOverride: null, isBuiltIn: false),
      ],
      entries: [entry('plain entry', 'plain'), entry('marker entry', 'marker'), entry('special entry', null)],
      duplicateReviews: const [], transferLinks: const [], monthlyLimit: 1000, onRefresh: () {},
    ))));
    await tester.pumpAndSettle();
    final options = [
      ('Uncategorized: ₹5', 'uncategorized', 'special entry'),
      ('Uncategorized (reporting label): ₹5', 'plain', 'plain entry'),
      ('Uncategorized (reporting label) (reporting label): ₹5', 'marker', 'marker entry'),
    ];
    for (final option in options) {
      final group = find.text(option.$1);
      await tester.ensureVisible(group);
      await tester.pumpAndSettle();
      expect(group, findsOneWidget);
      await tester.tap(group);
      await tester.pumpAndSettle();
      final category = find.byKey(ValueKey('report-category-${option.$2}'));
      await tester.ensureVisible(category);
      await tester.pumpAndSettle();
      await tester.tap(category);
      await tester.pumpAndSettle();
      expect(find.text(option.$3), findsOneWidget);
      for (final other in options.where((item) => item != option)) {
        expect(find.text(other.$3), findsNothing);
      }
    }
  });
}
