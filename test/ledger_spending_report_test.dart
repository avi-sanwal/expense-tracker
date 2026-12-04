import 'package:expense_log_app/core/db/ledger_repository.dart'
    show DuplicateReviewDecision;
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/models/ledger_payment_split.dart';
import 'package:expense_log_app/modules/reports/ledger_spending_report.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final start = DateTime.utc(2026, 2, 1);
  final end = DateTime.utc(2026, 3, 1);

  test('category review keeps expense and linked refund in totals', () {
    final expense = _entry('expense', units: -100, categoryId: 'local-category',
      categoryNeedsReview: true);
    final refund = _entry('refund', units: 30, treatment: LedgerEntryTreatment.refund);
    final report = LedgerSpendingReport.forPeriod([expense, refund],
      startDate: start, endDateExclusive: end,
      refundLinks: const [(refundEntryId: 'refund', expenseEntryId: 'expense', componentKind: null)]);
    expect(report.reviewEntries.map((entry) => entry.id), ['expense']);
    expect(report.expensesByCurrency.values.single.totalMinorUnits, BigInt.from(70));
    expect(report.expensesByCurrency.values.single.categoryTotals,
      {'local-category': BigInt.from(70)});
  });

  test('category review combines with other reasons without repeating entries', () {
    final splitExpense = _entry('split', units: -100, needsReview: true,
      categoryNeedsReview: true);
    final pending = _entry('pending-category', units: -50, possibleDuplicate: true,
      categoryNeedsReview: true);
    final undated = _entry('undated-category', precisionOfDate: null,
      categoryNeedsReview: true);
    final outside = _entry('outside', sourceDate: end, categoryNeedsReview: true);
    final report = LedgerSpendingReport.forPeriod([splitExpense, pending, undated, outside],
      startDate: start, endDateExclusive: end,
      paymentSplitsByEntryId: {splitExpense.id: _split(splitExpense, {
        LedgerPaymentComponentKind.fee: -20,
      })});
    expect(report.reviewEntries.map((entry) => entry.id), ['split', 'pending-category']);
    expect(report.undatedReviewEntries.map((entry) => entry.id), ['undated-category']);
    expect(report.unresolvedPaymentMinorUnitsByEntryId['split'], BigInt.from(-80));
    expect(report.expensesByCurrency.values.single.totalMinorUnits, BigInt.from(20));
  });

  test('category review does not override duplicate or transfer eligibility', () {
    final report = LedgerSpendingReport.forPeriod([
      _entry('original'),
      _entry('duplicate', categoryNeedsReview: true),
      _entry('outgoing', treatment: LedgerEntryTreatment.transfer, categoryNeedsReview: true),
      _entry('incoming', units: 10, treatment: LedgerEntryTreatment.transfer),
    ], startDate: start, endDateExclusive: end,
      duplicateReviews: const [(candidateEntryId: 'duplicate', originalEntryId: 'original',
        decision: DuplicateReviewDecision.duplicate)],
      transferLinks: const [(outgoingEntryId: 'outgoing', incomingEntryId: 'incoming')]);
    expect(report.reviewEntries, isEmpty);
    expect(report.expensesByCurrency.values.single.totalMinorUnits, BigInt.from(10));
  });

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
      _entry('refund', units: 10, treatment: LedgerEntryTreatment.refund),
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
      'refund',
    ]);
  });

  test('reports evidenced debit charges and keeps the exact remainder in review', () {
    const parentCategory = '8fdffa6a-2e06-4ecd-8d8c-1fe52608672a';
    final outgoing = _entry(
      'outgoing',
      units: -1000,
      currency: 'USD',
      precision: 3,
      sourceDate: DateTime.utc(2026, 1, 31),
      confirmedDate: start,
      confirmedAmount: _money(-1200, currency: 'USD', precision: 3),
      treatment: LedgerEntryTreatment.transfer,
      categoryId: parentCategory,
    );
    final incoming = _entry(
      'incoming',
      units: 1000,
      currency: 'USD',
      precision: 3,
      sourceDate: DateTime.utc(2026, 1, 31),
      confirmedDate: start,
      treatment: null,
    );
    final expense = _entry('expense-with-split', units: -100, categoryId: parentCategory);
    final pending = _entry('pending', units: -100);
    final duplicate = _entry('duplicate', units: -100);
    final report = LedgerSpendingReport.forPeriod(
      [outgoing, incoming, expense, pending, duplicate],
      startDate: start,
      endDateExclusive: end,
      transferLinks: const [(outgoingEntryId: 'outgoing', incomingEntryId: 'incoming')],
      duplicateReviews: const [
        (candidateEntryId: 'pending', originalEntryId: 'expense-with-split', decision: null),
        (candidateEntryId: 'duplicate', originalEntryId: 'expense-with-split',
          decision: DuplicateReviewDecision.duplicate),
      ],
      paymentSplitsByEntryId: {
        outgoing.id: _split(outgoing, {
          LedgerPaymentComponentKind.principal: -1000,
          LedgerPaymentComponentKind.interest: -75,
          LedgerPaymentComponentKind.fee: -24,
        }),
        incoming.id: _split(incoming, {
          LedgerPaymentComponentKind.principal: 901,
          LedgerPaymentComponentKind.interest: 75,
          LedgerPaymentComponentKind.fee: 24,
        }),
        for (final entry in [expense, pending, duplicate])
          entry.id: _split(entry, {
            LedgerPaymentComponentKind.principal: -90,
            LedgerPaymentComponentKind.fee: -10,
          }),
      },
    );

    final dollars = report.expensesByCurrency[
      (currencyCode: 'USD', currencyPrecision: 3)
    ]!;
    expect(dollars.totalMinorUnits, BigInt.from(99));
    expect(dollars.categoryTotals, {null: BigInt.from(99)});
    expect(dollars.expenses.map((expense) => (
      expense.entry.id, expense.componentKind, expense.categoryId, expense.minorUnits,
    )), unorderedEquals([
      ('outgoing', LedgerPaymentComponentKind.interest, null, BigInt.from(75)),
      ('outgoing', LedgerPaymentComponentKind.fee, null, BigInt.from(24)),
    ]));
    final rupees = report.expensesByCurrency[
      (currencyCode: 'INR', currencyPrecision: 2)
    ]!;
    expect(rupees.totalMinorUnits, BigInt.from(10));
    expect(rupees.expenses.single.entry.id, expense.id);
    expect(rupees.expenses.single.categoryId, parentCategory);
    expect(rupees.categoryTotals, {parentCategory: BigInt.from(10)});
    expect(report.reviewEntries.map((entry) => entry.id), ['outgoing', 'pending']);
    expect(report.unresolvedPaymentMinorUnitsByEntryId, {
      'outgoing': BigInt.from(-101),
    });
  });

  test('reports separately observed card charges once beside a principal-only settlement', () {
    const cardChargeCategory = '8a66871b-1062-53ba-a378-38d1a06941e2';
    final payment = _entry('payment', units: -5000, treatment: LedgerEntryTreatment.transfer);
    final receipt = _entry('receipt', units: 5000, treatment: LedgerEntryTreatment.transfer);
    final charge = _entry('card-interest', units: -73, categoryId: cardChargeCategory);
    final report = LedgerSpendingReport.forPeriod(
      [payment, receipt, charge],
      startDate: start,
      endDateExclusive: end,
      transferLinks: const [(outgoingEntryId: 'payment', incomingEntryId: 'receipt')],
      paymentSplitsByEntryId: {
        payment.id: _split(payment, {LedgerPaymentComponentKind.principal: -5000}),
      },
    );

    final total = report.expensesByCurrency.values.single;
    expect(total.totalMinorUnits, BigInt.from(73));
    expect(total.categoryTotals, {cardChargeCategory: BigInt.from(73)});
    expect(total.expenses.single.entry.id, charge.id);
    expect(total.expenses.single.categoryId, cardChargeCategory);
    expect(total.expenses.single.componentKind, isNull);
    expect(report.reviewEntries, isEmpty);
    expect(report.unresolvedPaymentMinorUnitsByEntryId, isEmpty);
  });

  test('keeps the exact remainder of an undated payment out of period totals', () {
    final payment = _entry('undated-payment', units: -100, precisionOfDate: null);
    final report = LedgerSpendingReport.forPeriod(
      [payment],
      startDate: start,
      endDateExclusive: end,
      paymentSplitsByEntryId: {
        payment.id: _split(payment, {LedgerPaymentComponentKind.fee: -17}),
      },
    );

    expect(report.expensesByCurrency, isEmpty);
    expect(report.reviewEntries, isEmpty);
    expect(report.undatedReviewEntries, [payment]);
    expect(report.unresolvedPaymentMinorUnitsByEntryId, {
      payment.id: BigInt.from(-83),
    });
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
  bool categoryNeedsReview = false,
  LedgerEntryTreatment? treatment = LedgerEntryTreatment.expense,
  DateTime? sourceDate,
  DateTime? capturedAt,
  DateTime? confirmedDate,
  MinorUnitMoney? confirmedAmount,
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
    categoryNeedsReview: categoryNeedsReview,
    userSelectedTreatment: treatment,
    userSelectedCategoryId: categoryId,
    confirmedReportDate: confirmedDate,
    confirmedAmount: confirmedAmount,
  );
}

MinorUnitMoney _money(int units, {required String currency, required int precision}) =>
    MinorUnitMoney(minorUnits: units, currencyCode: currency, currencyPrecision: precision);

LedgerPaymentSplit _split(
  LedgerEntry entry,
  Map<LedgerPaymentComponentKind, int> components,
) {
  final amount = (entry.confirmedAmount ?? entry.observation.amount)!;
  return LedgerPaymentSplit(
    observedAmount: amount,
    components: [
      for (final component in components.entries)
        LedgerPaymentComponent(
          kind: component.key,
          amount: _money(
            component.value,
            currency: amount.currencyCode,
            precision: amount.currencyPrecision,
          ),
        ),
    ],
  );
}
