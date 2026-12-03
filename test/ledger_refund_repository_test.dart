import 'package:expense_log_app/core/db/ledger_repository.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/models/ledger_payment_split.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('rejects a changed refund amount even when the target still has capacity', () async {
    final fixture = _RefundDatabase();
    final repository = LedgerRepository(await fixture.open());
    fixture.add('expense', -1000, 'expense');
    fixture.add('credit', 400, 'refund');
    await expectLater(repository.linkRefund(
      refundEntryId: 'credit', expenseEntryId: 'expense',
      expectedRefundAmount: MinorUnitMoney(
        minorUnits: 300, currencyCode: 'INR', currencyPrecision: 2,
      ),
    ), throwsStateError);
    expect(await repository.refundLinks(), isEmpty);
  });

  test('refund target lookup uses one snapshot and exact remaining balances', () async {
    final fixture = _RefundDatabase();
    final repository = LedgerRepository(await fixture.open());
    fixture.add('credit', 100, 'refund');
    fixture.add('purchase', -1000, 'expense');
    fixture.entries['purchase']!['merchant_label'] = 'Sample purchase';
    fixture.add('prior', 400, 'refund');
    fixture.add('payment', -500, 'transfer');
    fixture.add('incoming', 500, 'transfer');
    fixture.add('fee-refund', 10, 'refund');
    fixture.add('pending', -1000, 'expense');
    fixture.add('wrong-currency', -1000, 'expense', currency: 'USD');
    fixture.add('wrong-scale', -1000, 'expense', precision: 3);
    fixture.add('too-small', -99, 'expense');
    fixture.add('undated', -1000, 'expense', dated: false);
    fixture.components.addAll([
      {'entry_id': 'payment', 'kind': 'principal', 'minor_units': -200},
      {'entry_id': 'payment', 'kind': 'interest', 'minor_units': -100},
      {'entry_id': 'payment', 'kind': 'fee', 'minor_units': -140},
    ]);
    await repository.linkRefund(refundEntryId: 'prior', expenseEntryId: 'purchase');
    await repository.linkRefund(
      refundEntryId: 'fee-refund', expenseEntryId: 'payment',
      componentKind: LedgerPaymentComponentKind.fee,
    );
    await repository.linkTransfer(outgoingEntryId: 'payment', incomingEntryId: 'incoming');
    await repository.recordDuplicateCandidate(candidateEntryId: 'pending', originalEntryId: 'purchase');
    fixture.snapshotReadTransactions.clear();

    final targets = await repository.refundTargetsForEntry('credit');
    expect({
      for (final target in targets)
        (target.entry.id, target.componentKind): target.remainingMinorUnits,
    }, {
      ('purchase', null): BigInt.from(600),
      ('payment', LedgerPaymentComponentKind.interest): BigInt.from(100),
      ('payment', LedgerPaymentComponentKind.fee): BigInt.from(130),
    });
    final purchase = targets.singleWhere((target) => target.entry.id == 'purchase');
    expect(purchase.entry.observation.merchantLabel, 'Sample purchase');
    expect(purchase.entry.observation.sourceDate, DateTime(2026, 1, 1));
    expect(fixture.snapshotReadTransactions, hasLength(5));
    expect(fixture.snapshotReadTransactions.toSet(), hasLength(1));
    expect(fixture.snapshotReadTransactions.first, isNotNull);
    expect(await repository.refundLinks(), hasLength(2));
  });

  test('refund target lookup requires a valid saved unlinked credit', () async {
    final fixture = _RefundDatabase();
    final repository = LedgerRepository(await fixture.open());
    fixture.add('expense', -1000, 'expense');
    fixture.add('already-linked', 100, 'refund');
    fixture.add('unreviewed', 100, 'refund', needsReview: true);
    fixture.add('undated', 100, 'refund', dated: false);
    fixture.add('negative', -100, 'refund');
    await repository.linkRefund(refundEntryId: 'already-linked', expenseEntryId: 'expense');

    for (final id in ['missing', 'expense', 'already-linked', 'unreviewed', 'undated', 'negative']) {
      await expectLater(repository.refundTargetsForEntry(id), throwsStateError, reason: id);
    }
  });

  test('partial refunds survive a new repository and cannot exceed expense', () async {
    final fixture = _RefundDatabase();
    final db = await fixture.open();
    fixture.add('expense', -1000, 'expense');
    fixture.add('one', 400, 'refund');
    fixture.add('two', 600, 'refund');
    fixture.add('extra', 1, 'refund');
    final repository = LedgerRepository(db);
    await repository.linkRefund(refundEntryId: 'one', expenseEntryId: 'expense');
    await repository.linkRefund(refundEntryId: 'two', expenseEntryId: 'expense');
    expect(await LedgerRepository(db).refundLinks(), unorderedEquals([
      (refundEntryId: 'one', expenseEntryId: 'expense', componentKind: null),
      (refundEntryId: 'two', expenseEntryId: 'expense', componentKind: null),
    ]));
    await expectLater(
      repository.linkRefund(refundEntryId: 'extra', expenseEntryId: 'expense'),
      throwsStateError,
    );
    expect(await repository.refundLinks(), hasLength(2));
  });

  test('rejects reuse of a refund and stale unlink without overwriting links', () async {
    final fixture = _RefundDatabase();
    final repository = LedgerRepository(await fixture.open());
    fixture.add('first', -1000, 'expense');
    fixture.add('second', -1000, 'expense');
    fixture.add('credit', 300, 'refund');
    await repository.linkRefund(refundEntryId: 'credit', expenseEntryId: 'first');
    await expectLater(
      repository.linkRefund(refundEntryId: 'credit', expenseEntryId: 'second'),
      throwsStateError,
    );
    await expectLater(
      repository.unlinkRefund(refundEntryId: 'credit', expenseEntryId: 'second'),
      throwsStateError,
    );
    expect(await repository.refundLinks(), [
      (refundEntryId: 'credit', expenseEntryId: 'first', componentKind: null),
    ]);
    await repository.unlinkRefund(refundEntryId: 'credit', expenseEntryId: 'first');
    expect(await repository.refundLinks(), isEmpty);
  });

  test('requires a positive reviewed dated refund of the same currency and scale', () async {
    final fixture = _RefundDatabase();
    final repository = LedgerRepository(await fixture.open());
    fixture.add('expense', -1000, 'expense');
    fixture.add('negative', -1, 'refund');
    fixture.add('unreviewed', 1, 'refund', needsReview: true);
    fixture.add('undated', 1, 'refund', dated: false);
    fixture.add('currency', 1, 'refund', currency: 'USD');
    fixture.add('scale', 1, 'refund', precision: 3);
    for (final id in ['negative', 'unreviewed', 'undated', 'currency', 'scale']) {
      await expectLater(
        repository.linkRefund(refundEntryId: id, expenseEntryId: 'expense'),
        throwsStateError,
        reason: id,
      );
    }
    expect(await repository.refundLinks(), isEmpty);
  });

  test('named fees are bounded by the evidenced component', () async {
    final fixture = _RefundDatabase();
    final repository = LedgerRepository(await fixture.open());
    fixture.add('payment', -1000, 'transfer');
    fixture.add('fee-refund', 75, 'refund');
    fixture.add('too-much', 26, 'refund');
    fixture.components.add({'entry_id': 'payment', 'kind': 'fee', 'minor_units': -100});
    await repository.linkRefund(
      refundEntryId: 'fee-refund', expenseEntryId: 'payment',
      componentKind: LedgerPaymentComponentKind.fee,
    );
    await expectLater(repository.linkRefund(
      refundEntryId: 'too-much', expenseEntryId: 'payment',
      componentKind: LedgerPaymentComponentKind.fee,
    ), throwsStateError);
    await expectLater(repository.linkRefund(
      refundEntryId: 'too-much', expenseEntryId: 'payment',
      componentKind: LedgerPaymentComponentKind.interest,
    ), throwsStateError);
    expect(await repository.refundLinks(), hasLength(1));
  });

  for (final deletedId in ['expense', 'credit']) {
    test('deleting $deletedId and undo restores its refund relationship', () async {
      final fixture = _RefundDatabase();
      final repository = LedgerRepository(await fixture.open());
      fixture.add('expense', -1000, 'expense');
      fixture.add('credit', 300, 'refund');
      await repository.linkRefund(refundEntryId: 'credit', expenseEntryId: 'expense');
      final snapshot = await repository.deleteEntry(
        id: deletedId,
        expected: (
          accountId: null,
          treatment: deletedId == 'expense'
              ? LedgerEntryTreatment.expense : LedgerEntryTreatment.refund,
          categoryId: null, needsReview: false, possibleDuplicate: false,
        ),
      );
      expect(await repository.refundLinks(), isEmpty);
      await repository.restoreDeletedEntry(snapshot);
      expect(await repository.refundLinks(), [
        (refundEntryId: 'credit', expenseEntryId: 'expense', componentKind: null),
      ]);
    });
  }

  test('undo rejects a changed surviving refund without restoring the expense', () async {
    final fixture = _RefundDatabase();
    final repository = LedgerRepository(await fixture.open());
    fixture.add('expense', -1000, 'expense');
    fixture.add('credit', 300, 'refund');
    await repository.linkRefund(refundEntryId: 'credit', expenseEntryId: 'expense');
    final snapshot = await repository.deleteEntry(
      id: 'expense',
      expected: (accountId: null, treatment: LedgerEntryTreatment.expense,
          categoryId: null, needsReview: false, possibleDuplicate: false),
    );
    fixture.entries['credit']!['selected_treatment'] = 'income';
    await expectLater(repository.restoreDeletedEntry(snapshot), throwsStateError);
    expect(fixture.entries.containsKey('expense'), isFalse);
    expect(await repository.refundLinks(), isEmpty);
  });

  test('linked refund amount correction is rejected by the update guard', () async {
    final fixture = _RefundDatabase();
    final repository = LedgerRepository(await fixture.open());
    fixture.add('expense', -1000, 'expense');
    fixture.add('credit', 300, 'refund');
    await repository.linkRefund(refundEntryId: 'credit', expenseEntryId: 'expense');
    const selection = (accountId: null, treatment: LedgerEntryTreatment.refund,
        categoryId: null, needsReview: false, possibleDuplicate: false);
    await expectLater(repository.updateSelections(
      id: 'credit', expected: selection, updated: selection,
      expectedCorrections: (amount: null, reportDate: null),
      updatedCorrections: (amount: MinorUnitMoney(
        minorUnits: 400, currencyCode: 'INR', currencyPrecision: 2,
      ), reportDate: null),
    ), throwsStateError);
    expect(fixture.lastUpdateSql, contains('FROM ledger_refund_links'));
    expect(fixture.entries['credit']!['confirmed_amount_minor_units'], isNull);
    expect(await repository.refundLinks(), hasLength(1));
  });

  for (final candidateId in ['expense', 'credit']) {
    test('linked $candidateId cannot become a new duplicate candidate', () async {
      final fixture = _RefundDatabase();
      final repository = LedgerRepository(await fixture.open());
      fixture.add('expense', -1000, 'expense');
      fixture.add('credit', 300, 'refund');
      fixture.add('other', -1000, 'expense');
      await repository.linkRefund(refundEntryId: 'credit', expenseEntryId: 'expense');
      await expectLater(repository.recordDuplicateCandidate(
        candidateEntryId: candidateId, originalEntryId: 'other',
      ), throwsStateError);
      expect(await repository.duplicateCandidates(), isEmpty);
      expect(await repository.refundLinks(), [
        (refundEntryId: 'credit', expenseEntryId: 'expense', componentKind: null),
      ]);
    });

    test('linked $candidateId cannot reopen a keep-both review', () async {
      final fixture = _RefundDatabase();
      final repository = LedgerRepository(await fixture.open());
      fixture.add('expense', -1000, 'expense');
      fixture.add('credit', 300, 'refund');
      fixture.add('other', -1000, 'expense');
      fixture.duplicates.add({'candidate_entry_id': candidateId,
        'original_entry_id': 'other', 'decision': 'keepBoth'});
      await repository.linkRefund(refundEntryId: 'credit', expenseEntryId: 'expense');
      await expectLater(repository.reopenDuplicateCandidate(
        candidateEntryId: candidateId, originalEntryId: 'other',
        decision: DuplicateReviewDecision.keepBoth,
      ), throwsStateError);
      expect((await repository.duplicateCandidates()).single.decision,
          DuplicateReviewDecision.keepBoth);
      expect(await repository.refundLinks(), hasLength(1));
    });
  }

  test('a linked entry can be the original of another duplicate candidate', () async {
    final fixture = _RefundDatabase();
    final repository = LedgerRepository(await fixture.open());
    fixture.add('expense', -1000, 'expense');
    fixture.add('credit', 300, 'refund');
    fixture.add('other', -1000, 'expense');
    await repository.linkRefund(refundEntryId: 'credit', expenseEntryId: 'expense');
    await repository.recordDuplicateCandidate(candidateEntryId: 'other', originalEntryId: 'expense');
    expect((await repository.duplicateCandidates()).single.originalEntryId, 'expense');
    expect(await repository.refundLinks(), hasLength(1));
  });

  test('undo rejects restoring a duplicate review after its candidate is linked', () async {
    final fixture = _RefundDatabase();
    final repository = LedgerRepository(await fixture.open());
    fixture.add('expense', -1000, 'expense');
    fixture.add('credit', 300, 'refund');
    fixture.add('original', -1000, 'expense');
    fixture.duplicates.add({'candidate_entry_id': 'expense',
      'original_entry_id': 'original', 'decision': 'duplicate'});
    final snapshot = await repository.deleteEntry(
      id: 'original', expected: (accountId: null,
        treatment: LedgerEntryTreatment.expense, categoryId: null,
        needsReview: false, possibleDuplicate: false),
    );
    await repository.linkRefund(refundEntryId: 'credit', expenseEntryId: 'expense');
    await expectLater(repository.restoreDeletedEntry(snapshot), throwsStateError);
    expect(fixture.entries.containsKey('original'), isFalse);
    expect(await repository.duplicateCandidates(), isEmpty);
    expect(await repository.refundLinks(), hasLength(1));
  });

  for (final endpoint in ['expense', 'credit']) {
    test('a whole-expense refund prevents linking $endpoint as a transfer', () async {
      final fixture = _RefundDatabase();
      final repository = LedgerRepository(await fixture.open());
      fixture.add('expense', -1000, 'expense');
      fixture.add('credit', 300, 'refund');
      fixture.add('other', endpoint == 'expense' ? 1000 : -300, 'transfer');
      await repository.linkRefund(refundEntryId: 'credit', expenseEntryId: 'expense');
      await expectLater(repository.linkTransfer(
        outgoingEntryId: endpoint == 'expense' ? endpoint : 'other',
        incomingEntryId: endpoint == 'credit' ? endpoint : 'other',
      ), throwsStateError);
      expect(await repository.transferLinks(), isEmpty);
      expect(await repository.refundLinks(), [
        (refundEntryId: 'credit', expenseEntryId: 'expense', componentKind: null),
      ]);
    });

    test('an existing transfer prevents a whole-expense refund involving $endpoint', () async {
      final fixture = _RefundDatabase();
      final repository = LedgerRepository(await fixture.open());
      fixture.add('expense', -1000, 'expense');
      fixture.add('credit', 300, 'refund');
      fixture.add('other', endpoint == 'expense' ? 1000 : -300, 'transfer');
      final outgoing = endpoint == 'expense' ? endpoint : 'other';
      final incoming = endpoint == 'credit' ? endpoint : 'other';
      await repository.linkTransfer(outgoingEntryId: outgoing, incomingEntryId: incoming);
      await expectLater(repository.linkRefund(refundEntryId: 'credit', expenseEntryId: 'expense'), throwsStateError);
      expect(await repository.refundLinks(), isEmpty);
      expect(await repository.transferLinks(), [(outgoingEntryId: outgoing, incomingEntryId: incoming)]);
    });
  }

  for (final kind in [LedgerPaymentComponentKind.fee, LedgerPaymentComponentKind.interest]) {
    test('named ${kind.name} refund permits its payment to be linked as transfer', () async {
      final fixture = _RefundDatabase();
      final repository = LedgerRepository(await fixture.open());
      fixture.add('payment', -1000, 'transfer');
      fixture.add('incoming', 900, 'transfer');
      fixture.add('credit', 75, 'refund');
      fixture.components.add({'entry_id': 'payment', 'kind': kind.name, 'minor_units': -100});
      await repository.linkRefund(refundEntryId: 'credit', expenseEntryId: 'payment', componentKind: kind);
      await repository.linkTransfer(outgoingEntryId: 'payment', incomingEntryId: 'incoming');
      expect(await repository.refundLinks(), hasLength(1));
      expect(await repository.transferLinks(), [(outgoingEntryId: 'payment', incomingEntryId: 'incoming')]);
    });
  }

  test('undo does not restore a transfer after its remaining leg gains a whole refund', () async {
    final fixture = _RefundDatabase();
    final repository = LedgerRepository(await fixture.open());
    fixture.add('expense', -1000, 'expense');
    fixture.add('incoming', 1000, 'transfer');
    fixture.add('credit', 300, 'refund');
    await repository.linkTransfer(outgoingEntryId: 'expense', incomingEntryId: 'incoming');
    final snapshot = await repository.deleteEntry(id: 'incoming', expected: (
      accountId: null, treatment: LedgerEntryTreatment.transfer,
      categoryId: null, needsReview: false, possibleDuplicate: false,
    ));
    await repository.linkRefund(refundEntryId: 'credit', expenseEntryId: 'expense');
    await expectLater(repository.restoreDeletedEntry(snapshot), throwsStateError);
    expect(fixture.entries.containsKey('incoming'), isFalse);
    expect(await repository.transferLinks(), isEmpty);
    expect(await repository.refundLinks(), hasLength(1));
  });
}

