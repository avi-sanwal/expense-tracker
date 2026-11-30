import 'dart:convert';

import 'package:expense_log_app/models/transaction_item.dart';
import 'package:expense_log_app/modules/ai_advisor/offline_model_service.dart';
import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:expense_log_app/ui/screens/reports_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/intl.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => HeuristicCategoriser.loadFromAsset());

  testWidgets('offline tips use the displayed report and its calculated budget gap', (tester) async {
    final offline = _RecordingOfflineModel();
    addTearDown(offline.dispose);
    final now = DateTime.now();
    final current = DateTime(now.year, now.month);
    final previous = DateTime(now.year, now.month - 1);

    TransactionItem transaction(DateTime time, double amount, TransactionType type) =>
        TransactionItem(
          amount: amount,
          type: type,
          merchant: 'Sample merchant',
          source: 'manual',
          timestamp: time,
          autoCategory: 'Groceries',
          finalCategory: 'Groceries',
        );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ReportsScreen(
          transactions: [
            transaction(current, 900, TransactionType.expense),
            transaction(previous, 600, TransactionType.expense),
            transaction(previous, 100, TransactionType.refund),
          ],
          monthlyLimit: 1000,
          onRefresh: () {},
          offlineModel: offline,
        ),
      ),
    ));
    await tester.tap(find.text('This month'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(DateFormat.yMMMM().format(previous)).last);
    await tester.pumpAndSettle();
    final tips = find.text('Get offline tips');
    await tester.scrollUntilVisible(tips, 180);
    await tester.tap(tips);
    await tester.pumpAndSettle();

    expect(offline.prompt, contains('Period: ${DateFormat.yMMMM().format(previous)}'));
    expect(offline.prompt, contains('Net spending after refunds: \u20b9500'));
    expect(offline.prompt, contains('Budget status: \u20b9500 remaining'));
    expect(offline.prompt, isNot(contains('900')));
    expect(find.text('Sample offline tips'), findsOneWidget);
  });

  testWidgets('report shows one month and compares it with the prior month', (tester) async {
    final now = DateTime.now();
    final thisMonth = DateTime(now.year, now.month);
    final lastMonth = DateTime(now.year, now.month - 1);
    final endOfLastMonth = thisMonth.subtract(const Duration(milliseconds: 1));
    final inr = NumberFormat.currency(locale: 'en_IN', symbol: '\u20b9', decimalDigits: 0);
    TransactionItem transaction(
      String merchant,
      double amount,
      DateTime date,
      TransactionType type,
    ) => TransactionItem(
      amount: amount,
      type: type,
      merchant: merchant,
      source: 'manual',
      timestamp: date.toUtc(),
      autoCategory: 'Food',
      finalCategory: 'Food',
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ReportsScreen(
          transactions: [
            transaction('Current expense', 200, thisMonth, TransactionType.expense),
            transaction('Current refund', 30, thisMonth, TransactionType.refund),
            transaction('Current savings', 999, thisMonth, TransactionType.savings),
            transaction('Previous expense', 100, endOfLastMonth, TransactionType.expense),
          ],
          monthlyLimit: 1000,
          onRefresh: () {},
        ),
      ),
    ));

    expect(find.text('This month'), findsOneWidget);
    expect(find.text('${DateFormat.yMMMd().format(thisMonth)} - '
        '${DateFormat.yMMMd().format(DateTime(now.year, now.month + 1, 0))}'), findsOneWidget);
    expect(find.text('${inr.format(70)} more than ${DateFormat.yMMMM().format(lastMonth)}'), findsOneWidget);

    final category = find.text('Food: ${inr.format(170)}');
    await tester.scrollUntilVisible(category, 120);
    await tester.pumpAndSettle();
    await tester.tap(category.hitTestable());
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Current refund'), 120);
    expect(find.text('Current expense'), findsOneWidget);
    expect(find.text('Current savings'), findsNothing);
    expect(find.text('Previous expense'), findsNothing);

    final reportMonth = find.byType(DropdownButtonFormField<DateTime>);
    await tester.scrollUntilVisible(reportMonth, -200);
    await tester.pumpAndSettle();
    await tester.tap(reportMonth.hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.text(DateFormat.yMMMM().format(lastMonth)).last);
    await tester.pumpAndSettle();
    expect(find.text('Food: ${inr.format(170)}'), findsNothing);
    final previousCategory = find.text('Food: ${inr.format(100)}');
    await tester.scrollUntilVisible(previousCategory, 120);
    await tester.pumpAndSettle();
    await tester.tap(previousCategory.hitTestable());
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Previous expense'), 120);
    expect(find.text('Current expense'), findsNothing);
  });

  testWidgets('advisor receives only the current month category totals', (tester) async {
    FlutterSecureStorage.setMockInitialValues({'byok_api_key_gemini': 'sample-key'});
    final now = DateTime.now();
    final currentMonth = DateTime(now.year, now.month, 1);
    final previousMonth = DateTime(now.year, now.month - 1, 1);
    TransactionItem transaction(String category, double amount, DateTime date) => TransactionItem(
          amount: amount,
          type: TransactionType.expense,
          merchant: 'Sample merchant',
          source: 'manual',
          timestamp: date,
          autoCategory: category,
          finalCategory: category,
        );

    String? requestBody;
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ReportsScreen(
            transactions: [
              transaction('Groceries', 100, currentMonth),
              transaction('Transport', 25, currentMonth.toUtc()),
              transaction('Health', 500, previousMonth),
              transaction('Other', 10, currentMonth),
              transaction('Sample private category', 5, currentMonth),
            ],
            monthlyLimit: 1000,
            onRefresh: () {},
          ),
        ),
      ));
      await tester.tap(find.text('This month'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(DateFormat.yMMMM().format(previousMonth)).last);
      await tester.pumpAndSettle();
      final suggestions = find.text('Get AI Suggestions');
      await tester.scrollUntilVisible(suggestions, 180);
      await tester.pumpAndSettle();
      await tester.tap(suggestions.hitTestable());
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
    expect(requestBody, contains('Groceries: \u20b9100'));
    expect(requestBody, contains('Transport: \u20b925'));
    expect(requestBody, contains('Other: \u20b915'));
    expect(requestBody, isNot(contains('Health')));
    expect(requestBody, isNot(contains('Sample private category')));
  });
}

class _RecordingOfflineModel extends OfflineModelService {
  String? prompt;

  @override
  bool get enabled => true;

  @override
  bool get ready => true;

  @override
  Future<String> generate(String prompt, {Map<String, Object?>? schema, int maxTokens = 256}) async {
    this.prompt = prompt;
    return 'Sample offline tips';
  }
}
