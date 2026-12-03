import '../../core/db/ledger_repository.dart' show TransferLink;
import '../../models/account_identity.dart';
import '../../models/ledger_entry.dart';
import '../../models/ledger_payment_split.dart';
import 'ledger_savings_report.dart';

/// Builds one movement for each stored link. One-sided entries are not inferred.
List<LedgerSavingsMovement> ledgerSavingsMovements(
  Iterable<LedgerEntry> entries, {
  required Iterable<Account> accounts,
  required Iterable<TransferLink> transferLinks,
  Map<String, LedgerPaymentSplit> paymentSplitsByEntryId = const {},
}) {
  final entriesById = {for (final entry in entries) entry.id: entry};
  final accountsById = {for (final account in accounts) account.id: account};
  return [
    for (final link in transferLinks)
      _movement(link, entriesById, accountsById, paymentSplitsByEntryId),
  ];
}

LedgerSavingsMovement _movement(
  TransferLink link,
  Map<String, LedgerEntry> entries,
  Map<String, Account> accounts,
  Map<String, LedgerPaymentSplit> splits,
) {
  final outgoing = entries[link.outgoingEntryId];
  final incoming = entries[link.incomingEntryId];
  if (outgoing == null || incoming == null) {
    throw StateError('Transfer link references a missing entry.');
  }
  return LedgerSavingsMovement(
    id: outgoing.id,
    anchor: outgoing,
    peer: incoming,
    fromAccount: accounts[outgoing.userSelectedAccountId],
    toAccount: accounts[incoming.userSelectedAccountId],
    principal: _principal(outgoing, incoming, accounts[outgoing.userSelectedAccountId], splits),
  );
}

MinorUnitMoney? _principal(
  LedgerEntry outgoing,
  LedgerEntry incoming,
  Account? fromAccount,
  Map<String, LedgerPaymentSplit> splits,
) {
  final debit = outgoing.confirmedAmount ?? outgoing.observation.amount;
  final credit = incoming.confirmedAmount ?? incoming.observation.amount;
  if (debit == null || credit == null || debit.minorUnits >= 0 || credit.minorUnits <= 0 ||
      debit.currencyCode != credit.currencyCode || debit.currencyPrecision != credit.currencyPrecision) {
    return null;
  }
  if ((fromAccount?.type == AccountType.fixedDeposit || fromAccount?.type == AccountType.investment) &&
      !splits.containsKey(outgoing.id) && !splits.containsKey(incoming.id)) {
    return null;
  }
  final outgoingPrincipal = _legPrincipal(debit, splits[outgoing.id]);
  final incomingPrincipal = _legPrincipal(credit, splits[incoming.id]);
  if (outgoingPrincipal == null || incomingPrincipal == null || outgoingPrincipal != incomingPrincipal ||
      outgoingPrincipal > BigInt.from(9223372036854775807)) {
    return null;
  }
  return MinorUnitMoney(minorUnits: outgoingPrincipal.toInt(),
    currencyCode: debit.currencyCode, currencyPrecision: debit.currencyPrecision);
}

BigInt? _legPrincipal(MinorUnitMoney amount, LedgerPaymentSplit? split) {
  if (split == null) return BigInt.from(amount.minorUnits).abs();
  final basis = split.observedAmount;
  if (basis.minorUnits != amount.minorUnits || basis.currencyCode != amount.currencyCode ||
      basis.currencyPrecision != amount.currencyPrecision || !split.isFullyKnown) {
    return null;
  }
  final principal = split.components.where((component) => component.kind == LedgerPaymentComponentKind.principal);
  if (principal.length != 1) return null;
  return BigInt.from(principal.single.amount.minorUnits).abs();
}
