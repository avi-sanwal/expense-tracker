import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/db/ledger_repository.dart' show DuplicateReview, TransferLink;
import '../../models/account_identity.dart';
import '../../models/ledger_entry.dart';
import '../../models/ledger_payment_split.dart';
import '../../modules/reports/ledger_savings_adapter.dart';
import '../../modules/reports/ledger_savings_report.dart';
import '../../modules/reports/ledger_spending_report.dart' show ledgerReportingDay;
import '../format_ledger_money.dart';

/// Displays one month of evidenced savings movements without loading data.
class SavingsReportView extends StatelessWidget {
  const SavingsReportView({
    super.key,
    required this.month,
    required this.entries,
    required this.accounts,
    required this.transferLinks,
    this.duplicateReviews = const [],
    this.paymentSplitsByEntryId = const {},
    this.confirmedCounterparties = const {},
    this.additionalMovements = const [],
  });

  final DateTime month;
  final List<LedgerEntry> entries;
  final List<Account> accounts;
  final List<TransferLink> transferLinks;
  final List<DuplicateReview> duplicateReviews;
  final Map<String, LedgerPaymentSplit> paymentSplitsByEntryId;
  final Map<String, String> confirmedCounterparties;
  final List<LedgerSavingsMovement> additionalMovements;

  @override
  Widget build(BuildContext context) {
    final report = LedgerSavingsReport.forPeriod(
      [
        ...ledgerSavingsMovements(entries, accounts: accounts, transferLinks: transferLinks,
          paymentSplitsByEntryId: paymentSplitsByEntryId,
          confirmedCounterparties: confirmedCounterparties),
        ...additionalMovements,
      ],
      startDate: DateTime(month.year, month.month),
      endDateExclusive: DateTime(month.year, month.month + 1),
      duplicateReviews: duplicateReviews,
    );
    final totals = report.netMinorUnitsByCurrency.entries.toList()
      ..sort((a, b) {
        final code = a.key.currencyCode.compareTo(b.key.currencyCode);
        return code != 0 ? code : a.key.currencyPrecision.compareTo(b.key.currencyPrecision);
      });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Savings & Investments', style: Theme.of(context).textTheme.titleLarge),
        Text('Net contributions - ${DateFormat.yMMMM().format(month)}'),
        if (totals.isEmpty) const Text('No confirmed contributions in this month.')
        else for (final total in totals)
          Text('${_currencyLabel(total.key)}: ${formatLedgerMinorUnits(total.value, total.key)}'),
        if (report.includedMovements.isNotEmpty) ...[
          const SizedBox(height: 12),
          const Text('Included movements'),
          for (final movement in report.includedMovements)
            ListTile(
              title: Text(_movementLabel(movement)),
              subtitle: Text(_movementDate(movement)),
              trailing: Text(_principal(movement)),
            ),
        ],
        if (report.reviewMovements.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text('Needs review (${report.reviewMovements.length})'),
          for (final review in report.reviewMovements)
            ListTile(
              title: Text(_movementLabel(review.movement)),
              subtitle: Text('${_movementDate(review.movement)} - ${_reason(review.reason)}'),
            ),
        ],
      ],
    );
  }
}

String _currencyLabel(({String currencyCode, int currencyPrecision}) currency) =>
    currency.currencyCode == 'INR' && currency.currencyPrecision == 2
        ? 'INR'
        : '${currency.currencyCode} \u00b7 ${currency.currencyPrecision} decimals';

String _accountLabel(Account? account) =>
    account?.alias ?? account?.institution ?? (account == null ? 'Unknown account' : account.type.name);

String _movementLabel(LedgerSavingsMovement movement) =>
    '${_accountLabel(movement.fromAccount)} to ${_accountLabel(movement.toAccount)}';

String _movementDate(LedgerSavingsMovement movement) {
  final date = ledgerReportingDay(movement.anchor);
  return date == null ? 'Date unknown' : DateFormat.yMMMd().format(date);
}

String _principal(LedgerSavingsMovement movement) {
  final amount = movement.principal!;
  return formatLedgerMinorUnits(BigInt.from(amount.minorUnits),
      (currencyCode: amount.currencyCode, currencyPrecision: amount.currencyPrecision));
}

String _reason(LedgerSavingsReviewReason reason) => switch (reason) {
  LedgerSavingsReviewReason.conflictingEvidence => 'Conflicting evidence',
  LedgerSavingsReviewReason.possibleReciprocal => 'Possible matching transfer',
  LedgerSavingsReviewReason.unknownAccount => 'Account unknown',
  LedgerSavingsReviewReason.unresolvedTreatment => 'Treatment unconfirmed',
  LedgerSavingsReviewReason.unresolvedPrincipal => 'Principal unconfirmed',
  LedgerSavingsReviewReason.pendingDuplicate => 'Possible duplicate',
  LedgerSavingsReviewReason.unknownDate => 'Date unknown',
};
