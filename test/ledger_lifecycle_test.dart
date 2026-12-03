import 'package:expense_log_app/core/db/app_database.dart';
import 'package:expense_log_app/core/db/ledger_repository.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('selection updates reject stale values and never edit observations', () async {
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previousFactory = databaseFactoryOrNull;
    var changed = 1;
    var updateSql = '';
    List<Object?> arguments = [];
    final operations = <String>[];
    final restoredComponents = <List<Object?>>[];
    var storedComponents = <Map<String, Object?>>[];
    var failRestore = false;
    var peerChanged = false;
    var peerCategoryChanged = false;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute':
          operations.add(sql);
          if (sql.startsWith('BEGIN')) return {'transactionId': 1};
          return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          final values = args?['arguments'] as List? ?? [];
          if (sql.contains('FROM ledger_entries')) {
            if (values.first == 'other') return [{'id': 'other', 'source': 'manual',
              'selected_treatment': peerChanged ? 'expense' : 'transfer',
              'selected_category_id': peerCategoryChanged ? 'new-category' : null}];
            return [{'id': 'entry', 'source': 'manual', 'selected_account_id': null,
              'selected_treatment': null, 'selected_category_id': null,
              'minor_units': -2451, 'currency_code': 'INR', 'currency_precision': 2,
              'needs_review': 1, 'possible_duplicate': 0}];
          }
          if (sql.contains('FROM ledger_duplicate_reviews')) {
            if (values.first == 'other') return <Map<String, Object?>>[];
            return [{'candidate_entry_id': 'entry', 'original_entry_id': 'other', 'decision': null}];
          }
          if (sql.contains('FROM ledger_transfers')) {
            if (values.first == 'other') return <Map<String, Object?>>[];
            return [{'outgoing_entry_id': 'entry', 'incoming_entry_id': 'other'}];
          }
          if (sql.contains('FROM ledger_payment_components')) {
            expect(values, ['entry']);
            return storedComponents;
          }
          if (sql.contains('FROM ledger_refund_links')) return <Map<String, Object?>>[];
          throw StateError('Unexpected query: $sql');
        case 'insert':
          operations.add(sql);
          if (sql.contains('INTO ledger_payment_components')) {
            restoredComponents.add(
              List<Object?>.from(args?['arguments'] as List),
            );
          }
          if (failRestore && sql.contains('ledger_transfers')) {
            throw PlatformException(code: 'conflict');
          }
          return 1;
        case 'update':
          if (sql.startsWith('DELETE')) {
            operations.add(sql);
            if (sql.startsWith('DELETE FROM ledger_entries')) {
              storedComponents = [];
            }
            return 1;
          }
          updateSql = sql;
          arguments = List<Object?>.from(args?['arguments'] as List);
          return changed;
        default: throw StateError('Unexpected operation: ${call.method}');
      }
    });
    addTearDown(() {
      databaseFactory = previousFactory;
      messenger.setMockMethodCallHandler(channel, null);
    });
    final repository = LedgerRepository(await AppDatabase.instance.database);
    const before = (accountId: null, treatment: null, categoryId: null,
        needsReview: true, possibleDuplicate: false);
    const after = (accountId: 'account', treatment: LedgerEntryTreatment.expense,
        categoryId: null, needsReview: false, possibleDuplicate: false);
    await repository.updateSelections(id: 'entry', expected: before, updated: after);
    expect(updateSql, contains('selected_account_id IS NULL'));
    expect(updateSql, contains('selected_treatment IS NULL'));
    expect(updateSql, contains('selected_category_id IS NULL'));
    expect(updateSql, contains('NOT EXISTS (SELECT 1 FROM ledger_transfers'));
    expect(updateSql, contains('NOT EXISTS (SELECT 1 FROM ledger_duplicate_reviews'));
    expect(updateSql, contains("decision IS NULL OR decision = 'duplicate'"));
    expect(updateSql, isNot(contains('minor_units')));
    expect(updateSql, isNot(contains('source_date')));
    expect(arguments, containsAll(['entry', 'account', 'expense', 0, 1]));
    expect(arguments, isNot(contains(null)));
    await repository.updateSelections(
      id: 'entry', expected: after, updated: before,
      expectedCorrections: (amount: null, reportDate: null),
      updatedCorrections: (
        amount: MinorUnitMoney(minorUnits: -2451, currencyCode: 'INR', currencyPrecision: 2),
        reportDate: DateTime.utc(2026, 1, 15),
      ),
    );
    expect(updateSql, contains('confirmed_amount_minor_units IS NULL'));
    expect(updateSql, contains('confirmed_report_date IS NULL'));
    expect(updateSql, isNot(contains('source_date =')));
    expect(arguments, containsAll([-2451, 'INR', 2, '2026-01-15']));
    expect(arguments, isNot(contains(null)));
    await expectLater(repository.updateSelections(
      id: 'entry', expected: after, updated: before,
      expectedCorrections: (amount: null, reportDate: null),
    ), throwsArgumentError);
    await repository.updateSelections(
      id: 'entry', expected: after, updated: before,
      expectedCorrections: (
        amount: MinorUnitMoney(minorUnits: -2451, currencyCode: 'INR', currencyPrecision: 2),
        reportDate: DateTime.utc(2026, 1, 15),
      ),
      updatedCorrections: (amount: null, reportDate: null),
    );
    expect(updateSql, contains('confirmed_amount_minor_units = ?'));
    expect(updateSql, contains('confirmed_report_date = ?'));
    expect(arguments, containsAll([-2451, 'INR', 2, '2026-01-15']));
    final whereStart = updateSql.indexOf(' WHERE ');
    expect(whereStart, greaterThan(0));
    final where = updateSql.substring(whereStart);
    expect(where, contains('ledger_payment_components'));
    expect(where, contains(
      'minor_units IS COALESCE(confirmed_amount_minor_units, minor_units)',
    ));
    final bindMarker = RegExp(r'\?');
    final setBindings = bindMarker.allMatches(
      updateSql.substring(0, whereStart),
    ).length;
    final whereArguments = arguments.skip(setBindings);
    expect(whereArguments, hasLength(bindMarker.allMatches(where).length));
    expect(whereArguments, isNot(contains(null)));
    await repository.updateSelections(id: 'entry', expected: after, updated: before);
    expect(updateSql, contains('selected_account_id = ?'));
    expect(updateSql, contains('selected_treatment = ?'));
    expect(updateSql, contains('selected_category_id IS NULL'));
    expect(arguments, isNot(contains(null)));
    changed = 0;
    await expectLater(repository.updateSelections(id: 'entry', expected: before,
        updated: after), throwsStateError);
    await expectLater(repository.keepUnlinkedPossibleDuplicate('entry'), throwsStateError);
    expect(updateSql, startsWith('UPDATE ledger_entries SET possible_duplicate = ?'));
    expect(updateSql, contains('possible_duplicate = 1'));
    expect(updateSql, contains('NOT EXISTS (SELECT 1 FROM ledger_duplicate_reviews'));
    expect(arguments, [0, 'entry', 'entry', 'entry']);
    changed = 1;
    await repository.keepUnlinkedPossibleDuplicate('entry');

    await expectLater(repository.deleteEntry(
      id: 'entry', expected: before,
      expectedCorrections: (amount: null, reportDate: DateTime.utc(2026, 1, 2)),
    ), throwsStateError);

    await expectLater(repository.deleteEntry(id: 'entry', expected: after), throwsStateError);
    expect(operations.where((sql) => sql.startsWith('DELETE')), isEmpty);
    storedComponents = [
      {'entry_id': 'entry', 'kind': 'principal', 'minor_units': -2400},
      {'entry_id': 'entry', 'kind': 'fee', 'minor_units': -51},
    ];
    final snapshot = await repository.deleteEntry(id: 'entry', expected: before);
    expect(operations.where((sql) => sql.startsWith('DELETE')).toList(), [
      contains('ledger_duplicate_reviews'),
      contains('ledger_transfers'),
      contains('ledger_entries'),
    ]);
    await repository.restoreDeletedEntry(snapshot);
    final inserts = operations.where((sql) => sql.startsWith('INSERT')).toList();
    expect(inserts.first, contains('ledger_entries'));
    expect(inserts.skip(1), unorderedEquals([
      contains('ledger_payment_components'),
      contains('ledger_payment_components'),
      contains('ledger_duplicate_reviews'),
      contains('ledger_transfers'),
    ]));
    expect(restoredComponents, unorderedEquals([
      ['entry', 'principal', -2400],
      ['entry', 'fee', -51],
    ]));
    peerCategoryChanged = true;
    await repository.restoreDeletedEntry(snapshot);
    peerChanged = true;
    final writesBeforeStaleRestore = operations.where((sql) => sql.startsWith('INSERT')).length;
    await expectLater(repository.restoreDeletedEntry(snapshot), throwsStateError);
    expect(operations.where((sql) => sql.startsWith('INSERT')).length, writesBeforeStaleRestore);
    peerChanged = false;
    failRestore = true;
    await expectLater(repository.restoreDeletedEntry(snapshot), throwsA(isA<PlatformException>()));
    expect(operations.last, startsWith('ROLLBACK'));
  });
}