class _RefundDatabase {
  final entries = <String, Map<String, Object?>>{};
  final links = <Map<String, Object?>>[];
  final components = <Map<String, Object?>>[];
  final duplicates = <Map<String, Object?>>[];
  final transfers = <Map<String, Object?>>[];
  final snapshotReadTransactions = <Object?>[];
  int? transaction;
  int nextTransaction = 0;
  String? lastUpdateSql;
  Map<String, Map<String, Object?>>? savedEntries;
  List<Map<String, Object?>>? savedLinks;
  List<Map<String, Object?>>? savedDuplicates;
  List<Map<String, Object?>>? savedTransfers;

  void add(String id, int amount, String treatment, {
    bool needsReview = false, bool dated = true,
    String currency = 'INR', int precision = 2,
  }) {
    entries[id] = {
      'id': id, 'source': 'manual', 'minor_units': amount,
      'currency_code': currency, 'currency_precision': precision,
      'source_date': dated ? '2026-01-01' : null,
      'source_date_precision': dated ? 'calendarDate' : null,
      'selected_treatment': treatment, 'needs_review': needsReview ? 1 : 0,
      'possible_duplicate': 0,
    };
  }

  Future<Database> open() async {
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, handle);
    final db = await openDatabase('/sample/refund-test.db');
    addTearDown(() async {
      await db.close();
      messenger.setMockMethodCallHandler(channel, null);
      databaseFactory = previousFactory;
    });
    return db;
  }

  Future<Object?> handle(MethodCall call) async {
    final args = call.arguments as Map<Object?, Object?>;
    final sql = args['sql'] as String? ?? '';
    final values = args['arguments'] as List? ?? const [];
    switch (call.method) {
      case 'openDatabase': return {'id': 1};
      case 'closeDatabase': return null;
      case 'execute':
        if (sql.startsWith('BEGIN')) {
          expect(transaction, isNull);
          savedEntries = entries.map((key, value) => MapEntry(key, Map.of(value)));
          savedLinks = links.map(Map<String, Object?>.of).toList();
          savedDuplicates = duplicates.map(Map<String, Object?>.of).toList();
          savedTransfers = transfers.map(Map<String, Object?>.of).toList();
          return {'transactionId': transaction = ++nextTransaction};
        }
        expect(sql, anyOf('COMMIT', 'ROLLBACK'));
        if (sql == 'ROLLBACK') {
          entries..clear()..addAll(savedEntries!);
          links..clear()..addAll(savedLinks!);
          duplicates..clear()..addAll(savedDuplicates!);
          transfers..clear()..addAll(savedTransfers!);
        }
        transaction = null;
        return null;
      case 'query':
        if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
        snapshotReadTransactions.add(args['transactionId']);
        if (sql.contains('FROM ledger_payment_components AS component')) {
          return [
            for (final row in components)
              {
                ...row,
                'effective_minor_units': entries[row['entry_id']]!['minor_units'],
                'effective_currency_code': entries[row['entry_id']]!['currency_code'],
                'effective_currency_precision': entries[row['entry_id']]!['currency_precision'],
              },
          ];
        }
        if (sql.contains('FROM ledger_entries')) {
          if (values.isEmpty) return entries.values.toList();
          return [for (final id in values) if (entries.containsKey(id)) entries[id]!];
        }
        if (sql.contains('FROM ledger_duplicate_reviews')) {
          return duplicates.where((row) {
            if (values.isEmpty) return true;
            if (sql.contains(' OR ')) return row['candidate_entry_id'] == values[0] || row['original_entry_id'] == values[1];
            return row['candidate_entry_id'] == values[0];
          }).map(Map<String, Object?>.of).toList();
        }
        if (sql.contains('FROM ledger_transfers')) {
          return transfers.where((row) => values.isEmpty ||
              row['outgoing_entry_id'] == values[0] || row['incoming_entry_id'] == values[1])
              .map(Map<String, Object?>.of).toList();
        }
        if (sql.contains('FROM ledger_payment_components')) {
          return components.where((row) => row['entry_id'] == values.first).toList();
        }
        if (sql.contains('FROM ledger_refund_links')) {
          return links.where((row) {
            if (values.isEmpty) return true;
            if (sql.contains('refund_entry_id = ? OR expense_entry_id = ?')) {
              return row['refund_entry_id'] == values[0] || row['expense_entry_id'] == values[1];
            }
            if (sql.contains('refund_entry_id = ?')) return row['refund_entry_id'] == values[0];
            if (sql.contains('expense_entry_id = ?')) {
              return row['expense_entry_id'] == values[0] &&
                  (sql.contains('component_kind IS NULL') ? row['component_kind'] == null :
                    values.length < 2 || row['component_kind'] == values[1]);
            }
            throw StateError('Unexpected link query: $sql');
          }).map(Map<String, Object?>.of).toList();
        }
      case 'insert':
        if (sql.contains('INTO ledger_transfers')) {
          transfers.add(_insertedRow(sql, values));
          return 1;
        }
        if (sql.contains('INTO ledger_duplicate_reviews')) {
          duplicates.add(_insertedRow(sql, values));
          return 1;
        }
        if (sql.contains('INTO ledger_entries')) {
          final row = _insertedRow(sql, values);
          entries[row['id'] as String] = row;
          return 1;
        }
        if (sql.contains('INTO ledger_refund_links')) {
          expect(transaction, isNotNull);
          links.add(_insertedRow(sql, values));
          return 1;
        }
      case 'update':
        if (sql.startsWith('UPDATE ledger_duplicate_reviews')) {
          final matches = duplicates.where((row) => row['candidate_entry_id'] == values[0] &&
              row['original_entry_id'] == values[1] && row['decision'] == values[2]).toList();
          for (final row in matches) { row['decision'] = null; }
          return matches.length;
        }
        if (sql.startsWith('UPDATE ledger_entries')) {
          lastUpdateSql = sql;
          if (sql.contains('FROM ledger_refund_links') && links.isNotEmpty) return 0;
          throw StateError('Unexpected entry update: $sql');
        }
        if (sql.startsWith('DELETE FROM ledger_duplicate_reviews')) {
          final before = duplicates.length;
          duplicates.removeWhere((row) => row['candidate_entry_id'] == values[0] ||
              row['original_entry_id'] == values[1]);
          return before - duplicates.length;
        }
        if (sql.startsWith('DELETE FROM ledger_transfers')) {
          final before = transfers.length;
          transfers.removeWhere((row) => row['outgoing_entry_id'] == values[0] ||
              row['incoming_entry_id'] == values[1]);
          return before - transfers.length;
        }
        if (sql.startsWith('DELETE FROM ledger_entries')) {
          final removed = entries.remove(values[0]);
          links.removeWhere((row) => row['refund_entry_id'] == values[0] ||
              row['expense_entry_id'] == values[0]);
          return removed == null ? 0 : 1;
        }
        if (sql.startsWith('DELETE FROM ledger_refund_links')) {
          final before = links.length;
          links.removeWhere((row) => sql.contains(' OR ')
              ? row['refund_entry_id'] == values[0] || row['expense_entry_id'] == values[1]
              : row['refund_entry_id'] == values[0] &&
              row['expense_entry_id'] == values[1] &&
              (sql.contains('component_kind IS NULL') ? row['component_kind'] == null :
                values.length > 2 && row['component_kind'] == values[2]));
          return before - links.length;
        }
    }
    throw StateError('Unexpected database operation: ${call.method} $sql');
  }
}

Map<String, Object?> _insertedRow(String sql, List values) {
  final match = RegExp(r'\(([^)]+)\)\s*VALUES\s*\(([^)]+)\)',
      caseSensitive: false).firstMatch(sql);
  if (match == null) throw StateError('Unexpected insert: $sql');
  final columns = match.group(1)!.split(',').map((column) => column.trim()).toList();
  final placeholders = match.group(2)!.split(',').map((value) => value.trim()).toList();
  if (columns.length != placeholders.length) throw StateError('Invalid insert: $sql');
  var index = 0;
  final row = <String, Object?>{};
  for (var i = 0; i < columns.length; i++) {
    if (placeholders[i] == '?') {
      row[columns[i]] = values[index++];
    } else if (placeholders[i].toUpperCase() == 'NULL') {
      row[columns[i]] = null;
    } else {
      throw StateError('Unexpected insert value: ${placeholders[i]}');
    }
  }
  if (index != values.length) throw StateError('Unexpected insert arguments: $sql');
  return row;
}
