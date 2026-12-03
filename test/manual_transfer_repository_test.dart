import 'package:expense_log_app/core/db/ledger_repository.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

LedgerEntry entry(String id, int units, String account, {String? reference}) => LedgerEntry(
  id: id, userSelectedAccountId: account, userSelectedTreatment: LedgerEntryTreatment.transfer,
  observation: LedgerEntryObservation(
    amount: MinorUnitMoney(minorUnits: units, currencyCode: 'INR', currencyPrecision: 2),
    sourceDate: DateTime.utc(2026, 1, 1), sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
    provenance: LedgerEntryProvenance(
      source: reference == null ? LedgerEntrySource.manual : LedgerEntrySource.statement,
      sourceReference: reference,
      sourceReferenceKind: reference == null ? null : LedgerReferenceKind.impsRrn,
    ),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('explicit confirmation stores the exact reviewed transfer pair', () async {
    final fixture = _SavingsDatabase();
    final repo = LedgerRepository(await fixture.open());
    await repo.confirmManualTransfer(outgoing: entry('out', -1000, 'bank'), incoming: entry('in', 1000, 'investment'));
    expect(await repo.transferLinks(), [(outgoingEntryId: 'out', incomingEntryId: 'in')]);
  });
  test('confirmation rejects changed amounts and existing one-sided evidence', () async {
    final fixture = _SavingsDatabase();
    final repo = LedgerRepository(await fixture.open());
    fixture.entries['in']!['minor_units'] = 900;
    await expectLater(repo.confirmManualTransfer(outgoing: entry('out', -1000, 'bank'), incoming: entry('in', 1000, 'investment')), throwsStateError);
    fixture.entries['in']!['minor_units'] = 1000;
    fixture.entries['out']!['confirmed_savings_counterparty_id'] = 'investment';
    await expectLater(repo.confirmManualTransfer(outgoing: entry('out', -1000, 'bank'), incoming: entry('in', 1000, 'investment')), throwsStateError);
    expect(await repo.transferLinks(), isEmpty);
  });
  test('confirmation rejects unequal amounts, same account and a linked leg', () async {
    final fixture = _SavingsDatabase();
    final repo = LedgerRepository(await fixture.open());
    fixture.entries['in']!['minor_units'] = 900;
    await expectLater(repo.confirmManualTransfer(outgoing: entry('out', -1000, 'bank'), incoming: entry('in', 900, 'investment')), throwsStateError);
    fixture.entries['in']!['minor_units'] = 1000;
    fixture.entries['in']!['selected_account_id'] = 'bank';
    await expectLater(repo.confirmManualTransfer(outgoing: entry('out', -1000, 'bank'), incoming: entry('in', 1000, 'bank')), throwsStateError);
    fixture.entries['in']!['selected_account_id'] = 'investment';
    fixture.transfers.add({'outgoing_entry_id': 'out', 'incoming_entry_id': 'other'});
    await expectLater(repo.confirmManualTransfer(outgoing: entry('out', -1000, 'bank'), incoming: entry('in', 1000, 'investment')), throwsStateError);
    expect(fixture.transfers, hasLength(1));
  });
  test('confirmation rejects stale date and pending duplicate state', () async {
    final fixture = _SavingsDatabase();
    final repo = LedgerRepository(await fixture.open());
    fixture.entries['in']!['source_date'] = '2026-01-02';
    await expectLater(repo.confirmManualTransfer(outgoing: entry('out', -1000, 'bank'), incoming: entry('in', 1000, 'investment')), throwsStateError);
    fixture.entries['in']!['source_date'] = '2026-01-01';
    fixture.duplicates.add({'candidate_entry_id': 'in', 'original_entry_id': 'other', 'decision': null});
    await expectLater(repo.confirmManualTransfer(outgoing: entry('out', -1000, 'bank'), incoming: entry('in', 1000, 'investment')), throwsStateError);
    expect(await repo.transferLinks(), isEmpty);
  });

  test('confirmation rejects distinct trusted IMPS references', () async {
    final fixture = _SavingsDatabase();
    final repo = LedgerRepository(await fixture.open());
    fixture.entries['out']!.addAll({'source': 'statement', 'source_reference_kind': 'impsRrn', 'source_reference': '123456789012'});
    fixture.entries['in']!.addAll({'source': 'statement', 'source_reference_kind': 'impsRrn', 'source_reference': '123456789013'});
    await expectLater(repo.confirmManualTransfer(
      outgoing: entry('out', -1000, 'bank', reference: '123456789012'),
      incoming: entry('in', 1000, 'investment', reference: '123456789013'),
    ), throwsStateError);
    expect(await repo.transferLinks(), isEmpty);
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
  final duplicates = <Map<String, Object?>>[];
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
          if (sql.contains('FROM ledger_duplicate_reviews')) return duplicates.where((row) => values.isEmpty || values.contains(row['candidate_entry_id'])).toList();
          if (sql.contains('FROM ledger_refund_links') || sql.contains('FROM ledger_payment_components')) return <Map<String, Object?>>[];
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
