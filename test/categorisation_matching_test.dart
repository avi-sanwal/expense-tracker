import 'dart:io';

import 'package:expense_log_app/models/transaction_item.dart';
import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:expense_log_app/modules/ingestion/alert_parser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUpAll(() {
    final rules = File('assets/rules/categorisation_rules.json').readAsStringSync();
    HeuristicCategoriser.loadFromJsonString(rules);
  });

  test('OTP inside a merchant name does not discard a transaction', () {
    final alert = AlertParser.parseText('Rs. 500 paid at HOTPOT RESTAURANT');

    expect(alert, isNotNull);
    expect(alert!.merchant, 'HOTPOT RESTAURANT');
    expect(HeuristicCategoriser.isNonTransactionAlert('Your OTP is 123456'), isTrue);
  });

  test('ordinary coin laundry is an expense, not a savings investment', () {
    expect(HeuristicCategoriser.classifyType('Coin Laundry'), TransactionType.expense);
    expect(HeuristicCategoriser.classifyType('Zerodha Coin SIP'), TransactionType.savings);
  });

  test('category keywords do not match inside unrelated words', () {
    expect(HeuristicCategoriser.categorize('Vegas Theater', {}).category, 'Other');
    expect(HeuristicCategoriser.scrubForAnalytics('Vegas Theater'), 'custom_merchant');
    expect(HeuristicCategoriser.categorize('Gas Bill', {}).category, 'Utilities & Bills');
  });

  test('learned keywords match whole words, not parts of merchant names', () {
    final learnedRules = {'gas': 'Fuel'};

    expect(HeuristicCategoriser.categorize('Vegas Theater', learnedRules).category, 'Other');
    expect(HeuristicCategoriser.categorize('Gas Station', learnedRules).category, 'Fuel');
  });
}
