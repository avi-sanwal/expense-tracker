import 'package:expense_log_app/core/db/ledger_repository.dart'
    show DuplicateReviewDecision, RefundLink;
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/models/ledger_payment_split.dart';
import 'package:expense_log_app/modules/reports/ledger_spending_report.dart';
import 'package:flutter_test/flutter_test.dart';

const category = '8fdffa6a-2e06-4ecd-8d8c-1fe52608672a';
final january = DateTime.utc(2026, 1, 1);
final february = DateTime.utc(2026, 2, 1);
final march = DateTime.utc(2026, 3, 1);

void main() {
  test('refund reduces its own month and retains the expense category', () {
    final expense = entry('expense', -1000, january, categoryId: category);
    final refund = entry('refund', 300, february, treatment: LedgerEntryTreatment.refund);
    final entries = [expense, refund];
    final links = [link('refund', 'expense')];
    final prior = report(entries, january, february, links);
    final later = report(entries, february, march, links);
    expect(prior.expensesByCurrency.values.single.categoryTotals, {category: BigInt.from(1000)});
    final total = later.expensesByCurrency.values.single;
    expect(total.totalMinorUnits, BigInt.from(-300));
    expect(total.categoryTotals, {category: BigInt.from(-300)});
    expect(total.expenses.single.entry.id, 'refund');
    expect(total.expenses.single.componentKind, isNull);
    expect(later.reviewEntries, isEmpty);
  });

  test('overallocated partial refunds are reviewed independent of input order', () {
    final expense = entry('expense', -1000, january, categoryId: category);
    final one = entry('one', 600, february, treatment: LedgerEntryTreatment.refund);
    final two = entry('two', 500, february, treatment: LedgerEntryTreatment.refund);
    for (final credits in [[one, two], [two, one]]) {
      final result = report([expense, ...credits], february, march,
          [link('one', 'expense'), link('two', 'expense')]);
      expect(result.expensesByCurrency, isEmpty);
      expect(result.reviewEntries.map((item) => item.id), unorderedEquals(['one', 'two']));
    }
  });

  test('valid partial refunds net exactly up to the expense', () {
    final expense = entry('expense', -1000, january, categoryId: category);
    final one = entry('one', 400, february, treatment: LedgerEntryTreatment.refund);
    final two = entry('two', 600, february, treatment: LedgerEntryTreatment.refund);
    final result = report([expense, one, two], february, march,
        [link('one', 'expense'), link('two', 'expense')]);
    expect(result.expensesByCurrency.values.single.categoryTotals, {category: BigInt.from(-1000)});
    expect(result.reviewEntries, isEmpty);
  });

  test('unlinked, incompatible, unreviewed and pending duplicate refunds stay in Review', () {
    final expense = entry('expense', -1000, january, categoryId: category);
    final credits = [
      entry('unlinked', 100, february, treatment: LedgerEntryTreatment.refund),
      entry('currency', 100, february, currency: 'USD', treatment: LedgerEntryTreatment.refund),
      entry('unreviewed', 100, february, needsReview: true, treatment: LedgerEntryTreatment.refund),
      entry('pending', 100, february, treatment: LedgerEntryTreatment.refund),
      entry('duplicate', 100, february, treatment: LedgerEntryTreatment.refund),
    ];
    final result = LedgerSpendingReport.forPeriod([expense, ...credits],
      startDate: february, endDateExclusive: march,
      refundLinks: [for (final item in credits.skip(1)) link(item.id, 'expense')],
      duplicateReviews: const [
        (candidateEntryId: 'pending', originalEntryId: 'unlinked', decision: null),
        (candidateEntryId: 'duplicate', originalEntryId: 'unlinked', decision: DuplicateReviewDecision.duplicate),
      ],
    );
    expect(result.expensesByCurrency, isEmpty);
    expect(result.reviewEntries.map((item) => item.id),
        unorderedEquals(['unlinked', 'currency', 'unreviewed', 'pending']));
  });

  test('named charge refunds keep the expense category but transfer charges are uncategorized', () {
    for (final kind in [LedgerPaymentComponentKind.fee, LedgerPaymentComponentKind.interest]) {
      for (final treatment in [LedgerEntryTreatment.expense, LedgerEntryTreatment.transfer]) {
        final payment = entry('payment', -1000, january, categoryId: category, treatment: treatment);
        final refund = entry('refund', 75, february, treatment: LedgerEntryTreatment.refund);
        final result = LedgerSpendingReport.forPeriod([payment, refund],
          startDate: february, endDateExclusive: march,
          refundLinks: [link('refund', 'payment', kind)],
          paymentSplitsByEntryId: {'payment': LedgerPaymentSplit(
            observedAmount: payment.observation.amount!,
            components: [LedgerPaymentComponent(kind: kind, amount: money(-100))],
          )},
        );
        final credit = result.expensesByCurrency.values.single.expenses.single;
        expect(credit.minorUnits, BigInt.from(-75));
        expect(credit.categoryId, treatment == LedgerEntryTreatment.expense ? category : null);
        expect(credit.componentKind, kind);
      }
    }
  });
}

RefundLink link(String refund, String expense, [LedgerPaymentComponentKind? kind]) =>
    (refundEntryId: refund, expenseEntryId: expense, componentKind: kind);

LedgerSpendingReport report(List<LedgerEntry> entries, DateTime start, DateTime end, List<RefundLink> links) =>
    LedgerSpendingReport.forPeriod(entries, startDate: start, endDateExclusive: end, refundLinks: links);

MinorUnitMoney money(int units, {String currency = 'INR'}) =>
    MinorUnitMoney(minorUnits: units, currencyCode: currency, currencyPrecision: 2);

LedgerEntry entry(String id, int units, DateTime date, {
  String currency = 'INR', String? categoryId, bool needsReview = false,
  LedgerEntryTreatment treatment = LedgerEntryTreatment.expense,
}) => LedgerEntry(
  id: id,
  observation: LedgerEntryObservation(
    amount: money(units, currency: currency), sourceDate: date,
    sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
    provenance: const LedgerEntryProvenance(source: LedgerEntrySource.statement),
  ),
  userSelectedTreatment: treatment, userSelectedCategoryId: categoryId,
  needsReview: needsReview,
);
