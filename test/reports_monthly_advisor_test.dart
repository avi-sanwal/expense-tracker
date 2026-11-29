import 'dart:convert';

import 'package:expense_log_app/models/transaction_item.dart';
import 'package:expense_log_app/ui/screens/reports_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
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
              transaction('CurrentMonth', 100, currentMonth),
              transaction('LocalBoundary', 25, currentMonth.toUtc()),
              transaction('PreviousMonth', 500, previousMonth),
            ],
            monthlyLimit: 1000,
            onRefresh: () {},
          ),
        ),
      ));
      await tester.ensureVisible(find.text('Get AI Suggestions'));
      await tester.tap(find.text('Get AI Suggestions'));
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
    expect(requestBody, contains('CurrentMonth'));
    expect(requestBody, contains('LocalBoundary'));
    expect(requestBody, isNot(contains('PreviousMonth')));
  });
}
