import '../../models/ledger_entry.dart';

/// A source-verified identifier in a namespace with known matching semantics.
/// Source intake is responsible for verifying and sanitizing this value.
class ReconciliationReference {
  ReconciliationReference({
    required this.namespace,
    required this.value,
  }) {
    if (namespace.trim().isEmpty || value.trim().isEmpty) {
      throw ArgumentError('Reference namespace and value must not be empty.');
    }
  }

  final String namespace;
  final String value;
}

/// Evidence supplied by source intake, independent of notification receipt time.
class ReconciliationEvidence {
  const ReconciliationEvidence({
    required this.entry,
    required this.sourceDateIsReliable,
    this.transactionReference,
    this.transferReference,
  });

  final LedgerEntry entry;

  /// True only for a verified event date, never merely the time of capture.
  final bool sourceDateIsReliable;
  final ReconciliationReference? transactionReference;
  final ReconciliationReference? transferReference;
}

/// Maps each observation ID to its sole, reciprocally unique candidate ID.
Map<String, String> findDuplicateCandidates(
  List<ReconciliationEvidence> observations,
) => _findCandidates(observations, (item) => item.transactionReference, _isDuplicate);

/// Maps each observation ID to its sole, reciprocally unique transfer leg.
/// Intake must resolve or hold duplicate observations before linking legs.
Map<String, String> findTransferCandidates(
  List<ReconciliationEvidence> observations,
) => _findCandidates(observations, (item) => item.transferReference, _isTransfer);

Map<String, String> _findCandidates(
  List<ReconciliationEvidence> observations,
  ReconciliationReference? Function(ReconciliationEvidence) referenceOf,
  bool Function(ReconciliationEvidence, ReconciliationEvidence) matches,
) {
  final ids = <String>{};
  final buckets = <(String, String), List<ReconciliationEvidence>>{};
  for (final observation in observations) {
    final id = observation.entry.id;
    if (id.trim().isEmpty || !ids.add(id)) {
      throw ArgumentError('Observation IDs must be non-empty and unique.');
    }
    final reference = referenceOf(observation);
    if (reference != null) {
      final key = (reference.namespace, reference.value);
      (buckets[key] ??= []).add(observation);
    }
  }
  final candidates = <String, String>{};
  final ambiguous = <String>{};
  void record(String id, String candidate) {
    if (ambiguous.contains(id)) return;
    if (candidates.containsKey(id)) {
      candidates.remove(id);
      ambiguous.add(id);
    } else {
      candidates[id] = candidate;
    }
  }

  for (final bucket in buckets.values) {
    for (var i = 0; i < bucket.length; i++) {
      for (var j = i + 1; j < bucket.length; j++) {
        final first = bucket[i];
        final second = bucket[j];
        if (matches(first, second)) {
          record(first.entry.id, second.entry.id);
          record(second.entry.id, first.entry.id);
        }
      }
    }
  }
  final result = <String, String>{};
  for (final entry in candidates.entries) {
    if (candidates[entry.value] == entry.key) result[entry.key] = entry.value;
  }
  return result;
}

bool _sameEvidence(
  ReconciliationEvidence first,
  ReconciliationEvidence second,
  ReconciliationReference? firstReference,
  ReconciliationReference? secondReference,
) {
  if (!first.sourceDateIsReliable || !second.sourceDateIsReliable ||
      firstReference == null || secondReference == null ||
      firstReference.namespace != secondReference.namespace ||
      firstReference.value != secondReference.value) {
    return false;
  }
  final a = first.entry.observation;
  final b = second.entry.observation;
  final amountA = a.amount;
  final amountB = b.amount;
  final sourceDateA = a.sourceDate;
  final sourceDateB = b.sourceDate;
  if (amountA == null || amountB == null || sourceDateA == null || sourceDateB == null) {
    return false;
  }
  // Different date precisions need manual review, even on the same day.
  if (amountA.currencyCode != amountB.currencyCode ||
      amountA.currencyPrecision != amountB.currencyPrecision ||
      a.sourceDatePrecision != b.sourceDatePrecision) {
    return false;
  }
  final dateA = a.sourceDatePrecision == LedgerEntryDatePrecision.instant
      ? sourceDateA.toUtc() : sourceDateA;
  final dateB = b.sourceDatePrecision == LedgerEntryDatePrecision.instant
      ? sourceDateB.toUtc() : sourceDateB;
  return dateA.year == dateB.year && dateA.month == dateB.month &&
      dateA.day == dateB.day;
}

bool _isDuplicate(ReconciliationEvidence first, ReconciliationEvidence second) {
  final account = first.entry.userSelectedAccountId;
  final amount = first.entry.observation.amount?.minorUnits;
  return account != null && account.trim().isNotEmpty &&
      account == second.entry.userSelectedAccountId && amount != null && amount != 0 &&
      amount == second.entry.observation.amount?.minorUnits &&
      _sameEvidence(first, second, first.transactionReference, second.transactionReference);
}

bool _isTransfer(ReconciliationEvidence first, ReconciliationEvidence second) {
  final accountA = first.entry.userSelectedAccountId;
  final accountB = second.entry.userSelectedAccountId;
  final amountA = first.entry.observation.amount?.minorUnits;
  final amountB = second.entry.observation.amount?.minorUnits;
  const excluded = {
    LedgerEntryTreatment.expense,
    LedgerEntryTreatment.income,
    LedgerEntryTreatment.refund,
    LedgerEntryTreatment.cashback,
    LedgerEntryTreatment.ignored,
  };
  return accountA != null && accountA.trim().isNotEmpty &&
      accountB != null && accountB.trim().isNotEmpty && accountA != accountB &&
      !excluded.contains(first.entry.userSelectedTreatment) &&
      !excluded.contains(second.entry.userSelectedTreatment) &&
      amountA != null && amountB != null &&
      ((amountA < 0 && amountB > 0) || (amountA > 0 && amountB < 0)) &&
      amountA + amountB == 0 &&
      _sameEvidence(first, second, first.transferReference, second.transferReference);
}
