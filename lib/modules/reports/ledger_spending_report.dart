import '../../core/db/ledger_repository.dart'
    show DuplicateReview, DuplicateReviewDecision, TransferLink;
import '../../models/ledger_entry.dart';

typedef LedgerReportCurrency = ({String currencyCode, int currencyPrecision});

typedef LedgerReportedExpense = ({LedgerEntry entry, BigInt minorUnits});

final class LedgerExpenseTotals {
  LedgerExpenseTotals._(List<LedgerReportedExpense> entries)
    : expenses = List.unmodifiable(entries),
      totalMinorUnits = entries.fold(
        BigInt.zero,
        (sum, expense) => sum + expense.minorUnits,
      ),
      categoryTotals = _categoryTotals(entries);

  final List<LedgerReportedExpense> expenses;
  final BigInt totalMinorUnits;

  /// A null category ID represents Uncategorized.
  final Map<String?, BigInt> categoryTotals;

  static Map<String?, BigInt> _categoryTotals(
    List<LedgerReportedExpense> expenses,
  ) {
    final totals = <String?, BigInt>{};
    for (final expense in expenses) {
      totals.update(
        expense.entry.userSelectedCategoryId,
        (total) => total + expense.minorUnits,
        ifAbsent: () => expense.minorUnits,
      );
    }
    return Map.unmodifiable(totals);
  }
}

final class LedgerSpendingReport {
  LedgerSpendingReport._({
    required this.startDate,
    required this.endDateExclusive,
    required this.expensesByCurrency,
    required this.reviewEntries,
    required this.undatedReviewEntries,
  });

  /// Period boundaries use calendar fields. [projectInstant] converts verified
  /// event instants to the report's civil time and defaults to device local time.
  factory LedgerSpendingReport.forPeriod(
    Iterable<LedgerEntry> entries, {
    required DateTime startDate,
    required DateTime endDateExclusive,
    Iterable<DuplicateReview> duplicateReviews = const [],
    Iterable<TransferLink> transferLinks = const [],
    DateTime Function(DateTime instant)? projectInstant,
  }) {
    final start = _civilDate(startDate);
    final end = _civilDate(endDateExclusive);
    if (!start.isBefore(end)) {
      throw ArgumentError('Report period must span at least one calendar day.');
    }
    final duplicateDecisions = {
      for (final review in duplicateReviews) review.candidateEntryId: review.decision,
    };
    final linkedTransferIds = {
      for (final link in transferLinks) ...[link.outgoingEntryId, link.incomingEntryId],
    };
    final groupedExpenses = <LedgerReportCurrency, List<LedgerReportedExpense>>{};
    final reviewEntries = <LedgerEntry>[];
    final undatedReviewEntries = <LedgerEntry>[];
    for (final entry in entries) {
      final treatment = entry.userSelectedTreatment;
      final duplicateDecision = duplicateDecisions[entry.id];
      if (treatment == LedgerEntryTreatment.ignored ||
          duplicateDecision == DuplicateReviewDecision.duplicate) {
        continue;
      }
      final observation = entry.observation;
      final day = ledgerReportingDay(entry, projectInstant);
      if (day == null) {
        undatedReviewEntries.add(entry);
        continue;
      }
      if (day.isBefore(start) || !day.isBefore(end)) continue;

      final pendingDuplicate = duplicateDecision == null &&
          (entry.possibleDuplicate || duplicateDecisions.containsKey(entry.id));
      final linkedTransfer = linkedTransferIds.contains(entry.id);
      final amount = entry.confirmedAmount ?? observation.amount;
      final requiresTransferMatch =
          treatment == null || treatment == LedgerEntryTreatment.transfer;
      final requiresTreatmentReview = requiresTransferMatch && !linkedTransfer;
      final needsOtherReview = entry.needsReview && !requiresTransferMatch;
      final invalidExpenseDirection =
          treatment == LedgerEntryTreatment.expense &&
          amount != null && amount.minorUnits >= 0;
      if (needsOtherReview || pendingDuplicate || requiresTreatmentReview ||
          amount == null || invalidExpenseDirection) {
        reviewEntries.add(entry);
      }
      if (pendingDuplicate || linkedTransfer || amount == null ||
          treatment != LedgerEntryTreatment.expense || invalidExpenseDirection) {
        continue;
      }
      final currency = (
        currencyCode: amount.currencyCode,
        currencyPrecision: amount.currencyPrecision,
      );
      (groupedExpenses[currency] ??= []).add((
        entry: entry,
        minorUnits: -BigInt.from(amount.minorUnits),
      ));
    }

    return LedgerSpendingReport._(
      startDate: start,
      endDateExclusive: end,
      expensesByCurrency: Map.unmodifiable({
        for (final group in groupedExpenses.entries)
          group.key: LedgerExpenseTotals._(group.value),
      }),
      reviewEntries: List.unmodifiable(reviewEntries),
      undatedReviewEntries: List.unmodifiable(undatedReviewEntries),
    );
  }

  final DateTime startDate;
  final DateTime endDateExclusive;
  final Map<LedgerReportCurrency, LedgerExpenseTotals> expensesByCurrency;
  final List<LedgerEntry> reviewEntries;
  final List<LedgerEntry> undatedReviewEntries;
}

DateTime? ledgerReportingDay(
  LedgerEntry entry, [
  DateTime Function(DateTime instant)? instantToLocal,
]) {
  final confirmedDate = entry.confirmedReportDate;
  if (confirmedDate != null) return _civilDate(confirmedDate);

  final observation = entry.observation;
  final sourceDate = observation.sourceDate;
  if (sourceDate == null) return null;
  final projected = observation.sourceDatePrecision ==
          LedgerEntryDatePrecision.instant
      ? (instantToLocal?.call(sourceDate) ?? sourceDate.toLocal())
      : sourceDate;
  return _civilDate(projected);
}

DateTime _civilDate(DateTime date) => DateTime.utc(date.year, date.month, date.day);
