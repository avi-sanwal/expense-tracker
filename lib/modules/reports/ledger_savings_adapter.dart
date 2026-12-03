import '../../core/db/ledger_repository.dart' show TransferLink;
import '../../models/account_identity.dart';
import '../../models/ledger_entry.dart';
import '../../models/ledger_payment_split.dart';
import 'ledger_savings_report.dart';
import 'ledger_spending_report.dart' show ledgerReportingDay;

/// Builds movements from stored transfer links and confirmed one-sided evidence.
List<LedgerSavingsMovement> ledgerSavingsMovements(
  Iterable<LedgerEntry> entries, {
  required Iterable<Account> accounts,
  required Iterable<TransferLink> transferLinks,
  Map<String, LedgerPaymentSplit> paymentSplitsByEntryId = const {},
  Map<String, String> confirmedCounterparties = const {},
  DateTime Function(DateTime instant)? projectInstant,
}) {
  final entriesById = {for (final entry in entries) entry.id: entry};
  final accountsById = {for (final account in accounts) account.id: account};
  final links = transferLinks.toList();
  final linkedIds = {for (final link in links) ...[link.outgoingEntryId, link.incomingEntryId]};
  final oneSided = [
    for (final evidence in confirmedCounterparties.entries)
      if (!linkedIds.contains(evidence.key))
        _oneSidedMovement(evidence.key, evidence.value, entriesById, accountsById, paymentSplitsByEntryId),
  ];
  final reciprocalIds = _possibleReciprocals(oneSided, projectInstant);
  return [
    for (final link in links)
      _movement(link, entriesById, accountsById, paymentSplitsByEntryId),
    for (final movement in oneSided)
      if (reciprocalIds.contains(movement.id))
        LedgerSavingsMovement(id: movement.id, anchor: movement.anchor,
          fromAccount: movement.fromAccount, toAccount: movement.toAccount,
          principal: movement.principal, possibleReciprocal: true)
      else movement,
  ];
}

Set<String> _possibleReciprocals(List<LedgerSavingsMovement> movements,
    DateTime Function(DateTime instant)? projectInstant) {
  final groups = <(String, String, String, int, BigInt, String),
      ({List<({String id, String? reference})> debits,
        List<({String id, String? reference})> credits})>{};
  for (final movement in movements) {
    final entry = movement.anchor;
    final amount = entry.confirmedAmount ?? entry.observation.amount;
    final principal = movement.principal;
    final from = movement.fromAccount;
    final to = movement.toAccount;
    if (amount == null || amount.minorUnits == 0 || principal == null ||
        from == null || to == null || from.id == to.id) continue;
    final day = ledgerReportingDay(entry, projectInstant);
    final provenance = entry.observation.provenance;
    final reference = provenance.sourceReference;
    final trustedReference = provenance.source == LedgerEntrySource.statement &&
        provenance.sourceReferenceKind == LedgerReferenceKind.impsRrn &&
        reference != null && RegExp(r'^[0-9]{12}$').hasMatch(reference)
        ? reference : null;
    final keys = <String>[
      if (day != null) 'day:${day.year}-${day.month}-${day.day}',
      if (trustedReference != null) 'imps:$trustedReference',
    ];
    for (final evidence in keys) {
      final key = (from.id, to.id, amount.currencyCode, amount.currencyPrecision,
          BigInt.from(principal.minorUnits), evidence);
      final group = groups.putIfAbsent(key, () => (
        debits: <({String id, String? reference})>[],
        credits: <({String id, String? reference})>[],
      ));
      (amount.minorUnits < 0 ? group.debits : group.credits)
          .add((id: entry.id, reference: trustedReference));
    }
  }
  final matches = <String>{};
  for (final group in groups.values) {
    final debitRefs = group.debits.map((item) => item.reference).toSet();
    final creditRefs = group.credits.map((item) => item.reference).toSet();
    for (final item in group.debits) {
      if (creditRefs.isNotEmpty &&
          (item.reference == null || creditRefs.contains(null) || creditRefs.contains(item.reference))) {
        matches.add(item.id);
      }
    }
    for (final item in group.credits) {
      if (debitRefs.isNotEmpty &&
          (item.reference == null || debitRefs.contains(null) || debitRefs.contains(item.reference))) {
        matches.add(item.id);
      }
    }
  }
  return matches;
}

LedgerSavingsMovement _oneSidedMovement(
  String entryId,
  String counterpartyId,
  Map<String, LedgerEntry> entries,
  Map<String, Account> accounts,
  Map<String, LedgerPaymentSplit> splits,
) {
  final entry = entries[entryId];
  if (entry == null) throw StateError('Savings evidence references a missing entry.');
  final amount = entry.confirmedAmount ?? entry.observation.amount;
  final observedAccount = accounts[entry.userSelectedAccountId];
  final counterparty = accounts[counterpartyId];
  final outgoing = amount == null || amount.minorUnits <= 0;
  final from = outgoing ? observedAccount : counterparty;
  final to = outgoing ? counterparty : observedAccount;
  final fromSavings = from?.type == AccountType.fixedDeposit || from?.type == AccountType.investment;
  final split = splits[entryId];
  BigInt? principal;
  if (amount != null && amount.minorUnits != 0 && (!fromSavings || split != null)) {
    principal = _legPrincipal(amount, split);
  }
  final money = principal == null || principal <= BigInt.zero ||
          principal > BigInt.from(9223372036854775807) || amount == null
      ? null
      : MinorUnitMoney(minorUnits: principal.toInt(),
          currencyCode: amount.currencyCode, currencyPrecision: amount.currencyPrecision);
  return LedgerSavingsMovement(id: entry.id, anchor: entry,
    fromAccount: from, toAccount: to, principal: money);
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
