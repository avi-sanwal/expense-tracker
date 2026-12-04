import 'dart:convert';

import 'package:expense_log_app/core/db/v1_backup_snapshot.dart';
import 'package:expense_log_app/models/v1_backup.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('reads one transaction and omits untyped source references', () async {
    const channel = MethodChannel('com.tekartik.sqflite');
    const category = 'a2ec940d-2627-4951-9263-65035bd72a84';
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previous = databaseFactoryOrNull;
    final queries = <String>[];
    var merchant = 'Sample shop';
    var commits = 0;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>? ?? {};
      final sql = args['sql'] as String? ?? '';
      switch (call.method) {
        case 'openDatabase': return {'id': 1};
        case 'closeDatabase': return null;
        case 'execute':
          if (sql.startsWith('BEGIN')) return {'transactionId': 41};
          if (sql == 'COMMIT') commits++;
          return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          expect(args['transactionId'], 41);
          queries.add(sql);
          if (sql.contains('FROM targets')) return [{'monthly_limit': 100.0, 'yearly_limit': 1000.0}];
          if (sql.contains('FROM ledger_categories')) return [
            {'id': category, 'name': 'Lessons', 'primary_label': 'Family', 'is_builtin': 0, 'reporting_label_override': null},
          ];
          if (sql.contains('FROM ledger_accounts')) return [
            {'id': 'account-1', 'type': 'bankSavings', 'currency': 'INR', 'institution': null, 'alias': 'Everyday', 'suffix': '1234'},
            {'id': 'account-2', 'type': 'investment', 'currency': 'INR', 'institution': null, 'alias': 'Savings', 'suffix': null},
          ];
          if (sql.contains('FROM ledger_category_rules')) return [
            {'normalized_key': 'sample shop', 'account_id': 'account-1', 'category_id': category, 'origin': 'userWritten'},
          ];
          if (sql.contains('FROM ledger_payment_components AS component')) return [
            {'entry_id': 'entry-1', 'kind': 'fee', 'minor_units': -50,
              'effective_minor_units': -9007199254740993, 'effective_currency_code': 'INR', 'effective_currency_precision': 2},
          ];
          if (sql.contains('confirmed_savings_counterparty_id IS NOT NULL')) return [
            {'id': 'entry-4', 'confirmed_savings_counterparty_id': 'account-2'},
          ];
          if (sql.contains('FROM ledger_entries')) return [
            {'id': 'entry-1', 'minor_units': -9007199254740993, 'currency_code': 'INR', 'currency_precision': 2,
              'source_date': '2026-12-01', 'source_date_precision': 'calendarDate', 'source': 'statement',
              'source_reference': 'private-untyped', 'source_reference_kind': null,
              'merchant_label': merchant, 'selected_account_id': 'account-1',
              'selected_treatment': 'expense', 'selected_category_id': null,
              'automatic_category_id': category, 'category_override': 0, 'category_needs_review': 1,
              'needs_review': 0, 'possible_duplicate': 0},
            {'id': 'entry-2', 'minor_units': 25, 'currency_code': 'INR', 'currency_precision': 2,
              'source_date': '2026-12-01', 'source_date_precision': 'calendarDate', 'source': 'statement',
              'source_reference': '123456789012', 'source_reference_kind': 'impsRrn',
              'merchant_label': 'Sample refund', 'selected_account_id': 'account-1',
              'selected_treatment': 'refund', 'selected_category_id': category, 'category_override': 1,
              'needs_review': 0, 'possible_duplicate': 0},
            {'id': 'entry-3', 'minor_units': 100, 'currency_code': 'INR', 'currency_precision': 2,
              'source_date': '2026-12-01', 'source_date_precision': 'calendarDate', 'source': 'manual',
              'needs_review': 0, 'possible_duplicate': 0},
            {'id': 'entry-4', 'minor_units': -200, 'currency_code': 'INR', 'currency_precision': 2,
              'source_date': '2026-12-01', 'source_date_precision': 'calendarDate', 'source': 'manual',
              'selected_account_id': 'account-1', 'selected_treatment': 'transfer',
              'needs_review': 0, 'possible_duplicate': 0},
          ];
          if (sql.contains('FROM ledger_refund_links')) return [
            {'refund_entry_id': 'entry-2', 'expense_entry_id': 'entry-1', 'component_kind': null},
          ];
          if (sql.contains('FROM ledger_duplicate_reviews')) return [
            {'candidate_entry_id': 'entry-2', 'original_entry_id': 'entry-1', 'decision': 'keepBoth'},
          ];
          if (sql.contains('FROM ledger_instruments')) return [
            {'id': 'card-1', 'account_id': 'account-1', 'kind': 'debitCard', 'institution': null, 'alias': 'Card', 'suffix': '5678'},
          ];
          if (sql.contains('FROM ledger_transfers')) return [
            {'outgoing_entry_id': 'entry-1', 'incoming_entry_id': 'entry-3'},
          ];
          throw StateError('Unexpected query: $sql');
        default: throw StateError('Unexpected operation: ${call.method}');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      databaseFactory = previous;
    });
    final db = await openDatabase('/sample/snapshot.db');
    final backup = await readV1BackupSnapshot(db);
    final encoded = backup.encode();
    final document = jsonDecode(encoded) as Map<String, dynamic>;
    expect(document['entries'][0]['amount']['minor_units'], '-9007199254740993');
    expect(document['entries'][0]['source_reference'], isNull);
    expect(document['entries'][1]['source_reference'], '123456789012');
    expect(document['entries'][1]['source_reference_kind'], 'impsRrn');
    expect(encoded, isNot(contains('private-untyped')));
    expect(document['payment_components'].single['minor_units'], '-50');
    expect(backup.categoryRules.single.categoryId, category);
    expect(backup.refunds.single.refundId, 'entry-2');
    expect(backup.duplicates.single.decision, 'keepBoth');
    expect(backup.instruments.single.suffix, '5678');
    expect(backup.transfers.single.incomingId, 'entry-3');
    expect(backup.savingsCounterparties['entry-4'], 'account-2');
    expect(backup.entries.first.automaticCategoryId, category);
    expect(backup.entries.first.hasCategoryOverride, isFalse);
    expect(backup.entries.first.categoryNeedsReview, isTrue);
    expect(document['entries'][0]['category_needs_review'], isTrue);
    expect(backup.entries.first.userSelectedCategoryId, isNull);
    expect(queries, hasLength(11));
    expect(queries.every((query) => !query.contains('app_preferences') && !query.contains('analytics_queue') && !query.contains('FROM transactions')), isTrue);
    merchant = 'name@bank';
    try {
      await readV1BackupSnapshot(db);
      fail('Unsafe metadata should refuse export');
    } on V1BackupSnapshotRefused catch (error) {
      expect(error.toString(), isNot(contains('name@bank')));
    }
    expect(commits, 2, reason: 'Snapshot transaction ends before format validation');
    merchant = ''.padRight(V1Backup.maxBytes + 1, 'x');
    await expectLater(readV1BackupSnapshot(db), throwsA(isA<V1BackupSnapshotRefused>()));
    expect(commits, 3);
    await db.close();
  });
}
