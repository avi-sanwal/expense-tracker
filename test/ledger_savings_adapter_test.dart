import 'package:expense_log_app/models/account_identity.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/models/ledger_payment_split.dart';
import 'package:expense_log_app/modules/reports/ledger_savings_adapter.dart';
import 'package:expense_log_app/modules/reports/ledger_savings_report.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final bank = Account(id: 'bank', type: AccountType.bankSavings, currency: 'INR');
  final investment = Account(id: 'investment', type: AccountType.investment, currency: 'INR');
  final wallet = Account(id: 'wallet', type: AccountType.wallet, currency: 'INR');
  final accounts = [bank, investment, wallet];
  final start = DateTime.utc(2026, 2, 1);
  final end = DateTime.utc(2026, 3, 1);

  test('reports linked deposit and holds unsplit investment return for review', () {
    final entries = [
      _entry('deposit-out', 'bank', -1000000), _entry('deposit-in', 'investment', 1000000),
      _entry('return-out', 'investment', -300000), _entry('return-in', 'bank', 300000),
      _entry('wallet-out', 'bank', -500), _entry('wallet-in', 'wallet', 500),
    ];
    final movements = ledgerSavingsMovements(entries, accounts: accounts, transferLinks: const [
      (outgoingEntryId: 'deposit-out', incomingEntryId: 'deposit-in'),
      (outgoingEntryId: 'return-out', incomingEntryId: 'return-in'),
      (outgoingEntryId: 'wallet-out', incomingEntryId: 'wallet-in'),
    ]);
    final report = LedgerSavingsReport.forPeriod(movements, startDate: start, endDateExclusive: end);
    expect(report.netMinorUnitsByCurrency.values.single, BigInt.from(1000000));
    expect(report.includedMovements.map((movement) => movement.anchor.id), ['deposit-out']);
    expect(report.reviewMovements.single.reason, LedgerSavingsReviewReason.unresolvedPrincipal);
    expect(report.reviewMovements.single.movement.anchor.id, 'return-out');
  });

  test('requires evidenced principal for fixed deposit and investment returns', () {
    final deposit = Account(id: 'fd', type: AccountType.fixedDeposit, currency: 'INR');
    final movements = ledgerSavingsMovements([
      _entry('fd-out', 'fd', -1100), _entry('fd-in', 'bank', 1100),
      _entry('inv-out', 'investment', -1100), _entry('inv-in', 'bank', 1100),
      _entry('evidenced-out', 'investment', -1000), _entry('evidenced-in', 'bank', 1000),
    ], accounts: [...accounts, deposit], transferLinks: const [
      (outgoingEntryId: 'fd-out', incomingEntryId: 'fd-in'),
      (outgoingEntryId: 'inv-out', incomingEntryId: 'inv-in'),
      (outgoingEntryId: 'evidenced-out', incomingEntryId: 'evidenced-in'),
    ], paymentSplitsByEntryId: {
      'evidenced-out': _split(-1000, {LedgerPaymentComponentKind.principal: -1000}),
    });
    final report = LedgerSavingsReport.forPeriod(movements, startDate: start, endDateExclusive: end);
    expect(report.netMinorUnitsByCurrency.values.single, BigInt.from(-1000));
    expect(report.reviewMovements.map((item) => item.reason), [
      LedgerSavingsReviewReason.unresolvedPrincipal,
      LedgerSavingsReviewReason.unresolvedPrincipal,
    ]);
  });

  test('keeps wrong signs, currency and incomplete breakdown unresolved', () {
    final entries = [
      _entry('sign-out', 'bank', -100), _entry('sign-in', 'investment', -100),
      _entry('fx-out', 'bank', -100), _entry('fx-in', 'investment', 100, currency: 'USD'),
      _entry('split-out', 'bank', -100), _entry('split-in', 'investment', 100),
    ];
    final movements = ledgerSavingsMovements(entries, accounts: accounts, transferLinks: const [
      (outgoingEntryId: 'sign-out', incomingEntryId: 'sign-in'),
      (outgoingEntryId: 'fx-out', incomingEntryId: 'fx-in'),
      (outgoingEntryId: 'split-out', incomingEntryId: 'split-in'),
    ], paymentSplitsByEntryId: {
      'split-out': _split(-100, {LedgerPaymentComponentKind.principal: -80}),
    });
    expect(movements.every((movement) => movement.principal == null), isTrue);
    final report = LedgerSavingsReport.forPeriod(movements, startDate: start, endDateExclusive: end);
    expect(report.netMinorUnitsByCurrency, isEmpty);
    expect(report.reviewMovements, hasLength(3));
  });

  test('uses complete split principal only when opposite leg supports it', () {
    final movements = ledgerSavingsMovements([
      _entry('out', 'bank', -350), _entry('in', 'investment', 300),
    ], accounts: accounts, transferLinks: const [(outgoingEntryId: 'out', incomingEntryId: 'in')],
      paymentSplitsByEntryId: {'out': _split(-350, {
        LedgerPaymentComponentKind.principal: -300, LedgerPaymentComponentKind.fee: -50,
      })});
    expect(movements.single.principal!.minorUnits, 300);
  });

  test('does not guess principal when complete legs disagree', () {
    final movements = ledgerSavingsMovements([
      _entry('out', 'bank', -350), _entry('in', 'investment', 301),
    ], accounts: accounts, transferLinks: const [(outgoingEntryId: 'out', incomingEntryId: 'in')],
      paymentSplitsByEntryId: {'out': _split(-350, {
        LedgerPaymentComponentKind.principal: -300, LedgerPaymentComponentKind.fee: -50,
      })});
    expect(movements.single.principal, isNull);
  });

  test('does not overflow on signed int64 minimum', () {
    final movements = ledgerSavingsMovements([
      _entry('out', 'bank', -9223372036854775807 - 1),
      _entry('in', 'investment', 9223372036854775807),
    ], accounts: accounts, transferLinks: const [(outgoingEntryId: 'out', incomingEntryId: 'in')]);
    expect(movements.single.principal, isNull);
  });
}

MinorUnitMoney _money(int units, {String currency = 'INR'}) => MinorUnitMoney(
  minorUnits: units, currencyCode: currency, currencyPrecision: 2);
LedgerEntry _entry(String id, String account, int units, {String currency = 'INR'}) => LedgerEntry(
  id: id, userSelectedAccountId: account, observation: LedgerEntryObservation(
    amount: _money(units, currency: currency), sourceDate: DateTime.utc(2026, 2, 10),
    sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
    provenance: const LedgerEntryProvenance(source: LedgerEntrySource.statement),
  ));
LedgerPaymentSplit _split(int units, Map<LedgerPaymentComponentKind, int> values) => LedgerPaymentSplit(
  observedAmount: _money(units), components: [
    for (final value in values.entries) LedgerPaymentComponent(kind: value.key, amount: _money(value.value)),
  ]);
