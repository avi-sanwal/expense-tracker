import '../../core/db/ledger_repository.dart'
    show DuplicateReview, DuplicateReviewDecision;
import '../../models/account_identity.dart';
import '../../models/ledger_entry.dart';
import 'ledger_spending_report.dart' show LedgerReportCurrency, ledgerReportingDay;

/// A normalized movement between the user's own accounts. When a second leg
/// exists, [anchor] is the outgoing entry and [peer] is the incoming entry.
final class LedgerSavingsMovement {
  const LedgerSavingsMovement({
    required this.id,
    required this.anchor,
    this.peer,
    required this.fromAccount,
    required this.toAccount,
    required this.principal,
    this.possibleReciprocal = false,
  });

  final String id;
  final LedgerEntry anchor;
  final LedgerEntry? peer;
  final Account? fromAccount;
  final Account? toAccount;

  /// The complete evidenced principal as a positive magnitude, or null.
  final MinorUnitMoney? principal;
  final bool possibleReciprocal;
}

enum LedgerSavingsReviewReason {
  conflictingEvidence,
  possibleReciprocal,
  unknownAccount,
  unresolvedTreatment,
  unresolvedPrincipal,
  pendingDuplicate,
  unknownDate,
}

typedef LedgerSavingsReview = ({
  LedgerSavingsMovement movement,
  LedgerSavingsReviewReason reason,
});

final class LedgerSavingsReport {
  LedgerSavingsReport._({
    required this.netMinorUnitsByCurrency,
    required this.includedMovements,
    required this.reviewMovements,
  });

  factory LedgerSavingsReport.forPeriod(
    Iterable<LedgerSavingsMovement> movements, {
    required DateTime startDate,
    required DateTime endDateExclusive,
    Iterable<DuplicateReview> duplicateReviews = const [],
    DateTime Function(DateTime instant)? projectInstant,
  }) {
    final start = _civilDate(startDate);
    final end = _civilDate(endDateExclusive);
    if (!start.isBefore(end)) {
      throw ArgumentError('Report period must span at least one calendar day.');
    }
    final decisions = {
      for (final review in duplicateReviews) review.candidateEntryId: review.decision,
    };
    final candidates = movements.where((movement) {
      return _legs(movement).every((entry) =>
          entry.userSelectedTreatment != LedgerEntryTreatment.ignored &&
          decisions[entry.id] != DuplicateReviewDecision.duplicate);
    }).toList();
    final movementCounts = <String, int>{};
    final legCounts = <String, int>{};
    for (final movement in candidates) {
      movementCounts.update(movement.id, (count) => count + 1, ifAbsent: () => 1);
      for (final entry in _legs(movement)) {
        legCounts.update(entry.id, (count) => count + 1, ifAbsent: () => 1);
      }
    }

    final totals = <LedgerReportCurrency, BigInt>{};
    final included = <LedgerSavingsMovement>[];
    final reviews = <LedgerSavingsReview>[];
    for (final movement in candidates) {
      final from = movement.fromAccount;
      final to = movement.toAccount;
      final fromSavings = _isSavings(from);
      final toSavings = _isSavings(to);
      if (from != null && to != null && fromSavings == toSavings) continue;

      final day = ledgerReportingDay(movement.anchor, projectInstant);
      if (day != null && (day.isBefore(start) || !day.isBefore(end))) continue;

      final principal = movement.principal;
      final legs = _legs(movement);
      final LedgerSavingsReviewReason? reason;
      if (movement.id.trim().isEmpty ||
          movementCounts[movement.id]! > 1 ||
          legs.any((entry) => entry.id.trim().isEmpty || legCounts[entry.id]! > 1)) {
        reason = LedgerSavingsReviewReason.conflictingEvidence;
      } else if (movement.possibleReciprocal) {
        reason = LedgerSavingsReviewReason.possibleReciprocal;
      } else if (legs.any((entry) => decisions[entry.id] == null &&
          (entry.possibleDuplicate || decisions.containsKey(entry.id)))) {
        reason = LedgerSavingsReviewReason.pendingDuplicate;
      } else if (from == null || to == null) {
        reason = LedgerSavingsReviewReason.unknownAccount;
      } else if (movement.peer == null &&
          (movement.anchor.userSelectedTreatment != LedgerEntryTreatment.transfer ||
              movement.anchor.needsReview)) {
        reason = LedgerSavingsReviewReason.unresolvedTreatment;
      } else if (principal == null) {
        reason = LedgerSavingsReviewReason.unresolvedPrincipal;
      } else if (!_supportsPrincipal(movement, from, to, principal)) {
        reason = LedgerSavingsReviewReason.conflictingEvidence;
      } else if (day == null) {
        reason = LedgerSavingsReviewReason.unknownDate;
      } else {
        reason = null;
      }
      if (reason != null) {
        reviews.add((movement: movement, reason: reason));
        continue;
      }

      final amount = principal!;
      final currency = (
        currencyCode: amount.currencyCode,
        currencyPrecision: amount.currencyPrecision,
      );
      final units = BigInt.from(amount.minorUnits);
      final contribution = fromSavings ? -units : units;
      totals.update(
        currency,
        (total) => total + contribution,
        ifAbsent: () => contribution,
      );
      included.add(movement);
    }
    return LedgerSavingsReport._(
      netMinorUnitsByCurrency: Map.unmodifiable(totals),
      includedMovements: List.unmodifiable(included),
      reviewMovements: List.unmodifiable(reviews),
    );
  }

  final Map<LedgerReportCurrency, BigInt> netMinorUnitsByCurrency;
  final List<LedgerSavingsMovement> includedMovements;
  final List<LedgerSavingsReview> reviewMovements;
}

Iterable<LedgerEntry> _legs(LedgerSavingsMovement movement) sync* {
  yield movement.anchor;
  if (movement.peer case final peer?) yield peer;
}

bool _isSavings(Account? account) =>
    account?.type == AccountType.fixedDeposit ||
    account?.type == AccountType.investment;

bool _supportsPrincipal(
  LedgerSavingsMovement movement,
  Account from,
  Account to,
  MinorUnitMoney principal,
) {
  if (from.id.trim().isEmpty || to.id.trim().isEmpty || from.id == to.id ||
      from.currency != principal.currencyCode ||
      to.currency != principal.currencyCode || principal.minorUnits <= 0) {
    return false;
  }
  final anchor = movement.anchor;
  final peer = movement.peer;
  if (peer == null) {
    return _supportsLeg(anchor, from, principal, outgoing: true) ||
        _supportsLeg(anchor, to, principal, outgoing: false);
  }
  return _supportsLeg(anchor, from, principal, outgoing: true) &&
      _supportsLeg(peer, to, principal, outgoing: false);
}

bool _supportsLeg(
  LedgerEntry entry,
  Account endpoint,
  MinorUnitMoney principal, {
  required bool outgoing,
}) {
  final amount = entry.confirmedAmount ?? entry.observation.amount;
  final treatment = entry.userSelectedTreatment;
  return amount != null &&
      (treatment == null || treatment == LedgerEntryTreatment.transfer) &&
      (entry.userSelectedAccountId == null || entry.userSelectedAccountId == endpoint.id) &&
      (outgoing ? amount.minorUnits < 0 : amount.minorUnits > 0) &&
      amount.currencyCode == principal.currencyCode &&
      amount.currencyPrecision == principal.currencyPrecision &&
      BigInt.from(amount.minorUnits).abs() >= BigInt.from(principal.minorUnits);
}

DateTime _civilDate(DateTime date) => DateTime.utc(date.year, date.month, date.day);
