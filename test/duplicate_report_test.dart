import 'dart:convert';

import 'package:expense_log_app/models/transaction_item.dart';
import 'package:expense_log_app/ui/screens/reports_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

TransactionItem sampleTransaction(String category, double amount, TransactionType type, {bool duplicate = false}) {
  final item = TransactionItem(
    amount: amount,
    type: type,
    merchant: 'Sample merchant',
    source: 'notification',
    timestamp: DateTime.now(),
    autoCategory: category,
    finalCategory: category,
  );
  return TransactionItem.fromMap({...item.toMap(), 'possible_duplicate': duplicate ? 1 : 0});
}

void main() {
  testWidgets('unresolved candidates are excluded from reports and AI totals', (tester) async {
    FlutterSecureStorage.setMockInitialValues({'byok_api_key_gemini': 'sample-key'});
    String? requestBody;
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ReportsScreen(
            transactions: [
              sampleTransaction('Confirmed', 100, TransactionType.expense),
              sampleTransaction('Candidate', 700, TransactionType.expense, duplicate: true),
              sampleTransaction('Candidate Saving', 777, TransactionType.savings, duplicate: true),
            ],
            monthlyLimit: 1000,
            onRefresh: () {},
          ),
        ),
      ));
      final confirmedCategory = find.text('Confirmed: \u20b9100');
      await tester.scrollUntilVisible(confirmedCategory, 150);
      await tester.pumpAndSettle();
      expect(confirmedCategory.hitTestable(), findsOneWidget);
      expect(find.textContaining('Candidate:'), findsNothing);
      final suggestions = find.text('Get AI Suggestions');
      await tester.scrollUntilVisible(suggestions, 150);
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
    expect(requestBody, contains('Confirmed'));
    expect(requestBody, isNot(contains('Candidate')));
    expect(requestBody, isNot(contains('777')));
    expect(requestBody, isNot(contains('700')));
  });
}
