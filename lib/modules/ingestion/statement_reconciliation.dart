import 'package:sqflite/sqflite.dart';

import '../../core/db/ledger_repository.dart';
import '../../models/ledger_entry.dart';
import '../reconciliation/reconciliation_matcher.dart';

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
