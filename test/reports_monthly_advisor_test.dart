import 'dart:async';
import 'dart:convert';

import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/ai_advisor/offline_model_service.dart';
import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:expense_log_app/ui/format_ledger_money.dart';
import 'package:expense_log_app/ui/screens/reports_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/intl.dart';

import 'support/ledger_category_asset.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late BuiltInCategoryCatalog catalog;
  late String foodId;
  late String groceryId;
  late String travelId;

  setUp(() {
    catalog = installLedgerCategoryAsset();
    foodId = catalog.categories
        .firstWhere((category) => category.primaryName == 'Food Delivery')
        .uuid;
    groceryId = catalog.categories
        .firstWhere(
          (category) =>
              category.primaryName == 'Supermarket & General Groceries',
        )
        .uuid;
    travelId = catalog.categories
        .firstWhere((category) => category.primaryName == 'Fuel & EV Charging')
        .uuid;
  });

  testWidgets('offline tips use exact confirmed expenses from the displayed month', (
    tester,
  ) async {
    final offline = _RecordingOfflineModel();
    addTearDown(offline.dispose);
    final now = DateTime.now();
    final current = DateTime(now.year, now.month, 10);
    final previous = DateTime(now.year, now.month - 1, 10);
    final previousLabel = DateFormat.yMMMM().format(previous);
    final entries = [
      _entry(
        id: 'current-expense',
        minorUnits: -90000,
        date: current,
        categoryId: foodId,
        merchant: 'Private current merchant',
      ),
      _entry(
        id: 'previous-expense',
        minorUnits: -60000,
        date: previous,
        categoryId: groceryId,
        merchant: 'Private previous merchant',
      ),
      _entry(
        id: 'previous-refund',
        minorUnits: 10000,
        date: previous,
        categoryId: groceryId,
        treatment: LedgerEntryTreatment.refund,
      ),
    ];

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ReportsScreen(
          categories: [for (final category in catalog.categories) (id: category.uuid,
            name: category.primaryName, primaryLabel: category.primaryLabel,
            reportingLabelOverride: null, isBuiltIn: true)],
          entries: entries,
          duplicateReviews: const [],
          transferLinks: const [],
          monthlyLimit: 1000,
          onRefresh: () {},
          offlineModel: offline,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Confirmed expense categories · INR'), 120,
    );
    expect(find.text('Food & Dining: ₹900', skipOffstage: false), findsOneWidget);
    await tester.scrollUntilVisible(find.text('This month'), -180);
    await tester.tap(find.text('This month'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(previousLabel).last);
    await tester.pumpAndSettle();
    final tips = find.text('Get offline tips');
    await tester.scrollUntilVisible(tips, 180);
    await tester.ensureVisible(tips);
    await tester.pumpAndSettle();
    await tester.tap(tips.hitTestable());
    await tester.pumpAndSettle();

    expect(offline.prompt, contains('Period: $previousLabel'));
    expect(offline.prompt, contains('INR: ₹600'));
    expect(offline.prompt, contains('Target status: ₹400 remaining'));
    expect(offline.prompt, contains('INR / Groceries & Essentials: ₹600'));
    expect(offline.prompt, isNot(contains('900')));
    expect(offline.prompt, isNot(contains('Private')));
    expect(offline.prompt, isNot(contains('refund')));
    expect(offline.prompt, isNot(contains('savings')));
    expect(find.text('Sample offline tips'), findsOneWidget);
  });

  testWidgets('screen compares matching currencies and drills into ledger expenses', (
    tester,
  ) async {
    final now = DateTime.now();
    final thisMonth = DateTime(now.year, now.month, 10);
    final previousMonth = DateTime(now.year, now.month - 1, 10);
    const currency = (currencyCode: 'INR', currencyPrecision: 2);
    final formatter = (BigInt value) => formatLedgerMinorUnits(value, currency);
    final entries = [
      _entry(
        id: 'current-expense',
        minorUnits: -20000,
        date: thisMonth,
        categoryId: foodId,
        merchant: 'Current expense',
      ),
      _entry(
        id: 'current-refund',
        minorUnits: 3000,
        date: thisMonth,
        categoryId: foodId,
        treatment: LedgerEntryTreatment.refund,
        merchant: 'Current refund',
      ),
      _entry(
        id: 'current-whole-unit-inr',
        minorUnits: -7,
        date: thisMonth,
        categoryId: foodId,
        currencyPrecision: 0,
        merchant: 'Whole unit currency observation',
      ),
      _entry(
        id: 'previous-expense',
        minorUnits: -10000,
        date: previousMonth,
        categoryId: groceryId,
        merchant: 'Previous expense',
      ),
    ];

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ReportsScreen(
          categories: [for (final category in catalog.categories) (id: category.uuid,
            name: category.primaryName, primaryLabel: category.primaryLabel,
            reportingLabelOverride: null, isBuiltIn: true)],
          entries: entries,
          duplicateReviews: const [],
          transferLinks: const [],
          monthlyLimit: 1000,
          onRefresh: () {},
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text(formatLedgerMinorUnits(
      BigInt.from(7),
      (currencyCode: 'INR', currencyPrecision: 0),
    )), findsOneWidget);
    expect(
      find.text('${formatLedgerMinorUnits(
        BigInt.from(7),
        (currencyCode: 'INR', currencyPrecision: 0),
      )} more than ${DateFormat.yMMMM().format(previousMonth)}'),
      findsOneWidget,
      reason: 'precision-zero INR must not compare with the prior INR 2 report',
    );
    await tester.scrollUntilVisible(find.text('Confirmed expenses · INR'), 120);
    expect(find.text('Confirmed expenses · INR'), findsOneWidget);
    expect(find.text(formatter(BigInt.from(20000))), findsOneWidget);
    expect(
      find.text('${formatter(BigInt.from(10000))} more than '
          '${DateFormat.yMMMM().format(previousMonth)}'),
      findsOneWidget,
    );
    final categoryLabel = 'Food & Dining: ${formatter(BigInt.from(20000))}';
    await tester.scrollUntilVisible(
      find.text('Confirmed expense categories · INR'), 120,
    );
    expect(find.text(categoryLabel, skipOffstage: false), findsOneWidget);
    final category = find.widgetWithText(ChoiceChip, categoryLabel);
    final reportScrollable = find.descendant(
      of: find.byType(ReportsScreen),
      matching: find.byType(Scrollable),
    ).first;
    await tester.scrollUntilVisible(category, 120, scrollable: reportScrollable);
    await tester.ensureVisible(category);
    await tester.pumpAndSettle();
    await tester.tap(category);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(category).selected, isTrue);
    final child = find.byKey(ValueKey('report-category-$foodId'));
    await tester.ensureVisible(child);
    await tester.pumpAndSettle();
    await tester.tap(child);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Current expense'), 120, scrollable: reportScrollable,
    );
    expect(find.text('Current expense'), findsOneWidget);
    expect(find.text('Current refund'), findsNothing);
    expect(find.text('Previous expense'), findsNothing);
  });

  testWidgets('advisor sends only current-month aggregate ledger totals', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({
      'byok_api_key_gemini': 'sample-key',
    });
    final now = DateTime.now();
    final current = DateTime(now.year, now.month, 10);
    final previous = DateTime(now.year, now.month - 1, 10);
    final privateCategoryId = '2f49ea1c-3f8c-4b5b-bbc2-57d33cc58034';
    String? requestBody;
    String? previewPrompt;
    Uri? requestUri;
    final requestReceived = Completer<void>();

    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ReportsScreen(
            categories: [for (final category in catalog.categories) (id: category.uuid,
              name: category.primaryName, primaryLabel: category.primaryLabel,
              reportingLabelOverride: null, isBuiltIn: true)],
            entries: [
              _entry(
                id: 'food',
                minorUnits: -10123,
                date: current,
                categoryId: foodId,
                merchant: 'Private food merchant',
              ),
              _entry(
                id: 'travel',
                minorUnits: -2500,
                date: current,
                categoryId: travelId,
                merchant: 'Private travel merchant',
              ),
              _entry(
                id: 'private-category',
                minorUnits: -500,
                date: current,
                categoryId: privateCategoryId,
                merchant: 'Private category merchant',
              ),
              _entry(
                id: 'previous-health',
                minorUnits: -50000,
                date: previous,
                categoryId: groceryId,
                merchant: 'Private previous merchant',
              ),
            ],
            duplicateReviews: const [],
            transferLinks: const [],
            monthlyLimit: 1000,
            onRefresh: () {},
          ),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Confirmed expense categories · INR'), 120,
      );
      expect(find.text('Food & Dining: ₹101.23', skipOffstage: false), findsOneWidget);
      await tester.scrollUntilVisible(find.text('This month'), -180);
      await tester.tap(find.text('This month'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(DateFormat.yMMMM().format(previous)).last);
      await tester.pumpAndSettle();
      final suggestions = find.text('Get AI Suggestions');
      await tester.scrollUntilVisible(suggestions, 180);
      await tester.pumpAndSettle();
      await tester.tap(suggestions.hitTestable());
      await tester.pumpAndSettle();
      expect(find.textContaining('Send ${DateFormat.yMMMM().format(current)} to Gemini?'), findsOneWidget);
      expect(find.text('Review preview', skipOffstage: false), findsOneWidget);
      expect(find.text('Analyzing...', skipOffstage: false), findsNothing);
      previewPrompt = tester.widget<SelectableText>(find.byType(SelectableText)).data;
      expect(requestBody, isNull);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(requestBody, isNull);
      await tester.tap(suggestions.hitTestable());
      await tester.pumpAndSettle();
      expect(tester.widget<SelectableText>(find.byType(SelectableText)).data, previewPrompt);
      await tester.tap(find.text('Send'));
      await tester.runAsync(() => requestReceived.future.timeout(const Duration(seconds: 10)));
      await tester.pumpAndSettle();
    }, () => MockClient((request) async {
      requestBody = request.body;
      requestUri = request.url;
      requestReceived.complete();
      return http.Response(jsonEncode({
        'candidates': [
          {'content': {'parts': [{'text': 'Sample advice'}]}}
        ]
      }), 200);
    }));

    expect(requestBody, isNotNull);
    expect(requestUri?.host, 'generativelanguage.googleapis.com');
    final body = jsonDecode(requestBody!) as Map<String, dynamic>;
    expect(((body['contents'] as List).single['parts'] as List).single['text'], previewPrompt);
    expect(requestBody, contains('INR / Food & Dining: ₹101.23'));
    expect(requestBody, contains('INR / Travel & Commute: ₹25'));
    expect(requestBody, contains('INR / Other: ₹5'));
    expect(requestBody, isNot(contains(privateCategoryId)));
    expect(requestBody, isNot(contains('Private')));
    expect(requestBody, isNot(contains('500')));
    expect(requestBody, isNot(contains('Private refund')));
    expect(requestBody, isNot(contains('savings')));
  });

  testWidgets('changed report requires a new preview before sending', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 2000);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    FlutterSecureStorage.setMockInitialValues({'byok_api_key_gemini': 'sample-key'});
    final now = DateTime.now();
    var entries = [_entry(id: 'first', minorUnits: -1000, date: now, categoryId: foodId)];
    late StateSetter updateReport;
    var requestCount = 0;
    final received = Completer<void>();
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: StatefulBuilder(builder: (context, setState) {
        updateReport = setState;
        return Scaffold(body: ReportsScreen(
          entries: entries,
          categories: [for (final category in catalog.categories) (id: category.uuid,
            name: category.primaryName, primaryLabel: category.primaryLabel,
            reportingLabelOverride: null, isBuiltIn: true)],
          duplicateReviews: const [], transferLinks: const [], monthlyLimit: 1000,
          onRefresh: () {},
        ));
      })));
      await tester.pumpAndSettle();
      final suggestions = find.text('Get AI Suggestions');
      await tester.tap(suggestions.hitTestable());
      await tester.pumpAndSettle();
      expect(find.textContaining('to Gemini?'), findsOneWidget);
      updateReport(() => entries = [
        _entry(id: 'changed', minorUnits: -2000, date: now, categoryId: foodId),
      ]);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();
      expect(requestCount, 0);
      expect(find.text('The report changed. Please review a new preview.'), findsOneWidget);
      await tester.tap(suggestions.hitTestable());
      await tester.pumpAndSettle();
      expect(find.textContaining('to Gemini?'), findsOneWidget);
      await tester.tap(find.text('Send'));
      await tester.runAsync(() => received.future.timeout(const Duration(seconds: 10)));
      await tester.pumpAndSettle();
      expect(requestCount, 1);
    }, () => MockClient((request) async {
      requestCount++;
      expect(request.url.host, 'generativelanguage.googleapis.com');
      received.complete();
      return http.Response(jsonEncode({'candidates': [
        {'content': {'parts': [{'text': 'Sample advice'}]}}
      ]}), 200);
    }));
  });

  testWidgets('advisors retain signed linked refunds without exposing private categories', (tester) async {
    FlutterSecureStorage.setMockInitialValues({'byok_api_key_gemini': 'sample-key'});
    final offline = _RecordingOfflineModel();
    addTearDown(offline.dispose);
    final now = DateTime.now();
    final current = DateTime(now.year, now.month, 10);
    final previous = DateTime(now.year, now.month - 1, 10);
    const privateCategoryId = '2f49ea1c-3f8c-4b5b-bbc2-57d33cc58034';
    String? requestBody;
    final requestReceived = Completer<void>();
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: ReportsScreen(
        categories: [for (final category in catalog.categories) (id: category.uuid,
          name: category.primaryName, primaryLabel: category.primaryLabel,
          reportingLabelOverride: null, isBuiltIn: true)],
        entries: [
          _entry(id: 'purchase', minorUnits: -10000, date: previous,
              categoryId: privateCategoryId, merchant: 'Private purchase'),
          _entry(id: 'refund', minorUnits: 8000, date: current, categoryId: null,
              treatment: LedgerEntryTreatment.refund, merchant: 'Private refund'),
          _entry(id: 'food', minorUnits: -3000, date: current, categoryId: foodId),
        ],
        duplicateReviews: const [], transferLinks: const [],
        refundLinks: const [(refundEntryId: 'refund', expenseEntryId: 'purchase', componentKind: null)],
        monthlyLimit: 1000, onRefresh: () {}, offlineModel: offline,
      ))));
      await tester.pumpAndSettle();
      final tips = find.text('Get offline tips');
      await tester.scrollUntilVisible(tips, 180);
      await tester.ensureVisible(tips);
      await tester.pumpAndSettle();
      await tester.tap(tips);
      await tester.pumpAndSettle();
      final suggestions = find.text('Get AI Suggestions');
      await tester.scrollUntilVisible(suggestions, 180);
      await tester.ensureVisible(suggestions);
      await tester.pumpAndSettle();
      await tester.tap(suggestions);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Send'));
      await tester.runAsync(() => requestReceived.future.timeout(const Duration(seconds: 10)));
      await tester.pumpAndSettle();
    }, () => MockClient((request) async {
      requestBody = request.body;
      requestReceived.complete();
      return http.Response(jsonEncode({'candidates': [
        {'content': {'parts': [{'text': 'Sample advice'}]}}
      ]}), 200);
    }));
    for (final prompt in [offline.prompt, requestBody]) {
      expect(prompt, contains('INR: -₹50'));
      expect(prompt, contains('INR / Other: -₹80'));
      expect(prompt, contains('INR / Food & Dining: ₹30'));
      expect(prompt, isNot(contains(privateCategoryId)));
      expect(prompt, isNot(contains('Private purchase')));
      expect(prompt, isNot(contains('Private refund')));
    }
  });
}

LedgerEntry _entry({
  required String id,
  required int minorUnits,
  required DateTime date,
  required String? categoryId,
  String merchant = 'Sample merchant',
  String currencyCode = 'INR',
  int currencyPrecision = 2,
  LedgerEntryTreatment treatment = LedgerEntryTreatment.expense,
  bool needsReview = false,
  bool possibleDuplicate = false,
}) {
  return LedgerEntry(
    id: id,
    observation: LedgerEntryObservation(
      amount: MinorUnitMoney(
        minorUnits: minorUnits,
        currencyCode: currencyCode,
        currencyPrecision: currencyPrecision,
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

class _RecordingOfflineModel extends OfflineModelService {
  String? prompt;

  @override
  bool get enabled => true;

  @override
  bool get ready => true;

  @override
  Future<String> generate(
    String prompt, {
    Map<String, Object?>? schema,
    int maxTokens = 256,
  }) async {
    this.prompt = prompt;
    return 'Sample offline tips';
  }
}
