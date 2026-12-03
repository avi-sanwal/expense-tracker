import 'package:sqflite/sqflite.dart';

import '../../core/db/ledger_repository.dart';
import '../../models/ledger_entry.dart';
import '../reconciliation/reconciliation_matcher.dart';

/// Returns possible duplicates for review, not confirmed duplicate decisions.
Map<String, Set<String>> findPossibleStatementDuplicates(
  List<LedgerEntry> items,
  List<LedgerEntry> existing,
  String? accountId,
) {
  final result = <String, Set<String>>{};
  final canonical = <
      (int, int, int, int, String, int, int?, String?, LedgerReferenceKind?, String?),
      String>{};
  for (final item in items) {
    if (accountId != null) {
      for (final previous in existing) {
        if (previous.id != item.id && previous.userSelectedAccountId == accountId &&
            _sameAmountAndDay(item, previous) && !_conflictingEvidence(item, previous)) {
          (result[item.id] ??= <String>{}).add(previous.id);
        }
      }
    }
    if (result.containsKey(item.id)) continue;
    final observation = item.observation;
    final amount = observation.amount;
    final day = _sourceDay(item);
    if (amount == null || day == null) continue;
    final instant = observation.sourceDatePrecision == LedgerEntryDatePrecision.instant
        ? observation.sourceDate?.microsecondsSinceEpoch
        : null;
    final key = (
      amount.minorUnits,
      day.year,
      day.month,
      day.day,
      amount.currencyCode,
      amount.currencyPrecision,
      instant,
      observation.merchantLabel,
      observation.provenance.sourceReferenceKind,
      observation.provenance.sourceReference,
    );
    final previousId = canonical[key];
    if (previousId == null) {
      canonical[key] = item.id;
    } else if (previousId != item.id) {
      result[item.id] = {previousId};
    }
  }
  return result;
}

bool _conflictingEvidence(LedgerEntry first, LedgerEntry second) {
  final a = first.observation;
  final b = second.observation;
  final refA = a.provenance.sourceReference;
  final refB = b.provenance.sourceReference;
  final kind = a.provenance.sourceReferenceKind;
  if (kind != null && kind == b.provenance.sourceReferenceKind &&
      refA != null && refB != null && refA != refB) {
    return true;
  }
  return a.provenance.source == LedgerEntrySource.statement &&
      b.provenance.source == LedgerEntrySource.statement &&
      a.sourceDatePrecision == LedgerEntryDatePrecision.instant &&
      b.sourceDatePrecision == LedgerEntryDatePrecision.instant &&
      a.sourceDate != null && b.sourceDate != null &&
      a.sourceDate!.microsecondsSinceEpoch != b.sourceDate!.microsecondsSinceEpoch;
}

bool _sameAmountAndDay(LedgerEntry first, LedgerEntry second) {
  final amount = first.observation.amount;
  final other = second.observation.amount;
  final day = _sourceDay(first);
  final otherDay = _sourceDay(second);
  return amount != null && other != null && day != null && otherDay != null &&
      amount.minorUnits == other.minorUnits && amount.currencyCode == other.currencyCode &&
      amount.currencyPrecision == other.currencyPrecision &&
      day.year == otherDay.year && day.month == otherDay.month && day.day == otherDay.day;
}

DateTime? _sourceDay(LedgerEntry entry) {
  final observation = entry.observation;
  if (observation.sourceCivilDate != null) return observation.sourceCivilDate;
  return observation.sourceDatePrecision == LedgerEntryDatePrecision.calendarDate
      ? observation.sourceDate : null;
}

/// Reconciles newly imported structured IMPS legs inside the import transaction.
Future<void> reconcileStatementTransfers(
  Transaction transaction, {
  required Set<String> importedEntryIds,
}) async {
  if (importedEntryIds.isEmpty) return;
  final repository = LedgerRepository.inTransaction(transaction);
  final ids = importedEntryIds.toList();
  final imported = <LedgerEntry>[];
  for (var start = 0; start < ids.length; start += 500) {
    final end = start + 500 < ids.length ? start + 500 : ids.length;
    imported.addAll(await repository.entries(ids: ids.sublist(start, end).toSet()));
  }
  if (!imported.any((entry) => _evidence(entry) != null)) return;

  final linked = <String>{};
  for (final link in await repository.transferLinks()) {
    linked.add(link.outgoingEntryId);
    linked.add(link.incomingEntryId);
  }
  final held = <String>{};
  for (final review in await repository.duplicateCandidates()) {
    if (review.decision != DuplicateReviewDecision.keepBoth) {
      held.add(review.candidateEntryId);
    }
  }
  held.addAll((await repository.savingsCounterparties()).keys);
  if (!imported.any((entry) => !linked.contains(entry.id) &&
      !held.contains(entry.id) && _evidence(entry) != null)) return;
  final evidence = <ReconciliationEvidence>[];
  for (final entry in await repository.entries()) {
    if (linked.contains(entry.id) || held.contains(entry.id)) continue;
    final item = _evidence(entry);
    if (item != null) evidence.add(item);
  }
  final byId = {for (final item in evidence) item.entry.id: item.entry};
  final matches = findTransferCandidates(evidence);
  for (final entry in byId.values) {
    final partnerId = matches[entry.id];
    if (partnerId == null || entry.observation.amount!.minorUnits >= 0 ||
        (!importedEntryIds.contains(entry.id) && !importedEntryIds.contains(partnerId))) {
      continue;
    }
    await repository.linkTransfer(outgoingEntryId: entry.id, incomingEntryId: partnerId);
  }
}

ReconciliationEvidence? _evidence(LedgerEntry entry) {
  final observation = entry.observation;
  final provenance = observation.provenance;
  final reference = provenance.sourceReference;
  final account = entry.userSelectedAccountId;
  final date = observation.sourceDatePrecision == LedgerEntryDatePrecision.instant
      ? observation.sourceCivilDate : observation.sourceDate;
  if (entry.possibleDuplicate || account == null || account.trim().isEmpty ||
      provenance.source != LedgerEntrySource.statement ||
      provenance.sourceReferenceKind != LedgerReferenceKind.impsRrn ||
      reference == null || observation.amount == null || date == null) {
    return null;
  }
  final normalized = LedgerEntry(
    id: entry.id,
    userSelectedAccountId: account,
    userSelectedTreatment: entry.userSelectedTreatment,
    observation: LedgerEntryObservation(
      amount: observation.amount,
      sourceDate: date,
      sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
      provenance: provenance,
    ),
  );
  return ReconciliationEvidence(
    entry: normalized,
    sourceDateIsReliable: true,
    transferReference: ReconciliationReference(namespace: 'impsRrn', value: reference),
  );
}
