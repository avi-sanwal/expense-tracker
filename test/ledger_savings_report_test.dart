import 'package:expense_log_app/models/account_identity.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/reports/ledger_savings_report.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final start = DateTime.utc(2026, 2, 1);
  final end = DateTime.utc(2026, 3, 1);
  final bank = _account('bank', AccountType.bankSavings);
  final investment = _account('investment', AccountType.investment);
  final deposit = _account('deposit', AccountType.fixedDeposit);

  test('counts linked contribution once and subtracts evidenced return principal', () {
    final contribution = _movement('contribution',
      anchor: _entry('out', -1000000, account: bank.id),
      peer: _entry('in', 1000000, account: investment.id),
      from: bank, to: investment, principal: _money(1000000));
    final returned = _movement('return',
      anchor: _entry('return-in', 350000, account: bank.id),
      from: investment, to: bank, principal: _money(300000));
    final internal = _movement('internal',
      anchor: _entry('internal-out', -50000, account: investment.id),
      from: investment, to: deposit, principal: _money(50000));
    final report = LedgerSavingsReport.forPeriod(
      [contribution, returned, internal], startDate: start, endDateExclusive: end);

    expect(report.netMinorUnitsByCurrency, {
      (currencyCode: 'INR', currencyPrecision: 2): BigInt.from(700000),
    });
    expect(report.includedMovements.map((movement) => movement.id),
        ['contribution', 'return']);
    expect(report.reviewMovements, isEmpty);
  });

  test('keeps negative totals and currencies separate', () {
    final usdBank = _account('usd-bank', AccountType.bankCurrent, currency: 'USD');
    final usdInvestment = _account('usd-investment', AccountType.investment, currency: 'USD');
    final report = LedgerSavingsReport.forPeriod([
      _movement('return', anchor: _entry('return', 30000, account: bank.id),
        from: investment, to: bank, principal: _money(30000)),
      _movement('usd', anchor: _entry('usd', -125, account: usdBank.id, currency: 'USD'),
        from: usdBank, to: usdInvestment, principal: _money(125, currency: 'USD')),
    ], startDate: start, endDateExclusive: end);

    expect(report.netMinorUnitsByCurrency, {
      (currencyCode: 'INR', currencyPrecision: 2): BigInt.from(-30000),
      (currencyCode: 'USD', currencyPrecision: 2): BigInt.from(125),
    });
  });

  test('holds unknown account, principal, duplicate and date for review', () {
    final report = LedgerSavingsReport.forPeriod([
      _movement('unknown-account', anchor: _entry('unknown-account', -100),
        from: null, to: investment, principal: _money(100)),
      _movement('unresolved', anchor: _entry('unresolved', -100, account: bank.id),
        from: bank, to: investment, principal: null),
      _movement('duplicate', anchor: _entry('duplicate', -100, account: bank.id,
        possibleDuplicate: true), from: bank, to: investment, principal: _money(100)),
      _movement('undated', anchor: _entry('undated', -100, account: bank.id,
        undated: true), from: bank, to: investment, principal: _money(100)),
    ], startDate: start, endDateExclusive: end);

    expect(report.netMinorUnitsByCurrency, isEmpty);
    expect(report.includedMovements, isEmpty);
    expect({for (final review in report.reviewMovements)
      review.movement.id: review.reason}, {
      'unknown-account': LedgerSavingsReviewReason.unknownAccount,
      'unresolved': LedgerSavingsReviewReason.unresolvedPrincipal,
      'duplicate': LedgerSavingsReviewReason.pendingDuplicate,
      'undated': LedgerSavingsReviewReason.unknownDate,
    });
  });

  test('uses outgoing date for linked legs and projects original instants', () {
    final report = LedgerSavingsReport.forPeriod([
      _movement('at-start',
        anchor: _entry('out-start', -100, account: bank.id, date: start),
        peer: _entry('in-late', 100, account: investment.id, date: end),
        from: bank, to: investment, principal: _money(100)),
      _movement('at-end',
        anchor: _entry('out-end', -200, account: bank.id, date: end),
        peer: _entry('in-early', 200, account: investment.id, date: start),
        from: bank, to: investment, principal: _money(200)),
      _movement('projected', anchor: _entry('instant', -300, account: bank.id,
        date: DateTime.utc(2026, 3, 1, 2), instant: true),
        from: bank, to: investment, principal: _money(300)),
    ], startDate: start, endDateExclusive: end,
      projectInstant: (instant) => instant.toUtc().subtract(const Duration(hours: 5)));

    expect(report.includedMovements.map((movement) => movement.id),
        ['at-start', 'projected']);
    expect(report.netMinorUnitsByCurrency.values.single, BigInt.from(400));
  });

  test('holds conflicting currency and a pending duplicate review', () {
    final report = LedgerSavingsReport.forPeriod([
      _movement('conflict', anchor: _entry('conflict', -100, account: bank.id),
        from: bank, to: investment, principal: _money(100, currency: 'USD')),
      _movement('candidate', anchor: _entry('candidate', -100, account: bank.id),
        from: bank, to: investment, principal: _money(100)),
    ], startDate: start, endDateExclusive: end, duplicateReviews: const [
      (candidateEntryId: 'candidate', originalEntryId: 'original', decision: null),
    ]);

    expect(report.netMinorUnitsByCurrency, isEmpty);
    expect({for (final review in report.reviewMovements)
      review.movement.id: review.reason}, {
      'conflict': LedgerSavingsReviewReason.conflictingEvidence,
      'candidate': LedgerSavingsReviewReason.pendingDuplicate,
    });
  });

  test('requires one-sided treatment confirmation but accepts linked evidence', () {
    final report = LedgerSavingsReport.forPeriod([
      _movement('unclassified',
        anchor: _entry('unclassified', -100, account: bank.id, treatment: null),
        from: bank, to: investment, principal: _money(100)),
      _movement('needs-review',
        anchor: _entry('needs-review', -200, account: bank.id, needsReview: true),
        from: bank, to: investment, principal: _money(200)),
      _movement('confirmed',
        anchor: _entry('confirmed', -300, account: bank.id),
        from: bank, to: investment, principal: _money(300)),
      _movement('linked',
        anchor: _entry('linked-out', -400, account: bank.id,
          treatment: null, needsReview: true),
        peer: _entry('linked-in', 400, account: investment.id,
          treatment: null, needsReview: true),
        from: bank, to: investment, principal: _money(400)),
    ], startDate: start, endDateExclusive: end);

    expect(report.netMinorUnitsByCurrency.values.single, BigInt.from(700));
    expect(report.includedMovements.map((movement) => movement.id),
        ['confirmed', 'linked']);
    expect({for (final review in report.reviewMovements)
      review.movement.id: review.reason}, {
      'unclassified': LedgerSavingsReviewReason.unresolvedTreatment,
      'needs-review': LedgerSavingsReviewReason.unresolvedTreatment,
    });
  });

  test('holds movements sharing a leg instead of counting it twice', () {
    final outgoing = _entry('shared-out', -100, account: bank.id);
    final report = LedgerSavingsReport.forPeriod([
      _movement('first', anchor: outgoing,
        peer: _entry('first-in', 100, account: investment.id),
        from: bank, to: investment, principal: _money(100)),
      _movement('second', anchor: outgoing,
        peer: _entry('second-in', 100, account: investment.id),
        from: bank, to: investment, principal: _money(100)),
    ], startDate: start, endDateExclusive: end);

    expect(report.netMinorUnitsByCurrency, isEmpty);
    expect(report.includedMovements, isEmpty);
    expect(report.reviewMovements.map((review) => (
      review.movement.id, review.reason,
    )), [
      ('first', LedgerSavingsReviewReason.conflictingEvidence),
      ('second', LedgerSavingsReviewReason.conflictingEvidence),
    ]);
  });

  test('sums independent movements exactly beyond signed 64-bit range', () {
    const units = 9223372036854775807;
    final report = LedgerSavingsReport.forPeriod([
      _movement('first-large', anchor: _entry('first-large', -units, account: bank.id),
        from: bank, to: investment, principal: _money(units)),
      _movement('second-large', anchor: _entry('second-large', -units, account: bank.id),
        from: bank, to: investment, principal: _money(units)),
    ], startDate: start, endDateExclusive: end);

    expect(report.netMinorUnitsByCurrency.values.single,
        BigInt.parse('18446744073709551614'));
    expect(report.includedMovements.map((movement) => movement.id),
        ['first-large', 'second-large']);
    expect(report.reviewMovements, isEmpty);
  });
}

