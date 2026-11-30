import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:expense_log_app/models/transaction_item.dart';
import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:expense_log_app/modules/ingestion/alert_parser.dart';

void main() {
  setUpAll(() {
    final jsonStr = File('assets/rules/categorisation_rules.json').readAsStringSync();
    HeuristicCategoriser.loadFromJsonString(jsonStr);
  });

  test('Negative filter drops reminders, reward points, and disclosures', () {
    expect(HeuristicCategoriser.isNonTransactionAlert('Your electricity bill is due on 24 Nov'), true);
    expect(HeuristicCategoriser.isNonTransactionAlert('You have 192 Reward Points worth Rs.48'), true);
    expect(HeuristicCategoriser.isNonTransactionAlert('Monthly Portfolio Disclosure as on 31 Oct'), true);
    expect(HeuristicCategoriser.isNonTransactionAlert('Rs. 459 debited towards HOTEL HIVE'), false);
  });

  test('4-way classifier separates SIPs, wallet reloads, refunds, and expenses', () {
    expect(HeuristicCategoriser.classifyType('Zerodha SIP Mutual Fund'), TransactionType.savings);
    expect(HeuristicCategoriser.classifyType('Protean NPS Contribution'), TransactionType.savings);
    expect(HeuristicCategoriser.classifyType('PPFAS Mutual Fund'), TransactionType.savings);
    expect(HeuristicCategoriser.classifyType('Auto Reload Amazon Pay Balance'), TransactionType.transfer);
    expect(HeuristicCategoriser.classifyType('Amazon Refund Credited Back'), TransactionType.refund);
    expect(HeuristicCategoriser.classifyType('Swiggy Order'), TransactionType.expense);
  });

  test('PII scrubber blocks VPA handles and personal names', () {
    expect(HeuristicCategoriser.scrubForAnalytics('VPA 1234@okaxis (Rahul)'), isNull);
    expect(HeuristicCategoriser.scrubForAnalytics('Swiggy Lunch Order'), 'swiggy');
    expect(HeuristicCategoriser.scrubForAnalytics('Local Snack Stall'), 'custom_merchant');
    expect(HeuristicCategoriser.scrubForAnalytics('Local Chai Tapri'), 'chai');
  });

  test('AlertParser extracts amount and merchant from real HDFC/Amazon alerts', () {
    final hdfc = AlertParser.parseText('Rs. 459.00 has been debited towards HOTEL HIVE on 20 Nov 2026');
    expect(hdfc, isNotNull);
    expect(hdfc!.amount, 459.0);
    expect(hdfc.merchant, 'HOTEL HIVE');

    final reminder = AlertParser.parseText('Your electricity bill payment is due on 24 Nov 2026. Earn Rs.25');
    expect(reminder, isNull);
  });

  test('an alert with an empty merchant uses the notification label', () {
    expect(AlertParser.parseText('Rs. 100 paid towards   ,')?.merchant,
        'Notification Entry');
  });
}
