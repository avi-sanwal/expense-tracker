import 'package:expense_log_app/core/db/ledger_repository.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

const selection = (accountId: 'bank', treatment: LedgerEntryTreatment.transfer,
    categoryId: null, needsReview: false, possibleDuplicate: false);
final expectedAmount = MinorUnitMoney(minorUnits: -1000, currencyCode: 'INR', currencyPrecision: 2);
final expectedDate = DateTime.utc(2026, 1, 1);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('confirmed counterparty survives a new reader and clear is stale guarded', () async {
    final fixture = _SavingsDatabase();
    final db = await fixture.open();
    final repository = LedgerRepository(db);
    await repository.confirmSavingsCounterparty(entryId: 'out', counterpartyAccountId: 'investment', expected: selection, expectedAmount: expectedAmount, expectedReportDate: expectedDate);
    expect(await LedgerRepository(db).savingsCounterparties(), {'out': 'investment'});
    await expectLater(repository.clearSavingsCounterparty(entryId: 'out', expectedCounterpartyAccountId: 'bank'), throwsStateError);
    expect(await repository.savingsCounterparties(), {'out': 'investment'});
    await repository.clearSavingsCounterparty(entryId: 'out', expectedCounterpartyAccountId: 'investment');
    expect(await repository.savingsCounterparties(), isEmpty);
  });

  test('later transfer pair requires explicit clearing of one-sided confirmation', () async {
    final fixture = _SavingsDatabase();
    final repository = LedgerRepository(await fixture.open());
    await repository.confirmSavingsCounterparty(entryId: 'out', counterpartyAccountId: 'investment', expected: selection, expectedAmount: expectedAmount, expectedReportDate: expectedDate);
    await expectLater(repository.linkTransfer(outgoingEntryId: 'out', incomingEntryId: 'in'), throwsStateError);
    expect(await repository.savingsCounterparties(), {'out': 'investment'});
    expect(await repository.transferLinks(), isEmpty);
    await repository.clearSavingsCounterparty(entryId: 'out', expectedCounterpartyAccountId: 'investment');
    await repository.linkTransfer(outgoingEntryId: 'out', incomingEntryId: 'in');
    expect(await repository.transferLinks(), [(outgoingEntryId: 'out', incomingEntryId: 'in')]);
    expect(await repository.savingsCounterparties(), isEmpty);
  });

  test('confirmation rejects stale, undated, unreviewed and incompatible accounts', () async {
    final fixture = _SavingsDatabase();
    final repository = LedgerRepository(await fixture.open());
    const stale = (accountId: 'bank', treatment: LedgerEntryTreatment.expense,
        categoryId: null, needsReview: false, possibleDuplicate: false);
    await expectLater(repository.confirmSavingsCounterparty(entryId: 'out', counterpartyAccountId: 'investment', expected: stale, expectedAmount: expectedAmount, expectedReportDate: expectedDate), throwsStateError);
    await expectLater(repository.confirmSavingsCounterparty(entryId: 'out', counterpartyAccountId: 'bank', expected: selection, expectedAmount: expectedAmount, expectedReportDate: expectedDate), throwsStateError);
    await expectLater(repository.confirmSavingsCounterparty(entryId: 'out', counterpartyAccountId: 'foreign', expected: selection, expectedAmount: expectedAmount, expectedReportDate: expectedDate), throwsStateError);
    fixture.entries['out']!['minor_units'] = -900;
    await expectLater(repository.confirmSavingsCounterparty(entryId: 'out', counterpartyAccountId: 'investment', expected: selection, expectedAmount: expectedAmount, expectedReportDate: expectedDate), throwsStateError);
    fixture.entries['out']!['minor_units'] = -1000;
    fixture.entries['out']!['needs_review'] = 1;
    const unreviewed = (accountId: 'bank', treatment: LedgerEntryTreatment.transfer,
        categoryId: null, needsReview: true, possibleDuplicate: false);
    await expectLater(repository.confirmSavingsCounterparty(entryId: 'out', counterpartyAccountId: 'investment', expected: unreviewed, expectedAmount: expectedAmount, expectedReportDate: expectedDate), throwsStateError);
    fixture.entries['out']!['needs_review'] = 0;
    fixture.entries['out']!['source_date'] = null;
    fixture.entries['out']!['source_date_precision'] = null;
    await expectLater(repository.confirmSavingsCounterparty(entryId: 'out', counterpartyAccountId: 'investment', expected: selection, expectedAmount: expectedAmount, expectedReportDate: expectedDate), throwsStateError);
    expect(await repository.savingsCounterparties(), isEmpty);
  });

  test('confirmed evidence blocks changing transfer treatment until cleared', () async {
    final fixture = _SavingsDatabase();
    final repository = LedgerRepository(await fixture.open());
    await repository.confirmSavingsCounterparty(entryId: 'out', counterpartyAccountId: 'investment', expected: selection, expectedAmount: expectedAmount, expectedReportDate: expectedDate);
    const expense = (accountId: 'bank', treatment: LedgerEntryTreatment.expense,
        categoryId: null, needsReview: false, possibleDuplicate: false);
    await expectLater(repository.updateSelections(id: 'out', expected: selection, updated: expense), throwsStateError);
    expect(await repository.savingsCounterparties(), {'out': 'investment'});
  });

  test('deleting and undoing the observed entry restores its confirmation', () async {
    final fixture = _SavingsDatabase();
    final repository = LedgerRepository(await fixture.open());
    await repository.confirmSavingsCounterparty(entryId: 'out', counterpartyAccountId: 'investment', expected: selection, expectedAmount: expectedAmount, expectedReportDate: expectedDate);
    final snapshot = await repository.deleteEntry(id: 'out', expected: selection);
    expect(await repository.savingsCounterparties(), isEmpty);
    await repository.restoreDeletedEntry(snapshot);
    expect(await repository.savingsCounterparties(), {'out': 'investment'});
  });
}