Account _account(String id, AccountType type, {String currency = 'INR'}) =>
    Account(id: id, type: type, currency: currency);

MinorUnitMoney _money(int units, {String currency = 'INR'}) =>
    MinorUnitMoney(minorUnits: units, currencyCode: currency, currencyPrecision: 2);

LedgerEntry _entry(String id, int units, {
  String? account,
  String currency = 'INR',
  DateTime? date,
  bool instant = false,
  bool undated = false,
  bool possibleDuplicate = false,
  LedgerEntryTreatment? treatment = LedgerEntryTreatment.transfer,
  bool needsReview = false,
}) => LedgerEntry(
  id: id,
  observation: LedgerEntryObservation(
    amount: _money(units, currency: currency),
    sourceDate: undated ? null : date ?? DateTime.utc(2026, 2, 10),
    sourceDatePrecision: undated ? null : instant
        ? LedgerEntryDatePrecision.instant : LedgerEntryDatePrecision.calendarDate,
    capturedAt: DateTime.utc(2026, 2, 10),
    provenance: const LedgerEntryProvenance(source: LedgerEntrySource.statement),
  ),
  userSelectedAccountId: account,
  userSelectedTreatment: treatment,
  needsReview: needsReview,
  possibleDuplicate: possibleDuplicate,
);

LedgerSavingsMovement _movement(String id, {
  required LedgerEntry anchor,
  LedgerEntry? peer,
  required Account? from,
  required Account? to,
  required MinorUnitMoney? principal,
}) => LedgerSavingsMovement(id: id, anchor: anchor, peer: peer,
    fromAccount: from, toAccount: to, principal: principal);
