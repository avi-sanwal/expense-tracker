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
    expect(HeuristicCategoriser.categorize('Gas Bill', {}).category, 'Utilities & Bills');
  });

  test('learned keywords match whole words, not parts of merchant names', () {
    final learnedRules = {'gas': 'Fuel'};

    expect(HeuristicCategoriser.categorize('Vegas Theater', learnedRules).category, 'Other');
    expect(HeuristicCategoriser.categorize('Gas Station', learnedRules).category, 'Fuel');
  });

  test('model phrases are reused across descriptions and stay in review', () {
    const rules = {'finch': 'Entertainment', 'blue finch': 'Shopping'};
    final match = HeuristicCategoriser.categorize(
      'UPI / Blue-Finch POS 42',
      {},
      modelGeneratedRules: rules,
    );

    expect(match.category, 'Shopping');
    expect(match.needsReview, isTrue);
    expect(
      HeuristicCategoriser.categorize(
        'BLUE FINCH2',
        {},
        modelGeneratedRules: rules,
      ).category,
      'Other',
    );
  });

  test('user-owned and definitive prebuilt rules take precedence over model phrases', () {
    final user = HeuristicCategoriser.categorize(
      'Blue-Finch',
      {'blue finch': 'Health'},
      modelGeneratedRules: {'blue finch': 'Shopping'},
    );
    final prebuilt = HeuristicCategoriser.categorize(
      'Zomato',
      {},
      modelGeneratedRules: {'zomato': 'Shopping'},
    );
    final prebuiltWithMarketplace = HeuristicCategoriser.categorize(
      'Zomato payment via Flipkart',
      {},
      modelGeneratedRules: {'flipkart': 'Groceries'},
    );

    expect(user.category, 'Health');
    expect(user.needsReview, isFalse);
    expect(prebuilt.category, 'Food & Dining');
    expect(prebuilt.needsReview, isFalse);
    expect(prebuiltWithMarketplace.category, 'Food & Dining');
    expect(prebuiltWithMarketplace.needsReview, isTrue);
  });

  test('a saved model rule refines a generic marketplace match and keeps it in review', () {
    const merchant = 'FLIPKART FRESH ORDER 42';
    final match = HeuristicCategoriser.categorize(
      merchant,
      {},
      modelGeneratedRules: {'flipkart fresh': 'Groceries'},
    );

    expect(match.category, 'Groceries');
    expect(match.needsReview, isTrue);
  });

  test('a generic marketplace keeps its prebuilt category without a matching model rule', () {
    final match = HeuristicCategoriser.categorize(
      'FLIPKART ORDER 42',
      {},
      modelGeneratedRules: {'flipkart fresh': 'Groceries'},
    );

    expect(match.category, 'Shopping');
    expect(match.needsReview, isTrue);
  });

  test('model keywords are bounded literal phrases', () {
    expect(HeuristicCategoriser.normalizeModelKeyword('  Blue  Finch  '), 'blue finch');
    for (final keyword in ['a', 'blue.*', 'blue\nfinch', 'finch5', 'a b c d e f g']) {
      expect(() => HeuristicCategoriser.normalizeModelKeyword(keyword), throwsFormatException);
    }
    expect(HeuristicCategoriser.modelRuleMatches('Blue-finch', 'blue finch'), isTrue);
    expect(HeuristicCategoriser.modelRuleMatches('Párkfinch', 'finch'), isFalse);
  });
}