class _SavingsDatabase {
  final entries = <String, Map<String, Object?>>{
    'out': {'id': 'out', 'source': 'manual', 'minor_units': -1000, 'currency_code': 'INR',
      'currency_precision': 2, 'source_date': '2026-01-01', 'source_date_precision': 'calendarDate',
      'selected_account_id': 'bank', 'selected_treatment': 'transfer', 'needs_review': 0, 'possible_duplicate': 0},
    'in': {'id': 'in', 'source': 'manual', 'minor_units': 1000, 'currency_code': 'INR',
      'currency_precision': 2, 'source_date': '2026-01-01', 'source_date_precision': 'calendarDate',
      'selected_account_id': 'investment', 'selected_treatment': 'transfer', 'needs_review': 0, 'possible_duplicate': 0},
  };
  final accounts = <String, Map<String, Object?>>{
    'bank': {'id': 'bank', 'type': 'bankSavings', 'currency': 'INR'},
    'investment': {'id': 'investment', 'type': 'investment', 'currency': 'INR'},
    'foreign': {'id': 'foreign', 'type': 'investment', 'currency': 'USD'},
  };
  final transfers = <Map<String, Object?>>[];
  var nextTransaction = 0;

  Future<Database> open() async {
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previous = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      final values = List<Object?>.from(args?['arguments'] as List? ?? const []);
      switch (call.method) {
        case 'openDatabase': return {'id': 1};
        case 'closeDatabase': return null;
        case 'execute':
          if (sql.startsWith('BEGIN')) return {'transactionId': ++nextTransaction};
          return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_entries')) {
            if (sql.contains('confirmed_savings_counterparty_id IS NOT NULL')) {
              return entries.values.where((row) => row['confirmed_savings_counterparty_id'] != null).toList();
            }
            return entries.values.where((row) => values.isEmpty || values.contains(row['id'])).toList();
          }
          if (sql.contains('FROM ledger_accounts')) return accounts.values.where((row) => values.isEmpty || values.contains(row['id'])).toList();
          if (sql.contains('FROM ledger_transfers')) return transfers.where((row) => values.isEmpty || values.contains(row['outgoing_entry_id']) || values.contains(row['incoming_entry_id'])).toList();
          if (sql.contains('FROM ledger_duplicate_reviews') || sql.contains('FROM ledger_refund_links') || sql.contains('FROM ledger_payment_components')) return <Map<String, Object?>>[];
        case 'insert':
          if (sql.contains('INTO ledger_entries')) {
            final match = RegExp(r'\(([^)]+)\)\s*VALUES\s*\(([^)]+)\)', caseSensitive: false).firstMatch(sql)!;
            final columns = match.group(1)!.split(',').map((part) => part.trim()).toList();
            final placeholders = match.group(2)!.split(',').map((part) => part.trim()).toList();
            var index = 0;
            final row = <String, Object?>{};
            for (var i = 0; i < columns.length; i++) {
              row[columns[i]] = placeholders[i] == '?' ? values[index++] : null;
            }
            entries[row['id'] as String] = row;
            return 1;
          }
          if (sql.contains('INTO ledger_transfers')) {
            transfers.add({'outgoing_entry_id': values[0], 'incoming_entry_id': values[1]});
            return 1;
          }
        case 'update':
          if (sql.startsWith('DELETE FROM ledger_duplicate_reviews') || sql.startsWith('DELETE FROM ledger_transfers')) return 0;
          if (sql.startsWith('DELETE FROM ledger_entries')) return entries.remove(values[0]) == null ? 0 : 1;
          if (sql.startsWith('UPDATE ledger_entries') && sql.contains('confirmed_savings_counterparty_id')) {
            final match = RegExp(r'SET\s+confirmed_savings_counterparty_id\s*=\s*(\?|NULL)', caseSensitive: false).firstMatch(sql);
            if (match == null) {
              expect(sql, contains('confirmed_savings_counterparty_id IS NULL'));
              return 0;
            }
            final assigning = match.group(1) == '?';
            final entry = entries[values[assigning ? 1 : 0]];
            if (entry == null) return 0;
            if (assigning) {
              if (entry['confirmed_savings_counterparty_id'] != null) return 0;
              entry['confirmed_savings_counterparty_id'] = values[0];
            } else {
              if (entry['confirmed_savings_counterparty_id'] != values[1]) return 0;
              entry['confirmed_savings_counterparty_id'] = null;
            }
            return 1;
          }
      }
      throw StateError('Unexpected database operation: ${call.method} $sql');
    });
    final db = await openDatabase('/sample/savings-counterparty.db');
    addTearDown(() async { await db.close(); messenger.setMockMethodCallHandler(channel, null); databaseFactory = previous; });
    return db;
  }
}
