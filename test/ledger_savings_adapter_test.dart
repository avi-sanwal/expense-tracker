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

  test('counts confirmed one-sided contribution but holds an unsplit return', () {
    final movements = ledgerSavingsMovements([
      _entry('contribution', 'bank', -1000, treatment: LedgerEntryTreatment.transfer),
      _entry('credit', 'investment', 150, treatment: LedgerEntryTreatment.transfer),
      _entry('return', 'bank', 500, treatment: LedgerEntryTreatment.transfer),
    ], accounts: accounts, transferLinks: const [],
      confirmedCounterparties: {'contribution': 'investment', 'credit': 'bank', 'return': 'investment'});
    final report = LedgerSavingsReport.forPeriod(movements, startDate: start, endDateExclusive: end);
    expect(report.netMinorUnitsByCurrency.values.single, BigInt.from(1150));
    expect(report.reviewMovements.single.movement.id, 'return');
    expect(report.reviewMovements.single.reason, LedgerSavingsReviewReason.unresolvedPrincipal);
  });

  test('counts only fully evidenced one-sided principal on returns', () {
    final movements = ledgerSavingsMovements([
      _entry('return', 'investment', -1100, treatment: LedgerEntryTreatment.transfer),
      _entry('partial', 'investment', -1100, treatment: LedgerEntryTreatment.transfer),
    ], accounts: accounts, transferLinks: const [],
      confirmedCounterparties: {'return': 'bank', 'partial': 'bank'},
      paymentSplitsByEntryId: {
        'return': _split(-1100, {LedgerPaymentComponentKind.principal: -1000, LedgerPaymentComponentKind.interest: -100}),
        'partial': _split(-1100, {LedgerPaymentComponentKind.principal: -1000}),
      });
    final report = LedgerSavingsReport.forPeriod(movements, startDate: start, endDateExclusive: end);
    expect(report.netMinorUnitsByCurrency.values.single, BigInt.from(-1000));
    expect(report.reviewMovements.single.movement.id, 'partial');
  });

  test('holds invalid currency and avoids counting linked legs twice', () {
    final movements = ledgerSavingsMovements([
      _entry('out', 'bank', -100, treatment: LedgerEntryTreatment.transfer),
      _entry('in', 'investment', 100, treatment: LedgerEntryTreatment.transfer),
      _entry('foreign', 'bank', -100, currency: 'USD', treatment: LedgerEntryTreatment.transfer),
    ], accounts: accounts, transferLinks: const [(outgoingEntryId: 'out', incomingEntryId: 'in')],
      confirmedCounterparties: {'out': 'investment', 'in': 'bank', 'foreign': 'investment'});
    final report = LedgerSavingsReport.forPeriod(movements, startDate: start, endDateExclusive: end);
    expect(report.netMinorUnitsByCurrency.values.single, BigInt.from(100));
    expect(movements, hasLength(2));
    expect(report.reviewMovements.single.movement.id, 'foreign');
    final otherPeriod = LedgerSavingsReport.forPeriod(movements,
      startDate: DateTime.utc(2026, 3, 1), endDateExclusive: DateTime.utc(2026, 4, 1));
    expect(otherPeriod.netMinorUnitsByCurrency, isEmpty);
    expect(otherPeriod.reviewMovements, isEmpty);
  });

  test('holds undated or unreviewed one-sided evidence', () {
    final movements = ledgerSavingsMovements([
      LedgerEntry(id: 'undated', userSelectedAccountId: 'bank',
        userSelectedTreatment: LedgerEntryTreatment.transfer,
        observation: LedgerEntryObservation(amount: _money(-100),
          provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual))),
      LedgerEntry(id: 'unreviewed', userSelectedAccountId: 'bank', needsReview: true,
        userSelectedTreatment: LedgerEntryTreatment.transfer,
        observation: LedgerEntryObservation(amount: _money(-100), sourceDate: DateTime.utc(2026, 2, 10),
          sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
          provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual))),
    ], accounts: accounts, transferLinks: const [],
      confirmedCounterparties: {'undated': 'investment', 'unreviewed': 'investment'});
    final report = LedgerSavingsReport.forPeriod(movements, startDate: start, endDateExclusive: end);
    expect(report.netMinorUnitsByCurrency, isEmpty);
    expect(report.reviewMovements.map((review) => review.reason), [
      LedgerSavingsReviewReason.unknownDate,
      LedgerSavingsReviewReason.unresolvedTreatment,
    ]);
  });

  test('holds reciprocal one-sided observations without merging ambiguous matches', () {
    final movements = ledgerSavingsMovements([
      _entry('debit-one', 'bank', -100, treatment: LedgerEntryTreatment.transfer),
      _entry('debit-two', 'bank', -100, treatment: LedgerEntryTreatment.transfer),
      _entry('credit', 'investment', 100, treatment: LedgerEntryTreatment.transfer),
    ], accounts: accounts, transferLinks: const [], confirmedCounterparties: {
      'debit-one': 'investment', 'debit-two': 'investment', 'credit': 'bank',
    });
    final report = LedgerSavingsReport.forPeriod(movements, startDate: start, endDateExclusive: end);
    expect(report.netMinorUnitsByCurrency, isEmpty);
    expect(report.reviewMovements, hasLength(3));
    expect(report.reviewMovements.every((review) =>
        review.reason == LedgerSavingsReviewReason.possibleReciprocal), isTrue);
    expect(movements.map((movement) => movement.anchor.id), ['debit-one', 'debit-two', 'credit']);
  });

  test('holds a fee-bearing debit and reciprocal credit by evidenced principal', () {
    final movements = ledgerSavingsMovements([
      _entry('debit', 'bank', -1100, treatment: LedgerEntryTreatment.transfer),
      _entry('credit', 'investment', 1000, treatment: LedgerEntryTreatment.transfer),
    ], accounts: accounts, transferLinks: const [], confirmedCounterparties: {
      'debit': 'investment', 'credit': 'bank',
    }, paymentSplitsByEntryId: {
      'debit': _split(-1100, {
        LedgerPaymentComponentKind.principal: -1000,
        LedgerPaymentComponentKind.fee: -100,
      }),
    });
    final report = LedgerSavingsReport.forPeriod(movements, startDate: start, endDateExclusive: end);
    expect(report.netMinorUnitsByCurrency, isEmpty);
    expect(report.reviewMovements, hasLength(2));
    expect(report.reviewMovements.every((review) =>
        review.reason == LedgerSavingsReviewReason.possibleReciprocal), isTrue);
  });

  test('same-side observations remain separate and count normally', () {
    final movements = ledgerSavingsMovements([
      _entry('first', 'bank', -100, treatment: LedgerEntryTreatment.transfer),
      _entry('second', 'bank', -100, treatment: LedgerEntryTreatment.transfer),
    ], accounts: accounts, transferLinks: const [],
      confirmedCounterparties: {'first': 'investment', 'second': 'investment'});
    final report = LedgerSavingsReport.forPeriod(movements, startDate: start, endDateExclusive: end);
    expect(report.netMinorUnitsByCurrency.values.single, BigInt.from(200));
    expect(report.reviewMovements, isEmpty);
  });

  test('a trusted shared reference holds reciprocal observations on different days', () {
    LedgerEntry referenced(String id, String account, int units, int day) => LedgerEntry(
      id: id, userSelectedAccountId: account, userSelectedTreatment: LedgerEntryTreatment.transfer,
      observation: LedgerEntryObservation(amount: _money(units), sourceDate: DateTime.utc(2026, 2, day),
        sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.statement,
          sourceReference: '123456789012', sourceReferenceKind: LedgerReferenceKind.impsRrn)));
    final movements = ledgerSavingsMovements([
      referenced('debit', 'bank', -100, 10), referenced('credit', 'investment', 100, 11),
    ], accounts: accounts, transferLinks: const [], confirmedCounterparties: {'debit': 'investment', 'credit': 'bank'});
    final report = LedgerSavingsReport.forPeriod(movements, startDate: start, endDateExclusive: end);
    expect(report.netMinorUnitsByCurrency, isEmpty);
    expect(report.reviewMovements, hasLength(2));
    expect(report.reviewMovements.every((review) => review.reason == LedgerSavingsReviewReason.possibleReciprocal), isTrue);
  });

  test('different trusted IMPS references distinguish same-day movements', () {
    LedgerEntry referenced(String id, String account, int units, String? reference) => LedgerEntry(
      id: id, userSelectedAccountId: account, userSelectedTreatment: LedgerEntryTreatment.transfer,
      observation: LedgerEntryObservation(amount: _money(units), sourceDate: DateTime.utc(2026, 2, 10),
        sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        provenance: LedgerEntryProvenance(source: LedgerEntrySource.statement,
          sourceReference: reference, sourceReferenceKind: reference == null ? null : LedgerReferenceKind.impsRrn)));
    final distinct = ledgerSavingsMovements([
      referenced('debit', 'bank', -100, '123456789012'),
      referenced('credit', 'investment', 100, '987654321098'),
    ], accounts: accounts, transferLinks: const [],
      confirmedCounterparties: {'debit': 'investment', 'credit': 'bank'});
    expect(distinct.every((movement) => !movement.possibleReciprocal), isTrue);
    final distinctReport = LedgerSavingsReport.forPeriod(distinct, startDate: start, endDateExclusive: end);
    expect(distinctReport.netMinorUnitsByCurrency.values.single, BigInt.from(200));
    expect(distinctReport.reviewMovements, isEmpty);
    final missing = ledgerSavingsMovements([
      referenced('debit', 'bank', -100, '123456789012'),
      referenced('credit', 'investment', 100, null),
    ], accounts: accounts, transferLinks: const [],
      confirmedCounterparties: {'debit': 'investment', 'credit': 'bank'});
    expect(missing.every((movement) => movement.possibleReciprocal), isTrue);
  });

  test('different days without a shared trusted reference do not imply a match', () {
    final debit = _entry('debit', 'bank', -100, treatment: LedgerEntryTreatment.transfer);
    final credit = LedgerEntry(id: 'credit', userSelectedAccountId: 'investment',
      userSelectedTreatment: LedgerEntryTreatment.transfer,
      observation: LedgerEntryObservation(amount: _money(100), sourceDate: DateTime.utc(2026, 2, 11),
        sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.statement)));
    final movements = ledgerSavingsMovements([debit, credit], accounts: accounts, transferLinks: const [],
      confirmedCounterparties: {'debit': 'investment', 'credit': 'bank'});
    expect(movements.every((movement) => !movement.possibleReciprocal), isTrue);
  });

  test('uses the reporting time zone when comparing instant days', () {
    LedgerEntry instant(String id, String account, int units, DateTime timestamp) => LedgerEntry(
      id: id, userSelectedAccountId: account, userSelectedTreatment: LedgerEntryTreatment.transfer,
      observation: LedgerEntryObservation(amount: _money(units), sourceDate: timestamp,
        sourceDatePrecision: LedgerEntryDatePrecision.instant,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.statement)));
    DateTime project(DateTime value) => value.toUtc().add(const Duration(hours: 5, minutes: 30));
    final movements = ledgerSavingsMovements([
      instant('debit', 'bank', -100, DateTime.utc(2026, 2, 9, 23)),
      instant('credit', 'investment', 100, DateTime.utc(2026, 2, 10, 1)),
    ], accounts: accounts, transferLinks: const [], projectInstant: project,
      confirmedCounterparties: {'debit': 'investment', 'credit': 'bank'});
    final report = LedgerSavingsReport.forPeriod(movements,
      startDate: start, endDateExclusive: end, projectInstant: project);
    expect(report.netMinorUnitsByCurrency, isEmpty);
    expect(report.reviewMovements, hasLength(2));
    expect(report.reviewMovements.every((review) => review.reason == LedgerSavingsReviewReason.possibleReciprocal), isTrue);
  });
}

MinorUnitMoney _money(int units, {String currency = 'INR'}) => MinorUnitMoney(
  minorUnits: units, currencyCode: currency, currencyPrecision: 2);
LedgerEntry _entry(String id, String account, int units, {String currency = 'INR', LedgerEntryTreatment? treatment}) => LedgerEntry(
  id: id, userSelectedAccountId: account, userSelectedTreatment: treatment, observation: LedgerEntryObservation(
    amount: _money(units, currency: currency), sourceDate: DateTime.utc(2026, 2, 10),
    sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
    provenance: const LedgerEntryProvenance(source: LedgerEntrySource.statement),
  ));
LedgerPaymentSplit _split(int units, Map<LedgerPaymentComponentKind, int> values) => LedgerPaymentSplit(
  observedAmount: _money(units), components: [
    for (final value in values.entries) LedgerPaymentComponent(kind: value.key, amount: _money(value.value)),
  ]);
