import 'package:expense_log_app/core/db/ledger_repository.dart'
    show DuplicateReviewDecision;
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/reports/ledger_spending_report.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final start = DateTime.utc(2026, 2, 1);
  final end = DateTime.utc(2026, 3, 1);

  test('sums exact expenses by currency, precision and category UUID', () {
    const categoryId = '8fdffa6a-2e06-4ecd-8d8c-1fe52608672a';
    final report = LedgerSpendingReport.forPeriod([
      _entry('large', units: -9223372036854775807 - 1, categoryId: categoryId),
      _entry('uncategorized', units: -17, needsReview: true),
      _entry('dollars', currency: 'USD', units: -121),
      _entry('higher-precision', precision: 3, units: -23),
    ], startDate: start, endDateExclusive: end);

    final rupees = report.expensesByCurrency[
      (currencyCode: 'INR', currencyPrecision: 2)
    ]!;
    expect(rupees.totalMinorUnits, BigInt.parse('9223372036854775825'));
    expect(rupees.categoryTotals, {
      categoryId: BigInt.parse('9223372036854775808'),
      null: BigInt.from(17),
    });
    expect(rupees.expenses.map((expense) => expense.entry.id),
        ['large', 'uncategorized']);
    expect(report.expensesByCurrency[
      (currencyCode: 'USD', currencyPrecision: 2)
    ]!.totalMinorUnits, BigInt.from(121));
    expect(report.expensesByCurrency[
      (currencyCode: 'INR', currencyPrecision: 3)
    ]!.totalMinorUnits, BigInt.from(23));
    expect(report.reviewEntries.map((entry) => entry.id), ['uncategorized']);
  });

  test('keeps pending candidates and ambiguous observations out of totals', () {
    final report = LedgerSpendingReport.forPeriod([
      _entry('original'),
      _entry('pending'),
      _entry('duplicate'),
      _entry('standalone-duplicate-flag', possibleDuplicate: true),
      _entry('keep', possibleDuplicate: true),
      _entry('ambiguous', treatment: null),
      _entry('missing-amount', units: null),
      _entry('credit-as-expense', units: 9),
      _entry('transfer', treatment: LedgerEntryTreatment.transfer),
      _entry('linked-outgoing', treatment: LedgerEntryTreatment.transfer),
      _entry('linked-incoming', treatment: null, units: 10),
      _entry('ignored', treatment: LedgerEntryTreatment.ignored),
      _entry('income', treatment: LedgerEntryTreatment.income),
      _entry('refund', treatment: LedgerEntryTreatment.refund),
      _entry('cashback', treatment: LedgerEntryTreatment.cashback),
    ],
      startDate: start,
      endDateExclusive: end,
      duplicateReviews: const [
        (candidateEntryId: 'pending', originalEntryId: 'original', decision: null),
        (candidateEntryId: 'duplicate', originalEntryId: 'original',
          decision: DuplicateReviewDecision.duplicate),
        (candidateEntryId: 'keep', originalEntryId: 'original',
          decision: DuplicateReviewDecision.keepBoth),
      ],
      transferLinks: const [
        (outgoingEntryId: 'linked-outgoing', incomingEntryId: 'linked-incoming'),
      ],
    );

    final total = report.expensesByCurrency.values.single;
    expect(total.totalMinorUnits, BigInt.from(20));
    expect(total.expenses.map((expense) => expense.entry.id), ['original', 'keep']);
    expect(report.reviewEntries.map((entry) => entry.id), [
      'pending',
      'standalone-duplicate-flag',
      'ambiguous',
      'missing-amount',
      'credit-as-expense',
      'transfer',
    ]);
  });

  test('uses civil dates and projected instants, never capture time', () {
    final report = LedgerSpendingReport.forPeriod([
      _entry('civil-start', sourceDate: DateTime.utc(2026, 2, 1, 23, 59)),
      _entry('civil-end', sourceDate: end),
      _entry('last-day-instant',
        sourceDate: DateTime.utc(2026, 3, 1, 2),
        precisionOfDate: LedgerEntryDatePrecision.instant),
      _entry('prior-month-instant',
        sourceDate: DateTime.utc(2026, 2, 1, 2),
        precisionOfDate: LedgerEntryDatePrecision.instant),
      _entry('receipt-only', precisionOfDate: null, capturedAt: start),
    ],
      startDate: start,
      endDateExclusive: end,
      projectInstant: (instant) => instant.toUtc().subtract(const Duration(hours: 5)),
    );

    expect(report.expensesByCurrency.values.single.expenses.map(
      (expense) => expense.entry.id,
    ), ['civil-start', 'last-day-instant']);
    expect(report.reviewEntries, isEmpty);
    expect(report.undatedReviewEntries.map((entry) => entry.id), ['receipt-only']);
  });

  test('requires a positive-length calendar period', () {
    expect(() => LedgerSpendingReport.forPeriod(const [],
      startDate: start,
      endDateExclusive: DateTime.utc(2026, 2, 1, 12),
    ), throwsArgumentError);
  });
}

LedgerEntry _entry(
  String id, {
  int? units = -10,
  String currency = 'INR',
  int precision = 2,
  String? categoryId,
  bool possibleDuplicate = false,
  bool needsReview = false,
  LedgerEntryTreatment? treatment = LedgerEntryTreatment.expense,
  DateTime? sourceDate,
  DateTime? capturedAt,
  LedgerEntryDatePrecision? precisionOfDate = LedgerEntryDatePrecision.calendarDate,
}) {
  return LedgerEntry(
    id: id,
    observation: LedgerEntryObservation(
      amount: units == null ? null : MinorUnitMoney(
        minorUnits: units,
        currencyCode: currency,
        currencyPrecision: precision,
      ),
      sourceDate: precisionOfDate == null ? null : sourceDate ?? DateTime.utc(2026, 2, 10),
      sourceDatePrecision: precisionOfDate,
      capturedAt: capturedAt,
      provenance: const LedgerEntryProvenance(source: LedgerEntrySource.statement),
    ),
    possibleDuplicate: possibleDuplicate,
    needsReview: needsReview,
    userSelectedTreatment: treatment,
    userSelectedCategoryId: categoryId,
  );
}
