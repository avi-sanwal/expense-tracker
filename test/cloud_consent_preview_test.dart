import 'dart:io';

import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/ui/screens/reports_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ledger_category_asset.dart';

void main() {
  testWidgets('capture cloud advice preview without sending', (tester) async {
    await tester.runAsync(() async {
      final font = await File('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf').readAsBytes();
      final loader = FontLoader('PreviewSans')..addFont(Future.value(font.buffer.asByteData()));
      await loader.load();
      final icons = await File(Platform.environment['MATERIAL_ICON_FONT']!).readAsBytes();
      final iconLoader = FontLoader('MaterialIcons')..addFont(Future.value(icons.buffer.asByteData()));
      await iconLoader.load();
    });
    final catalog = installLedgerCategoryAsset();
    final category = catalog.categories.firstWhere((item) => item.primaryName == 'Food Delivery');
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final now = DateTime.now();
    final entry = LedgerEntry(id: 'sample', userSelectedTreatment: LedgerEntryTreatment.expense,
      userSelectedCategoryId: category.uuid,
      observation: LedgerEntryObservation(
        amount: MinorUnitMoney(minorUnits: -12500, currencyCode: 'INR', currencyPrecision: 2),
        sourceDate: DateTime(now.year, now.month, 1), sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual),
      ));
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF059669)),
          useMaterial3: true, fontFamily: 'PreviewSans'),
      home: Scaffold(body: ReportsScreen(
        entries: [entry],
        categories: [for (final item in catalog.categories) (id: item.uuid, name: item.primaryName,
          primaryLabel: item.primaryLabel, reportingLabelOverride: null, isBuiltIn: true)],
        duplicateReviews: const [], transferLinks: const [], monthlyLimit: 1000, onRefresh: () {},
      )),
    ));
    await tester.pumpAndSettle();
    final suggestions = find.text('Get AI Suggestions');
    final scrollable = find.descendant(of: find.byType(ReportsScreen), matching: find.byType(Scrollable)).first;
    await tester.scrollUntilVisible(suggestions, 150, scrollable: scrollable);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Gemini'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OpenAI').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(suggestions);
    await tester.tap(suggestions.hitTestable());
    await tester.pumpAndSettle();
    expect(find.textContaining('to OpenAI?'), findsOneWidget);
    expect(find.byType(SelectableText), findsOneWidget);
    expect(find.text('Send'), findsOneWidget);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/cloud-consent-preview.png'));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });
}
