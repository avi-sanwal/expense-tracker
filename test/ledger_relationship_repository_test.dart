import 'package:expense_log_app/core/db/app_database.dart';
import 'package:expense_log_app/core/db/ledger_repository.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('persists review decisions and exact transfer pairs through the ledger',
      () async {
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previousFactory = databaseFactoryOrNull;
    final writes = <(String, List<Object?>)>[];
    final duplicateRows = <Map<String, Object?>>[];
    final transferRows = <Map<String, Object?>>[];
    var changedRows = 1;
    var nextTransaction = 0;

    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      final values = List<Object?>.from(args?['arguments'] as List? ?? []);
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          return {'id': 1};
        case 'execute':
          if (sql.startsWith('BEGIN')) return {'transactionId': ++nextTransaction};
          expect(sql, anyOf('PRAGMA foreign_keys = ON', 'COMMIT', 'ROLLBACK'));
          return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_entries')) {
            expect(sql, contains('WHERE id = ?'));
            return ['candidate', 'outgoing', 'incoming'].contains(values.single)
                ? [{'id': values.single, 'confirmed_savings_counterparty_id': null}]
                : <Map<String, Object?>>[];
          }
          if (sql.contains('FROM ledger_duplicate_reviews')) return duplicateRows;
          if (sql.contains('FROM ledger_transfers')) return transferRows;
          if (sql.contains('FROM ledger_refund_links')) return <Map<String, Object?>>[];
        case 'insert':
        case 'update':
          writes.add((sql, values));
          return changedRows;
      }
      throw StateError('Unexpected database operation: ${call.method} $sql');
    });
    addTearDown(() {
      databaseFactory = previousFactory;
      messenger.setMockMethodCallHandler(channel, null);
    });

    final repository = LedgerRepository(await AppDatabase.instance.database);
    await repository.recordDuplicateCandidate(
      candidateEntryId: 'candidate',
      originalEntryId: 'original',
    );
    expect(writes.single.$1, startsWith('INSERT INTO ledger_duplicate_reviews'));
    expect(writes.single.$2, ['candidate', 'original']);

    duplicateRows.add({
      'candidate_entry_id': 'candidate',
      'original_entry_id': 'original',
      'decision': null,
    });
    expect((await repository.duplicateCandidates()).single, (
      candidateEntryId: 'candidate',
      originalEntryId: 'original',
      decision: null,
    ));

    await repository.resolveDuplicateCandidate(
      candidateEntryId: 'candidate',
      originalEntryId: 'original',
      decision: DuplicateReviewDecision.keepBoth,
    );
    expect(writes.last.$1, contains('decision IS NULL'));
    expect(writes.last.$2, ['keepBoth', 'candidate', 'original']);

    duplicateRows.single['decision'] = 'keepBoth';
    expect((await repository.duplicateCandidates()).single.decision,
        DuplicateReviewDecision.keepBoth);

    await repository.reopenDuplicateCandidate(
      candidateEntryId: 'candidate',
      originalEntryId: 'original',
      decision: DuplicateReviewDecision.keepBoth,
    );
    expect(writes.last.$1, contains('SET decision = NULL'));
    expect(writes.last.$2, ['candidate', 'original', 'keepBoth']);

    await repository.linkTransfer(
      outgoingEntryId: 'outgoing',
      incomingEntryId: 'incoming',
    );
    expect(writes.last.$1, startsWith('INSERT INTO ledger_transfers'));
    expect(writes.last.$2, ['outgoing', 'incoming']);

    transferRows.add({
      'outgoing_entry_id': 'outgoing',
      'incoming_entry_id': 'incoming',
    });
    expect((await repository.transferLinks()).single, (
      outgoingEntryId: 'outgoing',
      incomingEntryId: 'incoming',
    ));

    await repository.unlinkTransfer(
      outgoingEntryId: 'outgoing',
      incomingEntryId: 'incoming',
    );
    expect(writes.last.$1,
        contains('WHERE outgoing_entry_id = ? AND incoming_entry_id = ?'));
    expect(writes.last.$2, ['outgoing', 'incoming']);

    changedRows = 0;
    await expectLater(repository.unlinkTransfer(
      outgoingEntryId: 'outgoing',
      incomingEntryId: 'stale',
    ), throwsStateError);
    await expectLater(repository.resolveDuplicateCandidate(
      candidateEntryId: 'stale',
      originalEntryId: 'original',
      decision: DuplicateReviewDecision.duplicate,
    ), throwsStateError);
    await expectLater(repository.reopenDuplicateCandidate(
      candidateEntryId: 'candidate',
      originalEntryId: 'original',
      decision: DuplicateReviewDecision.duplicate,
    ), throwsStateError);
  });
}
