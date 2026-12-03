import '../modules/categories/built_in_category_catalog.dart';
import 'ledger_entry.dart';
import 'ledger_payment_split.dart';
import 'v1_backup.dart';

/// Checks relationships against the current local catalog before restore.
void validateV1BackupForRestore(V1Backup backup, BuiltInCategoryCatalog catalog) {
  final builtIns = {for (final category in catalog.categories) category.uuid: category};
  for (final category in backup.categories) {
    final canonical = builtIns[category.id];
    if (category.isBuiltIn) {
      if (canonical == null) throw const FormatException('Backup built-in category is not in the catalog.');
    } else if (canonical != null) {
      throw const FormatException('Backup private category conflicts with the catalog.');
    }
  }

  final entries = {for (final entry in backup.entries) entry.id: entry};
  final duplicateDecisions = {for (final review in backup.duplicates) review.candidateId: review.decision};
  final activeDuplicates = {
    for (final review in backup.duplicates)
      if (review.decision == 'duplicate') review.candidateId: review.originalId,
  };
  final checked = <String>{};
  for (final candidate in activeDuplicates.keys) {
    final path = <String>{};
    String? current = candidate;
    while (current != null && !checked.contains(current)) {
      if (!path.add(current)) {
        throw const FormatException('Backup duplicate decisions form a cycle.');
      }
      current = activeDuplicates[current];
    }
    checked.addAll(path);
  }
  final transferIds = <String>{
    for (final transfer in backup.transfers) ...[transfer.outgoingId, transfer.incomingId],
  };
  for (final transfer in backup.transfers) {
    final outgoing = entries[transfer.outgoingId]!;
    final incoming = entries[transfer.incomingId]!;
    final debit = outgoing.confirmedAmount ?? outgoing.observation.amount;
    final credit = incoming.confirmedAmount ?? incoming.observation.amount;
    final from = outgoing.userSelectedAccountId;
    final to = incoming.userSelectedAccountId;
    bool transferTreatment(LedgerEntry entry) =>
        entry.userSelectedTreatment == null ||
        entry.userSelectedTreatment == LedgerEntryTreatment.transfer;
    if (from == null || to == null || from == to ||
        debit == null || credit == null || debit.minorUnits >= 0 || credit.minorUnits <= 0 ||
        debit.currencyCode != credit.currencyCode ||
        debit.currencyPrecision != credit.currencyPrecision ||
        !transferTreatment(outgoing) || !transferTreatment(incoming)) {
      throw const FormatException('Backup transfer relationship is incompatible.');
    }
  }
  final totals = <(String, String?), BigInt>{};
  for (final link in backup.refunds) {
    final refund = entries[link.refundId]!;
    final expense = entries[link.expenseId]!;
    final refundAmount = refund.confirmedAmount ?? refund.observation.amount;
    final expenseAmount = expense.confirmedAmount ?? expense.observation.amount;
    bool eligible(LedgerEntry entry) {
      final decision = duplicateDecisions[entry.id];
      final duplicate = duplicateDecisions.containsKey(entry.id)
          ? decision != 'keepBoth'
          : entry.possibleDuplicate;
      return !entry.needsReview && !duplicate &&
          (entry.confirmedReportDate != null || entry.observation.sourceDate != null);
    }
    if (!eligible(refund) || !eligible(expense) ||
        transferIds.contains(refund.id) ||
        (link.componentKind == null && transferIds.contains(expense.id)) ||
        backup.splits.containsKey(refund.id) ||
        refund.userSelectedTreatment != LedgerEntryTreatment.refund ||
        refundAmount == null || expenseAmount == null ||
        refundAmount.minorUnits <= 0 || expenseAmount.minorUnits >= 0 ||
        (expense.userSelectedTreatment != LedgerEntryTreatment.expense &&
            (link.componentKind == null || expense.userSelectedTreatment != LedgerEntryTreatment.transfer)) ||
        refundAmount.currencyCode != expenseAmount.currencyCode ||
        refundAmount.currencyPrecision != expenseAmount.currencyPrecision) {
      throw const FormatException('Backup refund relationship is incompatible.');
    }
    final split = backup.splits[expense.id];
    BigInt? capacity;
    if (link.componentKind == null && split == null) {
      capacity = -BigInt.from(expenseAmount.minorUnits);
    } else if (link.componentKind != null && split != null) {
      final kind = LedgerPaymentComponentKind.values.byName(link.componentKind!);
      for (final component in split.components) {
        if (component.kind == kind && component.isExpense) {
          capacity = -BigInt.from(component.amount.minorUnits);
        }
      }
    }
    if (capacity == null) throw const FormatException('Backup refund target is unavailable.');
    final slot = (expense.id, link.componentKind);
    final allocated = (totals[slot] ?? BigInt.zero) + BigInt.from(refundAmount.minorUnits);
    if (allocated > capacity) throw const FormatException('Backup refunds exceed the expense.');
    totals[slot] = allocated;
  }
}
