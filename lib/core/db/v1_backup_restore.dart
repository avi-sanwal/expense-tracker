import 'package:sqflite/sqflite.dart';

import '../../models/ledger_payment_split.dart';
import '../../models/v1_backup.dart';
import '../../models/v1_backup_preflight.dart';
import '../../modules/categories/built_in_category_catalog.dart';
import '../../modules/reports/ledger_spending_report.dart' show ledgerReportingDay;
import 'ledger_repository.dart';

/// Replaces the supported v1 ledger in one transaction after preflight.
/// Platform permissions and external senders must be coordinated by the caller.
Future<void> replaceV1Backup(
  Database database,
  V1Backup backup,
  BuiltInCategoryCatalog catalog,
) async {
  validateV1BackupForRestore(backup, catalog);
  await database.transaction((transaction) async {
    final columns = await transaction.rawQuery('PRAGMA table_info(ledger_entries)');
    final names = columns.map((column) => column['name']).toSet();
    if (!names.containsAll({'confirmed_savings_counterparty_id', 'automatic_category_id', 'category_override', 'category_needs_review'})) {
      throw StateError('Backup restore requires the current ledger schema.');
    }
    final repository = LedgerRepository.inTransaction(transaction);
    for (final table in [
      'ledger_refund_links', 'ledger_transfers', 'ledger_duplicate_reviews',
      'ledger_payment_components', 'ledger_category_rules', 'ledger_instruments',
      'ledger_entries', 'ledger_accounts', 'ledger_categories',
    ]) {
      await transaction.delete(table);
    }
    await seedLedgerCategories(transaction, catalog);
    for (final category in backup.categories) {
      if (!category.isBuiltIn) {
        await transaction.insert('ledger_categories', {
          'id': category.id, 'name': category.name.trim(), 'primary_label': category.primaryLabel.trim(),
          'is_builtin': 0, 'reporting_label_override': category.reportingLabelOverride?.trim(),
        });
      } else if (category.reportingLabelOverride != null) {
        await repository.setCategoryReportingLabelOverride(
          id: category.id, label: category.reportingLabelOverride,
        );
      }
    }
    for (final account in backup.accounts) {
      await repository.insertAccount(account);
    }
    for (final instrument in backup.instruments) {
      await repository.insertInstrument(instrument);
    }
    for (final rule in backup.categoryRules) {
      await transaction.insert('ledger_category_rules', {
        'normalized_key': rule.key, 'account_id': rule.accountId,
        'category_id': rule.categoryId, 'origin': rule.origin.name,
      });
    }
    for (final entry in backup.entries) {
      await repository.insertEntry(entry);
    }
    for (final duplicate in backup.duplicates) {
      await transaction.insert('ledger_duplicate_reviews', {
        'candidate_entry_id': duplicate.candidateId,
        'original_entry_id': duplicate.originalId,
        'decision': duplicate.decision,
      });
    }
    for (final transfer in backup.transfers) {
      await repository.linkTransfer(
        outgoingEntryId: transfer.outgoingId, incomingEntryId: transfer.incomingId,
      );
    }
    for (final split in backup.splits.entries) {
      await repository.replacePaymentSplit(
        entryId: split.key, expectedAmount: split.value.observedAmount,
        expectedComponents: const [], components: split.value.components,
      );
    }
    for (final refund in backup.refunds) {
      await repository.linkRefund(
        refundEntryId: refund.refundId,
        expenseEntryId: refund.expenseId,
        componentKind: refund.componentKind == null ? null :
            LedgerPaymentComponentKind.values.byName(refund.componentKind!),
      );
    }
    final entriesById = {for (final entry in backup.entries) entry.id: entry};
    for (final evidence in backup.savingsCounterparties.entries) {
      final entry = entriesById[evidence.key]!;
      await repository.confirmSavingsCounterparty(
        entryId: evidence.key,
        counterpartyAccountId: evidence.value,
        expected: (
          accountId: entry.userSelectedAccountId,
          treatment: entry.userSelectedTreatment,
          categoryId: entry.userSelectedCategoryId,
          needsReview: entry.needsReview,
          possibleDuplicate: entry.possibleDuplicate,
        ),
        expectedAmount: (entry.confirmedAmount ?? entry.observation.amount)!,
        expectedReportDate: ledgerReportingDay(entry)!,
      );
    }
    final targets = await transaction.update('targets', {
      'monthly_limit': backup.monthlyTarget, 'yearly_limit': backup.yearlyTarget,
    }, where: 'id = 1');
    if (targets != 1) throw StateError('Restore targets are unavailable.');
    await transaction.delete('analytics_queue');
    final preferences = await transaction.update('app_preferences', {
      'telemetry_endpoint': null,
      'merchant_lookup_choice': null,
      'merchant_share_choice': null,
    }, where: 'id = 1');
    if (preferences != 1) throw StateError('Restore preferences are unavailable.');
  });
}
