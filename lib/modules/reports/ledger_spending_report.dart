import '../../core/db/ledger_repository.dart'
    show DuplicateReview, DuplicateReviewDecision, RefundLink, TransferLink;
import '../../models/ledger_entry.dart';
import '../../models/ledger_payment_split.dart';

typedef LedgerReportCurrency = ({String currencyCode, int currencyPrecision});

typedef LedgerReportedExpense = ({
  LedgerEntry entry,
  BigInt minorUnits,
  String? categoryId,
  LedgerPaymentComponentKind? componentKind,
});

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
        expense.categoryId,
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
    required this.unresolvedPaymentMinorUnitsByEntryId,
  });

  /// Period boundaries use calendar fields. [projectInstant] converts verified
  /// event instants to the report's civil time and defaults to device local time.
  factory LedgerSpendingReport.forPeriod(
    Iterable<LedgerEntry> entries, {
    required DateTime startDate,
    required DateTime endDateExclusive,
    Iterable<DuplicateReview> duplicateReviews = const [],
    Iterable<TransferLink> transferLinks = const [],
    Iterable<RefundLink> refundLinks = const [],
    Map<String, LedgerPaymentSplit> paymentSplitsByEntryId = const {},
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
    final ledgerEntries = entries.toList();
    final refundAdjustments = _refundAdjustments(
      ledgerEntries, refundLinks, duplicateDecisions, linkedTransferIds,
      paymentSplitsByEntryId,
    );
    final groupedExpenses = <LedgerReportCurrency, List<LedgerReportedExpense>>{};
    final reviewEntries = <LedgerEntry>[];
    final undatedReviewEntries = <LedgerEntry>[];
    final unresolvedPaymentMinorUnitsByEntryId = <String, BigInt>{};
    final reportedRefunds = <String>{};
    for (final entry in ledgerEntries) {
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
      } else if (day.isBefore(start) || !day.isBefore(end)) {
        continue;
      }

      final pendingDuplicate = duplicateDecision == null &&
          (entry.possibleDuplicate || duplicateDecisions.containsKey(entry.id));
      final linkedTransfer = linkedTransferIds.contains(entry.id);
      final amount = entry.confirmedAmount ?? observation.amount;
      if (treatment == LedgerEntryTreatment.refund) {
        if (day == null) continue;
        final adjustment = refundAdjustments[entry.id];
        if (adjustment == null || amount == null) {
          reviewEntries.add(entry);
        } else {
          final currency = (
            currencyCode: amount.currencyCode,
            currencyPrecision: amount.currencyPrecision,
          );
          if (reportedRefunds.add(entry.id)) {
            (groupedExpenses[currency] ??= []).add(adjustment);
          }
        }
        continue;
      }
      final requiresTransferMatch =
          treatment == null || treatment == LedgerEntryTreatment.transfer;
      final requiresTreatmentReview = requiresTransferMatch && !linkedTransfer;
      final needsOtherReview = entry.needsReview && !requiresTransferMatch;
      final invalidExpenseDirection =
          treatment == LedgerEntryTreatment.expense &&
          amount != null && amount.minorUnits >= 0;
      final requiresCategoryReview = treatment == LedgerEntryTreatment.expense &&
          entry.categoryNeedsReview;
      final requiresReview = needsOtherReview || requiresCategoryReview || pendingDuplicate ||
          requiresTreatmentReview || amount == null || invalidExpenseDirection;
      final split = paymentSplitsByEntryId[entry.id];
      if (split != null && !pendingDuplicate) {
        if (amount == null || !_samePaymentBasis(split, amount)) {
          if (day != null) reviewEntries.add(entry);
          continue;
        }
        if (!requiresTransferMatch && treatment != LedgerEntryTreatment.expense) {
          if (day != null && requiresReview) reviewEntries.add(entry);
          continue;
        }
        final remainder = split.unresolvedAmountMinorUnits;
        if (remainder != BigInt.zero) {
          unresolvedPaymentMinorUnitsByEntryId[entry.id] = remainder;
        }
        if (day == null) continue;
        if (requiresReview || remainder != BigInt.zero) reviewEntries.add(entry);
        final currency = (
          currencyCode: amount.currencyCode,
          currencyPrecision: amount.currencyPrecision,
        );
        for (final component in split.components) {
          if (!component.isExpense) continue;
          (groupedExpenses[currency] ??= []).add((
            entry: entry,
            minorUnits: -BigInt.from(component.amount.minorUnits),
            categoryId: treatment == LedgerEntryTreatment.expense
                ? entry.effectiveCategoryId
                : null,
            componentKind: component.kind,
          ));
        }
        continue;
      }
      if (day == null) continue;
      if (requiresReview) reviewEntries.add(entry);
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
        categoryId: entry.effectiveCategoryId,
        componentKind: null,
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
      unresolvedPaymentMinorUnitsByEntryId: Map.unmodifiable(
        unresolvedPaymentMinorUnitsByEntryId,
      ),
    );
  }

  final DateTime startDate;
  final DateTime endDateExclusive;
  final Map<LedgerReportCurrency, LedgerExpenseTotals> expensesByCurrency;
  final List<LedgerEntry> reviewEntries;
  final List<LedgerEntry> undatedReviewEntries;
  final Map<String, BigInt> unresolvedPaymentMinorUnitsByEntryId;
}

