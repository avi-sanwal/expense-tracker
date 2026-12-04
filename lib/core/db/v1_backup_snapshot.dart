import 'dart:convert';
import 'dart:typed_data';

import 'package:sqflite/sqflite.dart';

import '../../models/ledger_entry.dart';
import '../../models/v1_backup.dart';
import 'ledger_repository.dart';

/// Export cannot represent the current data safely in the portable format.
final class V1BackupSnapshotRefused implements Exception {
  const V1BackupSnapshotRefused();

  @override
  String toString() => 'Backup cannot be prepared from the current data.';
}

/// Reads only portable v1 fields from one consistent local database snapshot.
Future<V1Backup> readV1BackupSnapshot(Database db) async {
  try {
    final document = await db.transaction((tx) async {
  final repository = LedgerRepository.inTransaction(tx);
  final targetRows = await tx.query('targets', where: 'id = ?', whereArgs: [1]);
  if (targetRows.length != 1) throw StateError('Backup targets are unavailable.');
  final target = targetRows.single;
  final categories = await repository.categories();
  final accounts = await repository.accounts();
  final instruments = await repository.instruments();
  final entries = await repository.entries();
  final duplicates = await repository.duplicateCandidates();
  final transfers = await repository.transferLinks();
  final savingsCounterparties = await repository.savingsCounterparties();
  final entryIds = entries.map((entry) => entry.id).toSet();
  if (savingsCounterparties.keys.any((id) => !entryIds.contains(id))) {
    throw StateError('Savings evidence has no entry.');
  }
  final refunds = await repository.refundLinks();
  final splits = await repository.paymentSplitsByEntryId();
  final rules = await repository.categoryRules();
  return <String, Object?>{
    'format': 'expense-log-v1',
    'version': 1,
    'targets': {'monthly': target['monthly_limit'], 'yearly': target['yearly_limit']},
    'categories': [for (final category in categories) {
      'id': category.id, 'name': category.name, 'primary_label': category.primaryLabel,
      'reporting_label_override': category.reportingLabelOverride, 'is_builtin': category.isBuiltIn,
    }],
    'accounts': [for (final account in accounts) {
      'id': account.id, 'type': account.type.name, 'currency': account.currency,
      'institution': account.institution, 'alias': account.alias, 'suffix': account.suffix,
    }],
    'instruments': [for (final instrument in instruments) {
      'id': instrument.id, 'account_id': instrument.accountId, 'kind': instrument.kind.name,
      'institution': instrument.institution, 'alias': instrument.alias, 'suffix': instrument.suffix,
    }],
    'entries': [for (final entry in entries) _entry(entry, savingsCounterparties[entry.id])],
    'duplicate_reviews': [for (final duplicate in duplicates) {
      'candidate_id': duplicate.candidateEntryId, 'original_id': duplicate.originalEntryId,
      'decision': duplicate.decision?.name,
    }],
    'transfers': [for (final transfer in transfers) {
      'outgoing_id': transfer.outgoingEntryId, 'incoming_id': transfer.incomingEntryId,
    }],
    'refund_links': [for (final refund in refunds) {
      'refund_id': refund.refundEntryId, 'expense_id': refund.expenseEntryId,
      'component_kind': refund.componentKind?.name,
    }],
    'payment_components': [for (final split in splits.entries)
      for (final component in split.value.components) {
        'entry_id': split.key, 'kind': component.kind.name,
        'minor_units': component.amount.minorUnits.toString(),
      }],
    'category_rules': [for (final rule in rules) {
      'key': rule.key, 'account_id': rule.accountId,
      'category_id': rule.categoryId, 'origin': rule.origin.name,
    }],
  };
  });
    final buffer = _BoundedBytes();
    final encoder = JsonUtf8Encoder().startChunkedConversion(buffer);
    encoder.add(document);
    encoder.close();
    return await V1Backup.read(Stream.value(buffer.takeBytes()));
  } on FormatException {
    throw const V1BackupSnapshotRefused();
  } on ArgumentError {
    throw const V1BackupSnapshotRefused();
  } on StateError {
    throw const V1BackupSnapshotRefused();
  }
}

final class _BoundedBytes implements Sink<List<int>> {
  final _bytes = BytesBuilder(copy: false);

  @override
  void add(List<int> chunk) {
    if (chunk.length > V1Backup.maxBytes - _bytes.length) {
      throw const FormatException('Backup exceeds size limit.');
    }
    _bytes.add(chunk);
  }

  @override
  void close() {}

  Uint8List takeBytes() => _bytes.takeBytes();
}

Map<String, Object?> _entry(LedgerEntry entry, String? savingsCounterpartyId) {
  final observation = entry.observation;
  final provenance = observation.provenance;
  final trustedReference = provenance.sourceReferenceKind == LedgerReferenceKind.impsRrn;
  return {
    'id': entry.id, 'amount': _money(observation.amount),
    'source_date': observation.sourceDate == null ? null
        : observation.sourceDatePrecision == LedgerEntryDatePrecision.calendarDate
            ? _date(observation.sourceDate!) : observation.sourceDate!.toUtc().toIso8601String(),
    'source_date_precision': observation.sourceDatePrecision?.name,
    'source_civil_date': observation.sourceCivilDate == null ? null : _date(observation.sourceCivilDate!),
    'source': provenance.source.name,
    'source_reference': trustedReference ? provenance.sourceReference : null,
    'source_reference_kind': trustedReference ? provenance.sourceReferenceKind?.name : null,
    'captured_at': observation.capturedAt?.toUtc().toIso8601String(),
    'merchant_label': observation.merchantLabel,
    'selected_account_id': entry.userSelectedAccountId,
    'selected_treatment': entry.userSelectedTreatment?.name,
    'selected_category_id': entry.userSelectedCategoryId,
    'automatic_category_id': entry.automaticCategoryId,
    'category_override': entry.hasCategoryOverride,
    'category_needs_review': entry.categoryNeedsReview,
    'confirmed_savings_counterparty_id': savingsCounterpartyId,
    'needs_review': entry.needsReview, 'possible_duplicate': entry.possibleDuplicate,
    'confirmed_amount': _money(entry.confirmedAmount),
    'confirmed_report_date': entry.confirmedReportDate == null ? null : _date(entry.confirmedReportDate!),
  };
}

Map<String, Object?>? _money(MinorUnitMoney? amount) => amount == null ? null : {
  'minor_units': amount.minorUnits.toString(),
  'currency_code': amount.currencyCode,
  'currency_precision': amount.currencyPrecision,
};

String _date(DateTime date) => '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
