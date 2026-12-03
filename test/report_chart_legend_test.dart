import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/ui/screens/reports_screen.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ledger_category_asset.dart';

void main() {
  testWidgets('positive group markers match chart sections; zero and negative have none', (tester) async {
    installLedgerCategoryAsset();
    final now = DateTime.now();
    final current = DateTime(now.year, now.month, 1);
    final previous = DateTime(now.year, now.month - 1, 1);
    LedgerEntry entry(String id, int units, DateTime date, String category, {
      LedgerEntryTreatment treatment = LedgerEntryTreatment.expense,
    }) => LedgerEntry(id: id, userSelectedTreatment: treatment, userSelectedCategoryId: category,
      observation: LedgerEntryObservation(
        amount: MinorUnitMoney(minorUnits: units, currencyCode: 'INR', currencyPrecision: 2),
        sourceDate: date, sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual),
      ));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ReportsScreen(
      categories: const [
        (id: 'a', name: 'A', primaryLabel: 'Alpha', reportingLabelOverride: null, isBuiltIn: false),
        (id: 'b', name: 'B', primaryLabel: 'Beta', reportingLabelOverride: null, isBuiltIn: false),
        (id: 'c', name: 'C', primaryLabel: 'Zero', reportingLabelOverride: null, isBuiltIn: false),
        (id: 'd', name: 'D', primaryLabel: 'Negative', reportingLabelOverride: null, isBuiltIn: false),
      ],
      entries: [
        entry('alpha', -2000, current, 'a'), entry('beta', -1000, current, 'b'),
        entry('zero expense', -500, current, 'c'), entry('old zero', -500, previous, 'c'),
        entry('zero refund', 500, current, 'c', treatment: LedgerEntryTreatment.refund),
        entry('old negative', -500, previous, 'd'),
        entry('negative refund', 500, current, 'd', treatment: LedgerEntryTreatment.refund),
      ],
      refundLinks: const [
        (refundEntryId: 'zero refund', expenseEntryId: 'old zero', componentKind: null),
        (refundEntryId: 'negative refund', expenseEntryId: 'old negative', componentKind: null),
      ],
      duplicateReviews: const [], transferLinks: const [], monthlyLimit: 1000, onRefresh: () {},
    ))));
    await tester.pumpAndSettle();
    final chart = tester.widget<PieChart>(find.byType(PieChart));
    expect(chart.data.sections, hasLength(2));
    final alpha = tester.widget<CircleAvatar>(find.byKey(const ValueKey('report-chart-marker-label-Alpha')));
    final beta = tester.widget<CircleAvatar>(find.byKey(const ValueKey('report-chart-marker-label-Beta')));
    expect(alpha.backgroundColor, chart.data.sections[0].color);
    expect(beta.backgroundColor, chart.data.sections[1].color);
    expect(find.byKey(const ValueKey('report-chart-marker-label-Zero')), findsNothing);
    expect(find.byKey(const ValueKey('report-chart-marker-label-Negative')), findsNothing);
    expect(find.text('Zero: ₹0', skipOffstage: false), findsOneWidget);
    expect(find.text('Negative: -₹5', skipOffstage: false), findsOneWidget);
    expect(find.text('Chart shows positive net totals.', skipOffstage: false), findsOneWidget);
  });
}