Map<String, LedgerReportedExpense> _refundAdjustments(
  List<LedgerEntry> entries,
  Iterable<RefundLink> links,
  Map<String, DuplicateReviewDecision?> duplicateDecisions,
  Set<String> linkedTransferIds,
  Map<String, LedgerPaymentSplit> splits,
) {
  final linksByRefund = <String, Set<RefundLink>>{};
  for (final link in links) {
    (linksByRefund[link.refundEntryId] ??= {}).add(link);
  }
  if (linksByRefund.isEmpty) return {};

  final eligibleEntries = {
    for (final entry in entries)
      if (_eligibleRefundEndpoint(entry, duplicateDecisions)) entry.id: entry,
  };
  final byTarget = <(String, LedgerPaymentComponentKind?), ({
    BigInt capacity,
    List<LedgerReportedExpense> refunds,
  })>{};
  for (final refundLinks in linksByRefund.values) {
    if (refundLinks.length != 1) continue;
    final link = refundLinks.single;
    final refund = eligibleEntries[link.refundEntryId];
    final expense = eligibleEntries[link.expenseEntryId];
    if (refund == null || expense == null ||
        refund.userSelectedTreatment != LedgerEntryTreatment.refund ||
        linkedTransferIds.contains(refund.id) || splits.containsKey(refund.id)) {
      continue;
    }
    final refundAmount = refund.confirmedAmount ?? refund.observation.amount;
    final expenseAmount = expense.confirmedAmount ?? expense.observation.amount;
    if (refundAmount == null || expenseAmount == null ||
        refundAmount.minorUnits <= 0 || expenseAmount.minorUnits >= 0 ||
        refundAmount.currencyCode != expenseAmount.currencyCode ||
        refundAmount.currencyPrecision != expenseAmount.currencyPrecision) {
      continue;
    }
    final capacity = _refundTargetCapacity(
      expense, expenseAmount, link.componentKind, splits[expense.id],
      linkedTransferIds.contains(expense.id),
    );
    if (capacity == null) continue;
    final target = (expense.id, link.componentKind);
    final group = byTarget[target] ??= (capacity: capacity, refunds: []);
    group.refunds.add((
      entry: refund,
      minorUnits: -BigInt.from(refundAmount.minorUnits),
      categoryId: expense.userSelectedTreatment == LedgerEntryTreatment.expense
          ? expense.effectiveCategoryId
          : null,
      componentKind: link.componentKind,
    ));
  }

  final adjustments = <String, LedgerReportedExpense>{};
  for (final group in byTarget.values) {
    final total = group.refunds.fold(
      BigInt.zero, (sum, refund) => sum - refund.minorUnits,
    );
    if (total > group.capacity) continue;
    for (final refund in group.refunds) {
      adjustments[refund.entry.id] = refund;
    }
  }
  return adjustments;
}

bool _eligibleRefundEndpoint(
  LedgerEntry entry,
  Map<String, DuplicateReviewDecision?> duplicateDecisions,
) {
  final decision = duplicateDecisions[entry.id];
  final eligibleDuplicate = decision == DuplicateReviewDecision.keepBoth ||
      (!duplicateDecisions.containsKey(entry.id) && !entry.possibleDuplicate);
  return eligibleDuplicate && !entry.needsReview &&
      (entry.confirmedReportDate != null || entry.observation.sourceDate != null);
}

BigInt? _refundTargetCapacity(
  LedgerEntry expense,
  MinorUnitMoney amount,
  LedgerPaymentComponentKind? kind,
  LedgerPaymentSplit? split,
  bool linkedTransfer,
) {
  final treatment = expense.userSelectedTreatment;
  if (kind == null) {
    return treatment == LedgerEntryTreatment.expense &&
            !linkedTransfer && split == null
        ? -BigInt.from(amount.minorUnits)
        : null;
  }
  if ((treatment != LedgerEntryTreatment.expense &&
          treatment != LedgerEntryTreatment.transfer) ||
      split == null || !_samePaymentBasis(split, amount)) {
    return null;
  }
  for (final component in split.components) {
    if (component.kind == kind && component.isExpense) {
      return -BigInt.from(component.amount.minorUnits);
    }
  }
  return null;
}

bool _samePaymentBasis(LedgerPaymentSplit split, MinorUnitMoney amount) {
  final basis = split.observedAmount;
  return basis.minorUnits == amount.minorUnits &&
      basis.currencyCode == amount.currencyCode &&
      basis.currencyPrecision == amount.currencyPrecision;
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
