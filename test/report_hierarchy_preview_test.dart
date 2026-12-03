import 'dart:io';

import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/ui/screens/reports_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ledger_category_asset.dart';

void main() {
  testWidgets('capture report groups and signed refund drilldown', (tester) async {
    await tester.runAsync(() async {
      final font = await File('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf').readAsBytes();
      await (FontLoader('PreviewSans')..addFont(Future.value(font.buffer.asByteData()))).load();
      final icons = await File(Platform.environment['MATERIAL_ICON_FONT']!).readAsBytes();
      await (FontLoader('MaterialIcons')..addFont(Future.value(icons.buffer.asByteData()))).load();
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    installLedgerCategoryAsset();
    final now = DateTime.now();
    final current = DateTime(now.year, now.month, 1);
    final previous = DateTime(now.year, now.month - 1, 1);
    LedgerEntry entry(String id, int units, DateTime date, String? category, {
      LedgerEntryTreatment treatment = LedgerEntryTreatment.expense,
    }) => LedgerEntry(
      id: id, userSelectedCategoryId: category, userSelectedTreatment: treatment,
      observation: LedgerEntryObservation(
        amount: MinorUnitMoney(minorUnits: units, currencyCode: 'INR', currencyPrecision: 2),
        sourceDate: date, sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        merchantLabel: id, provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual),
      ),
    );
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF059669)),
        useMaterial3: true, fontFamily: 'PreviewSans'),
      home: Scaffold(body: ReportsScreen(
        categories: const [
          (id: 'sample-public', name: 'Lessons', primaryLabel: 'Learning', reportingLabelOverride: null, isBuiltIn: true),
          (id: 'sample-private', name: 'Lessons', primaryLabel: 'Learning', reportingLabelOverride: null, isBuiltIn: false),
          (id: 'sample-food', name: 'Groceries', primaryLabel: 'Food', reportingLabelOverride: null, isBuiltIn: true),
        ],
        entries: [
          entry('Earlier purchase', -10000, previous, 'sample-private'),
          entry('Sample refund', 8000, current, null, treatment: LedgerEntryTreatment.refund),
          entry('Sample lesson', -3000, current, 'sample-public'),
          entry('Sample groceries', -7000, current, 'sample-food'),
        ],
        refundLinks: const [(refundEntryId: 'Sample refund', expenseEntryId: 'Earlier purchase', componentKind: null)],
        duplicateReviews: const [], transferLinks: const [], monthlyLimit: 1000, onRefresh: () {},
      )),
    ));
    await tester.pumpAndSettle();
    final group = find.text('Learning: -₹50');
    await tester.ensureVisible(group);
    await tester.pumpAndSettle();
    await expectLater(find.byType(Scaffold), matchesGoldenFile('goldens/report-groups.png'));
    await tester.tap(group);
    await tester.pumpAndSettle();
    final category = find.byKey(const ValueKey('report-category-sample-private'));
    await tester.ensureVisible(category);
    await tester.pumpAndSettle();
    await tester.tap(category);
    await tester.pumpAndSettle();
    final refund = find.text('Sample refund');
    await tester.ensureVisible(refund);
    await tester.pumpAndSettle();
    expect(refund, findsOneWidget);
    await expectLater(find.byType(Scaffold), matchesGoldenFile('goldens/report-refund-detail.png'));
  });
}
