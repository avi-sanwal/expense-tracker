import 'dart:io';

import 'package:expense_log_app/models/v1_backup_preflight.dart';
import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

import 'v1_backup_test.dart' show readBackup, sampleBackup;

void main() {
  final catalog = BuiltInCategoryCatalog.fromJsonString(
    File(BuiltInCategoryCatalog.assetPath).readAsStringSync(),
  );

  test('rejects active duplicate cycles while preserving other review links', () async {
    final graph = sampleBackup();
    final entries = graph['entries'] as List;
    final first = entries.single as Map;
    entries.add(Map<String, Object?>.from(first)..['id'] = 'entry-2');
    entries.add(Map<String, Object?>.from(first)..['id'] = 'entry-3');
    graph['duplicate_reviews'] = <Map<String, Object?>>[
      {'candidate_id': 'entry-1', 'original_id': 'entry-2', 'decision': 'duplicate'},
      {'candidate_id': 'entry-2', 'original_id': 'entry-3', 'decision': 'duplicate'},
      {'candidate_id': 'entry-3', 'original_id': 'entry-1', 'decision': 'duplicate'},
    ];
    await expectLater(() async => validateV1BackupForRestore(await readBackup(graph), catalog), throwsFormatException);
    (graph['duplicate_reviews'] as List).last['decision'] = 'keepBoth';
    validateV1BackupForRestore(await readBackup(graph), catalog);
    (graph['duplicate_reviews'] as List).last['decision'] = null;
    validateV1BackupForRestore(await readBackup(graph), catalog);
    (graph['duplicate_reviews'] as List).removeLast();
    validateV1BackupForRestore(await readBackup(graph), catalog);
  });

  test('checks built-in identity while allowing older labels and local override', () async {
    final item = catalog.categories.first;
    final graph = sampleBackup();
    (graph['categories'] as List).add({
      'id': item.uuid, 'name': item.primaryName, 'primary_label': item.primaryLabel,
      'reporting_label_override': 'Local label', 'is_builtin': true,
    });
    validateV1BackupForRestore(await readBackup(graph), catalog);
    (graph['categories'] as List).last['name'] = 'Changed built-in';
    (graph['categories'] as List).last['primary_label'] = 'Previous label';
    validateV1BackupForRestore(await readBackup(graph), catalog);
    (graph['categories'] as List).last['is_builtin'] = false;
    await expectLater(() async => validateV1BackupForRestore(await readBackup(graph), catalog), throwsFormatException);
  });

  test('rejects incompatible transfer legs but accepts unresolved transfer observations', () async {
    final graph = sampleBackup();
    (graph['accounts'] as List).add({
      'id': 'account-2', 'type': 'bankSavings', 'currency': 'INR',
      'institution': null, 'alias': 'Savings', 'suffix': '5678',
    });
    final entries = graph['entries'] as List;
    final outgoing = entries.single as Map;
    outgoing['amount'] = {'minor_units': '-100', 'currency_code': 'INR', 'currency_precision': 2};
    outgoing['selected_treatment'] = null;
    outgoing['needs_review'] = true;
    final incoming = Map<String, Object?>.from(outgoing);
    incoming['id'] = 'entry-2';
    incoming['selected_account_id'] = 'account-2';
    incoming['amount'] = {'minor_units': '100', 'currency_code': 'INR', 'currency_precision': 2};
    entries.add(incoming);
    graph['transfers'] = [{'outgoing_id': 'entry-1', 'incoming_id': 'entry-2'}];
    validateV1BackupForRestore(await readBackup(graph), catalog);
    incoming['selected_account_id'] = 'account-1';
    await expectLater(() async => validateV1BackupForRestore(await readBackup(graph), catalog), throwsFormatException);
    incoming['selected_account_id'] = 'account-2';
    incoming['amount'] = {'minor_units': '-100', 'currency_code': 'INR', 'currency_precision': 2};
    await expectLater(() async => validateV1BackupForRestore(await readBackup(graph), catalog), throwsFormatException);
    incoming['amount'] = {'minor_units': '100', 'currency_code': 'USD', 'currency_precision': 2};
    await expectLater(() async => validateV1BackupForRestore(await readBackup(graph), catalog), throwsFormatException);
    incoming['amount'] = {'minor_units': '100', 'currency_code': 'INR', 'currency_precision': 2};
    outgoing['selected_treatment'] = 'expense';
    await expectLater(() async => validateV1BackupForRestore(await readBackup(graph), catalog), throwsFormatException);
  });

  test('validates refund eligibility, component capacity, cumulative totals and incompatible transfer treatment', () async {
    final graph = sampleBackup();
    final entries = graph['entries'] as List;
    final expense = entries.single as Map;
    expense['amount'] = {'minor_units': '-1000', 'currency_code': 'INR', 'currency_precision': 2};
    for (final (id, units) in [('refund-1', '300'), ('refund-2', '250')]) {
      final entry = Map<String, Object?>.from(expense);
      entry['id'] = id;
      entry['amount'] = {'minor_units': units, 'currency_code': 'INR', 'currency_precision': 2};
      entry['selected_treatment'] = 'refund';
      entries.add(entry);
    }
    graph['payment_components'] = [
      {'entry_id': 'entry-1', 'kind': 'principal', 'minor_units': '-500'},
      {'entry_id': 'entry-1', 'kind': 'fee', 'minor_units': '-500'},
    ];
    graph['refund_links'] = [
      {'refund_id': 'refund-1', 'expense_id': 'entry-1', 'component_kind': 'fee'},
    ];
    validateV1BackupForRestore(await readBackup(graph), catalog);
    (graph['refund_links'] as List).add(
      {'refund_id': 'refund-2', 'expense_id': 'entry-1', 'component_kind': 'fee'},
    );
    await expectLater(() async => validateV1BackupForRestore(await readBackup(graph), catalog), throwsFormatException);
    (graph['refund_links'] as List).removeLast();
    (graph['refund_links'] as List).single['component_kind'] = 'interest';
    await expectLater(() async => validateV1BackupForRestore(await readBackup(graph), catalog), throwsFormatException);
    (graph['refund_links'] as List).single['component_kind'] = 'fee';
    (entries[1] as Map)['possible_duplicate'] = true;
    await expectLater(() async => validateV1BackupForRestore(await readBackup(graph), catalog), throwsFormatException);
    graph['duplicate_reviews'] = [
      {'candidate_id': 'refund-1', 'original_id': 'refund-2', 'decision': 'keepBoth'},
    ];
    validateV1BackupForRestore(await readBackup(graph), catalog);
    graph['transfers'] = [
      {'outgoing_id': 'entry-1', 'incoming_id': 'refund-1'},
    ];
    await expectLater(() async => validateV1BackupForRestore(await readBackup(graph), catalog), throwsFormatException);
  });

  test('accepts a named fee refund on an otherwise valid transfer', () async {
    final graph = sampleBackup();
    (graph['accounts'] as List).add({
      'id': 'account-2', 'type': 'bankSavings', 'currency': 'INR',
      'institution': null, 'alias': 'Savings', 'suffix': '5678',
    });
    final entries = List<Object?>.of(graph['entries'] as List);
    graph['entries'] = entries;
    final outgoing = entries.single as Map;
    outgoing['amount'] = {'minor_units': '-1000', 'currency_code': 'INR', 'currency_precision': 2};
    outgoing['selected_treatment'] = 'transfer';
    final incoming = Map<String, Object?>.from(outgoing)
      ..['id'] = 'incoming'
      ..['selected_account_id'] = 'account-2'
      ..['amount'] = {'minor_units': '1000', 'currency_code': 'INR', 'currency_precision': 2};
    final refund = Map<String, Object?>.from(outgoing)
      ..['id'] = 'refund'
      ..['amount'] = {'minor_units': '300', 'currency_code': 'INR', 'currency_precision': 2}
      ..['selected_treatment'] = 'refund';
    entries.addAll([incoming, refund]);
    graph['transfers'] = [{'outgoing_id': 'entry-1', 'incoming_id': 'incoming'}];
    graph['payment_components'] = [
      {'entry_id': 'entry-1', 'kind': 'principal', 'minor_units': '-500'},
      {'entry_id': 'entry-1', 'kind': 'fee', 'minor_units': '-500'},
    ];
    graph['refund_links'] = [{'refund_id': 'refund', 'expense_id': 'entry-1', 'component_kind': 'fee'}];
    validateV1BackupForRestore(await readBackup(graph), catalog);
  });
}
