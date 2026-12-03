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

  test('AlertParser extracts amount and merchant from real HDFC/Amazon alerts', () {
    final hdfc = AlertParser.parseText('Rs. 459.00 has been debited towards HOTEL HIVE on 20 Nov 2026');
    expect(hdfc, isNotNull);
    expect(hdfc!.amount, 459.0);
    expect(hdfc.merchant, 'HOTEL HIVE');
    expect(hdfc.evidence?.exactInrAmount?.minorUnits, 45900);
    expect(hdfc.evidence?.exactInrAmount?.currencyCode, 'INR');
    expect(hdfc.evidence?.direction, AlertMovementDirection.debit);

    final reminder = AlertParser.parseText('Your electricity bill payment is due on 24 Nov 2026. Earn Rs.25');
    expect(reminder, isNull);
  });

  test('alert evidence preserves exact INR amount and clear credit direction', () {
    final alert = AlertParser.parseText(
      'INR 1,234.56 has been credited to the account',
    );

    expect(alert, isNotNull);
    expect(alert!.evidence?.exactInrAmount?.minorUnits, 123456);
    expect(alert.evidence?.direction, AlertMovementDirection.credit);
  });

  test('alert evidence leaves unclear direction unresolved', () {
    final alert = AlertParser.parseText('Rs. 500 paid at Swiggy');

    expect(alert?.evidence?.exactInrAmount?.minorUnits, 50000);
    expect(alert?.evidence?.direction, isNull);
  });

  test('alert evidence does not trust an amount truncated at fractional paise', () {
    final alert = AlertParser.parseText('Rs. 1.234 debited towards HOTEL');

    expect(alert, isNotNull);
    expect(alert!.amount, 1.23);
    expect(alert.evidence?.exactInrAmount, isNull);
    expect(alert.evidence?.direction, AlertMovementDirection.debit);
  });

  test('alert evidence leaves conflicting debit and credit direction unresolved', () {
    final alert = AlertParser.parseText(
      'Rs. 50 has been debited and credited during reversal',
    );

    expect(alert?.evidence?.direction, isNull);
  });

  test('alert evidence leaves future and negated directions unresolved', () {
    final future = AlertParser.parseText('Rs. 50 will be credited to the account');
    final negated = AlertParser.parseText('Rs. 50 was not debited after a decline');

    expect(future?.evidence?.direction, isNull);
    expect(negated?.evidence?.direction, isNull);
  });

  test('alert evidence leaves balance and transaction amounts unresolved', () {
    final alert = AlertParser.parseText(
      'Available balance Rs. 5,000.00; Rs. 500.00 has been debited towards SHOP',
    );

    expect(alert, isNotNull);
    expect(alert!.amount, 5000.0);
    expect(alert.evidence, isNull);
  });

  test('an alert with an empty merchant uses the notification label', () {
    expect(AlertParser.parseText('Rs. 100 paid towards   ,')?.merchant,
        'Notification Entry');
  });
}
