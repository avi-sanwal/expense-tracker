import 'package:flutter_test/flutter_test.dart';
import 'package:expense_log_app/models/account_identity.dart';

void main() {
  final bank = Account(
    id: 'bank-1',
    type: AccountType.bankSavings,
    currency: 'INR',
    suffix: '0042',
  );
  final debitCard = PaymentInstrument(
    id: 'card-1',
    accountId: bank.id,
    kind: PaymentInstrumentKind.debitCard,
    suffix: '1234',
  );

  test('a unique account suffix selects its account and keeps leading zeros', () {
    final result = resolveAccountSuffix('0042', [bank], []);
    expect(result.status, AccountSuffixMatchStatus.unique);
    expect(result.accountId, bank.id);
    expect(result.matches.single.recordId, bank.id);
  });

  test('a unique debit card suffix selects its linked bank account', () {
    final result = resolveAccountSuffix('1234', [bank], [debitCard]);
    expect(result.status, AccountSuffixMatchStatus.unique);
    expect(result.accountId, bank.id);
    expect(result.matches.single.recordId, debitCard.id);
  });

  test('missing, invalid and unmatched evidence stays unassigned', () {
    expect(resolveAccountSuffix(null, [bank], []).status,
        AccountSuffixMatchStatus.missing);
    for (final input in ['', '42', '10042', 'ref 0042', '00a2']) {
      final result = resolveAccountSuffix(input, [bank], []);
      expect(result.status, AccountSuffixMatchStatus.invalid);
      expect(result.accountId, isNull);
      expect(result.matches, isEmpty);
    }
    final unmatched = resolveAccountSuffix('9999', [bank], []);
    expect(unmatched.status, AccountSuffixMatchStatus.unmatched);
    expect(unmatched.accountId, isNull);
  });

  test('colliding account and card records stay ambiguous even for one account', () {
    final card = PaymentInstrument(
      id: 'card-2',
      accountId: bank.id,
      kind: PaymentInstrumentKind.debitCard,
      suffix: '0042',
    );
    final result = resolveAccountSuffix('0042', [bank], [card]);
    expect(result.status, AccountSuffixMatchStatus.ambiguous);
    expect(result.accountId, isNull);
    expect(result.matches.map((match) => match.recordId), ['bank-1', 'card-2']);
  });

  test('separate cards with the same suffix are ambiguous', () {
    final other = PaymentInstrument(
      id: 'card-2',
      accountId: 'bank-2',
      kind: PaymentInstrumentKind.creditCard,
      suffix: '1234',
    );
    final result = resolveAccountSuffix('1234', [bank], [debitCard, other]);
    expect(result.status, AccountSuffixMatchStatus.ambiguous);
    expect(result.accountId, isNull);
    expect(result.matches.length, 2);
  });

  test('account and instrument reject full numbers and malformed suffixes', () {
    for (final suffix in ['12345', '12', 'abcd', '1234\n']) {
      expect(
        () => Account(id: 'a', type: AccountType.wallet, currency: 'INR', suffix: suffix),
        throwsArgumentError,
      );
      expect(
        () => PaymentInstrument(id: 'i', accountId: 'a', kind: PaymentInstrumentKind.debitCard, suffix: suffix),
        throwsArgumentError,
      );
    }
  });

  test('cash is a wallet with no fabricated suffix or instrument', () {
    final cash = Account(id: 'cash', type: AccountType.wallet, currency: 'INR', alias: 'Cash');
    expect(cash.suffix, isNull);
    expect(resolveAccountSuffix(null, [cash], []).accountId, isNull);
  });
}
