import 'dart:convert';

import 'package:expense_log_app/core/db/ledger_repository.dart'
    show DuplicateReview, TransferLink;
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/reports/ledger_spending_report.dart';
import 'package:expense_log_app/ui/format_ledger_money.dart';
import 'package:expense_log_app/ui/screens/reports_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/ledger_category_asset.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('screen and advisor use only confirmed ledger expenses', (
    tester,
  ) async {
    final catalog = installLedgerCategoryAsset();
    FlutterSecureStorage.setMockInitialValues({
      'byok_api_key_gemini': 'sample-key',
    });
    final now = DateTime.now();
    final month = DateTime(now.year, now.month);
    final endExclusive = DateTime(now.year, now.month + 1);
    final groceryId = catalog.categories
        .firstWhere(
          (category) =>
              category.primaryName == 'Supermarket & General Groceries',
        )
        .uuid;
    final shoppingId = catalog.categories
        .firstWhere(
          (category) => category.primaryName == 'Electronics & Gadgets',
        )
        .uuid;
    final entries = [
      _entry(
        id: 'confirmed',
        minorUnits: -10000,
        categoryId: groceryId,
        date: DateTime(now.year, now.month, 4),
        merchant: 'Confirmed merchant',
      ),
      _entry(
        id: 'duplicate-candidate',
        minorUnits: -70000,
        categoryId: shoppingId,
        date: DateTime(now.year, now.month, 5),
        merchant: 'Duplicate merchant',
        needsReview: true,
        possibleDuplicate: true,
      ),
      _entry(
        id: 'linked-outgoing',
        minorUnits: -30000,
        categoryId: shoppingId,
        date: DateTime(now.year, now.month, 6),
        merchant: 'Transfer out',
      ),
      _entry(
        id: 'linked-incoming',
        minorUnits: 30000,
        categoryId: null,
        date: DateTime(now.year, now.month, 6),
        merchant: 'Transfer in',
        treatment: LedgerEntryTreatment.income,
      ),
    ];
    const duplicateReviews = <DuplicateReview>[
      (
        candidateEntryId: 'duplicate-candidate',
        originalEntryId: 'confirmed',
        decision: null,
      ),
    ];
    const transferLinks = <TransferLink>[
      (outgoingEntryId: 'linked-outgoing', incomingEntryId: 'linked-incoming'),
    ];
    final report = LedgerSpendingReport.forPeriod(
      entries,
      startDate: month,
      endDateExclusive: endExclusive,
      duplicateReviews: duplicateReviews,
      transferLinks: transferLinks,
    );
    const currency = (currencyCode: 'INR', currencyPrecision: 2);
    expect(
      report.expensesByCurrency[currency]!.totalMinorUnits,
      BigInt.from(10000),
    );
    expect(
      report.reviewEntries.map((entry) => entry.id),
      ['duplicate-candidate'],
    );

    String? requestBody;
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ReportsScreen(
            categories: [for (final category in catalog.categories) (id: category.uuid,
              name: category.primaryName, primaryLabel: category.primaryLabel,
              reportingLabelOverride: null, isBuiltIn: true)],
            entries: entries,
            duplicateReviews: duplicateReviews,
            transferLinks: transferLinks,
            monthlyLimit: 1000,
            onRefresh: () {},
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.textContaining('Confirmed expenses · INR'), findsOneWidget);
      expect(
        find.text(formatLedgerMinorUnits(BigInt.from(10000), currency)),
        findsOneWidget,
      );
      final category = find.text('Groceries & Essentials: ₹100');
      await tester.scrollUntilVisible(category, 150);
      expect(category, findsOneWidget);
      expect(find.textContaining('Electronics & Gadgets:'), findsNothing);
      final suggestions = find.text('Get AI Suggestions');
      await tester.scrollUntilVisible(suggestions, 150);
      await tester.tap(suggestions.hitTestable());
      await tester.pumpAndSettle();
      expect(requestBody, isNull);
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();
    }, () => MockClient((request) async {
      requestBody = request.body;
      return http.Response(jsonEncode({
        'candidates': [
          {'content': {'parts': [{'text': 'Sample advice'}]}}
        ]
      }), 200);
    }));

    expect(requestBody, isNotNull);
    expect(requestBody, contains('INR / Groceries & Essentials: ₹100'));
    expect(requestBody, isNot(contains('700')));
    expect(requestBody, isNot(contains('300')));
    expect(requestBody, isNot(contains(groceryId)));
    expect(requestBody, isNot(contains(shoppingId)));
    expect(requestBody, isNot(contains('Confirmed merchant')));
    expect(requestBody, isNot(contains('Duplicate merchant')));
  });
}

LedgerEntry _entry({
  required String id,
  required int minorUnits,
  required DateTime date,
  required String? categoryId,
  String merchant = 'Sample merchant',
  LedgerEntryTreatment treatment = LedgerEntryTreatment.expense,
  bool needsReview = false,
  bool possibleDuplicate = false,
}) {
  return LedgerEntry(
    id: id,
    observation: LedgerEntryObservation(
      amount: MinorUnitMoney(
        minorUnits: minorUnits,
        currencyCode: 'INR',
        currencyPrecision: 2,
      ),
      sourceDate: date,
      sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
      capturedAt: date,
      merchantLabel: merchant,
      provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual),
    ),
    userSelectedTreatment: treatment,
    userSelectedCategoryId: categoryId,
    needsReview: needsReview,
    possibleDuplicate: possibleDuplicate,
  );
}
