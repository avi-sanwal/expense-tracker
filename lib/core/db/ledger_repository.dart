import 'package:sqflite/sqflite.dart';

import '../../models/account_identity.dart';
import '../../models/ledger_entry.dart';
import '../../models/ledger_category_rule.dart';
import '../../models/ledger_payment_split.dart';
import '../../modules/categories/built_in_category_catalog.dart';
import '../local_id.dart';
import '../privacy/metadata.dart';

enum DuplicateReviewDecision { duplicate, keepBoth }

class CustomCategoryInUse implements Exception {
  const CustomCategoryInUse();
}

typedef DuplicateReview = ({
  String candidateEntryId,
  String originalEntryId,
  DuplicateReviewDecision? decision,
});

typedef TransferLink = ({String outgoingEntryId, String incomingEntryId});
typedef RefundLink = ({
  String refundEntryId,
  String expenseEntryId,
  LedgerPaymentComponentKind? componentKind,
});
typedef RefundTarget = ({
  LedgerEntry entry,
  LedgerPaymentComponentKind? componentKind,
  BigInt remainingMinorUnits,
});

typedef LedgerCategory = ({
  String id,
  String name,
  String primaryLabel,
  String? reportingLabelOverride,
  bool isBuiltIn,
});

typedef LedgerSelections = ({
  String? accountId,
  LedgerEntryTreatment? treatment,
  String? categoryId,
  bool needsReview,
  bool possibleDuplicate,
});

typedef LedgerCorrections = ({DateTime? reportDate, MinorUnitMoney? amount});

Map<String, Object?> _correctionValues(LedgerCorrections corrections) => {
  'confirmed_amount_minor_units': corrections.amount?.minorUnits,
  'confirmed_currency_code': corrections.amount?.currencyCode,
  'confirmed_currency_precision': corrections.amount?.currencyPrecision,
  'confirmed_report_date': corrections.reportDate == null
      ? null : _calendarDate(corrections.reportDate!),
};

/// An opaque snapshot returned by deletion and accepted by undo.
class DeletedLedgerEntry {
  DeletedLedgerEntry._(
    this._entry,
    this._duplicates,
    this._transfers,
    this._paymentComponents,
    this._refundLinks,
    this._peers,
  );

  final Map<String, Object?> _entry;
  final List<Map<String, Object?>> _duplicates;
  final List<Map<String, Object?>> _transfers;
  final List<Map<String, Object?>> _paymentComponents;
  final List<RefundLink> _refundLinks;
  final Map<String, _PeerState> _peers;
}

typedef _PeerState = ({String? accountId, String? treatment, bool checkTreatment});

Future<_PeerState> _peerState(DatabaseExecutor db, String id, bool checkTreatment) async {
  final rows = await db.query('ledger_entries', where: 'id = ?', whereArgs: [id]);
  if (rows.length != 1) throw StateError('Linked ledger entry has changed.');
  return (
    accountId: rows.single['selected_account_id'] as String?,
    treatment: rows.single['selected_treatment'] as String?,
    checkTreatment: checkTreatment,
  );
}

/// Seeds canonical catalog fields using the caller's existing executor.
Future<void> seedLedgerCategories(
  DatabaseExecutor executor,
  BuiltInCategoryCatalog catalog,
) async {
  for (final category in catalog.categories) {
    final updated = await executor.update(
      'ledger_categories',
      {'name': category.primaryName, 'primary_label': category.primaryLabel},
      where: 'id = ? AND is_builtin = 1',
      whereArgs: [category.uuid],
    );
    if (updated == 0) {
      await executor.insert('ledger_categories', {
        'id': category.uuid,
        'name': category.primaryName,
        'primary_label': category.primaryLabel,
        'is_builtin': 1,
      });
    }
  }
}

Future<void> createLedgerSchema(DatabaseExecutor db) async {
  await db.execute('''CREATE TABLE ledger_categories (
    id TEXT PRIMARY KEY NOT NULL,
    name TEXT NOT NULL,
    primary_label TEXT NOT NULL,
    is_builtin INTEGER NOT NULL DEFAULT 1 CHECK(is_builtin IN (0, 1)),
    reporting_label_override TEXT
  )''');
  await db.execute('''CREATE TABLE ledger_accounts (
    id TEXT PRIMARY KEY NOT NULL,
    type TEXT NOT NULL,
    currency TEXT NOT NULL,
    institution TEXT,
    alias TEXT,
    suffix TEXT CHECK(suffix IS NULL OR (length(suffix) = 4 AND suffix NOT GLOB '*[^0-9]*'))
  )''');
  await db.execute('''CREATE TABLE ledger_category_rules (
    normalized_key TEXT NOT NULL,
    account_id TEXT REFERENCES ledger_accounts(id),
    category_id TEXT NOT NULL REFERENCES ledger_categories(id),
    origin TEXT NOT NULL CHECK(origin IN ('userWritten', 'userVerified'))
  )''');
  await db.execute('''CREATE UNIQUE INDEX ledger_category_rules_global
    ON ledger_category_rules(normalized_key) WHERE account_id IS NULL''');
  await db.execute('''CREATE UNIQUE INDEX ledger_category_rules_account
    ON ledger_category_rules(normalized_key, account_id) WHERE account_id IS NOT NULL''');
  await db.execute('''CREATE TABLE ledger_instruments (
    id TEXT PRIMARY KEY NOT NULL,
    account_id TEXT NOT NULL REFERENCES ledger_accounts(id),
    kind TEXT NOT NULL,
    institution TEXT,
    alias TEXT,
    suffix TEXT CHECK(suffix IS NULL OR (length(suffix) = 4 AND suffix NOT GLOB '*[^0-9]*'))
  )''');
  await db.execute('''CREATE TABLE ledger_entries (
    id TEXT PRIMARY KEY NOT NULL,
    minor_units INTEGER,
    currency_code TEXT,
    currency_precision INTEGER,
    source_date TEXT,
    source_date_precision TEXT,
    source_civil_date TEXT,
    source TEXT NOT NULL,
    source_reference TEXT,
    source_reference_kind TEXT,
    captured_at TEXT,
    merchant_label TEXT,
    needs_review INTEGER NOT NULL DEFAULT 0 CHECK(needs_review IN (0, 1)),
    possible_duplicate INTEGER NOT NULL DEFAULT 0 CHECK(possible_duplicate IN (0, 1)),
    selected_account_id TEXT REFERENCES ledger_accounts(id),
    confirmed_savings_counterparty_id TEXT REFERENCES ledger_accounts(id),
    selected_treatment TEXT,
    selected_category_id TEXT REFERENCES ledger_categories(id),
    automatic_category_id TEXT REFERENCES ledger_categories(id),
    category_override INTEGER NOT NULL DEFAULT 0 CHECK(category_override IN (0, 1)),
    category_needs_review INTEGER NOT NULL DEFAULT 0 CHECK(category_needs_review IN (0, 1)),
    confirmed_amount_minor_units INTEGER,
    confirmed_currency_code TEXT,
    confirmed_currency_precision INTEGER,
    confirmed_report_date TEXT,
    CHECK(category_override = 1 OR selected_category_id IS NULL),
    CHECK(category_needs_review = 0 OR
      (selected_treatment IS 'expense' AND category_override = 0)),
    CHECK((minor_units IS NULL AND currency_code IS NULL AND currency_precision IS NULL)
      OR (minor_units IS NOT NULL AND currency_code IS NOT NULL AND currency_precision IS NOT NULL
        AND currency_precision BETWEEN 0 AND 4)),
    CHECK((confirmed_amount_minor_units IS NULL AND confirmed_currency_code IS NULL AND confirmed_currency_precision IS NULL)
      OR (confirmed_amount_minor_units IS NOT NULL AND confirmed_currency_code IS NOT NULL
        AND confirmed_currency_precision IS NOT NULL AND confirmed_currency_precision BETWEEN 0 AND 4)),
    CHECK((source_date IS NULL AND source_date_precision IS NULL)
      OR (source_date IS NOT NULL AND source_date_precision IS NOT NULL
        AND source_date_precision IN ('calendarDate', 'instant'))),
    CHECK(source_civil_date IS NULL OR source_date_precision IS 'instant'),
    CHECK(source_reference_kind IS NULL OR
      (source_reference_kind = 'impsRrn' AND source = 'statement' AND
       source_reference IS NOT NULL AND length(source_reference) = 12 AND
       source_reference NOT GLOB '*[^0-9]*'))
  )''');
  await db.execute('''CREATE TABLE ledger_payment_components (
    entry_id TEXT NOT NULL REFERENCES ledger_entries(id) ON DELETE CASCADE,
    kind TEXT NOT NULL CHECK(kind IN ('principal', 'interest', 'fee')),
    minor_units INTEGER NOT NULL
      CHECK(typeof(minor_units) = 'integer' AND minor_units <> 0),
    PRIMARY KEY (entry_id, kind)
  )''');
  await db.execute('''CREATE TABLE ledger_refund_links (
    refund_entry_id TEXT PRIMARY KEY NOT NULL REFERENCES ledger_entries(id) ON DELETE CASCADE,
    expense_entry_id TEXT NOT NULL REFERENCES ledger_entries(id) ON DELETE CASCADE,
    component_kind TEXT CHECK(component_kind IN ('interest', 'fee')),
    CHECK(refund_entry_id <> expense_entry_id)
  )''');
  await db.execute('''CREATE INDEX ledger_refund_targets
    ON ledger_refund_links(expense_entry_id, component_kind)
  ''');
  await db.execute('''CREATE TABLE ledger_duplicate_reviews (
    candidate_entry_id TEXT PRIMARY KEY NOT NULL REFERENCES ledger_entries(id),
    original_entry_id TEXT NOT NULL REFERENCES ledger_entries(id),
    decision TEXT CHECK(decision IN ('duplicate', 'keepBoth')),
    CHECK(candidate_entry_id <> original_entry_id)
  )''');
  await db.execute('''CREATE TABLE ledger_transfers (
    outgoing_entry_id TEXT PRIMARY KEY NOT NULL REFERENCES ledger_entries(id),
    incoming_entry_id TEXT UNIQUE NOT NULL REFERENCES ledger_entries(id),
    CHECK(outgoing_entry_id <> incoming_entry_id)
  )''');
  await db.execute('''CREATE TRIGGER ledger_transfer_distinct_legs
    BEFORE INSERT ON ledger_transfers
    WHEN EXISTS (
      SELECT 1 FROM ledger_transfers
      WHERE outgoing_entry_id = NEW.incoming_entry_id
         OR incoming_entry_id = NEW.outgoing_entry_id
    )
    BEGIN
      SELECT RAISE(ABORT, 'Entry already belongs to a transfer');
    END''');
  await db.execute('''CREATE TRIGGER ledger_transfer_immutable_legs
    BEFORE UPDATE ON ledger_transfers
    BEGIN
      SELECT RAISE(ABORT, 'Unlink the transfer before changing its entries');
    END''');
}

/// Persistence for the new ledger. Callers provide the app's existing connection.
class LedgerRepository {
  LedgerRepository(Database db) : _db = db;

  /// Use only within the callback that owns [transaction]. Propagate failures
  /// so the owner rolls back all operations in that transaction.
  LedgerRepository.inTransaction(Transaction transaction) : _db = transaction;

  LedgerRepository._(this._db);

  final DatabaseExecutor _db;

  Future<T> _atomic<T>(Future<T> Function(DatabaseExecutor) operation) async {
    final executor = _db;
    if (executor is Database) return executor.transaction(operation);
    return operation(executor);
  }

  Future<LedgerPaymentSplit?> paymentSplitForEntry(String entryId) =>
      _atomic((transaction) async {
        final rows = await _paymentComponentRows(transaction, entryId);
        if (rows.isEmpty) return null;
        final amount = await _effectivePaymentAmount(transaction, entryId);
        return LedgerPaymentSplit(
          observedAmount: amount,
          components: _paymentComponents(rows, amount),
        );
      });

  Future<Map<String, LedgerPaymentSplit>> paymentSplitsByEntryId() async {
    final rows = await _db.rawQuery('''
      SELECT component.entry_id, component.kind, component.minor_units,
        COALESCE(entry.confirmed_amount_minor_units, entry.minor_units)
          AS effective_minor_units,
        CASE WHEN entry.confirmed_amount_minor_units IS NOT NULL
          THEN entry.confirmed_currency_code ELSE entry.currency_code
        END AS effective_currency_code,
        CASE WHEN entry.confirmed_amount_minor_units IS NOT NULL
          THEN entry.confirmed_currency_precision ELSE entry.currency_precision
        END AS effective_currency_precision
      FROM ledger_payment_components AS component
      LEFT JOIN ledger_entries AS entry ON entry.id = component.entry_id
    ''');
    final rowsByEntry = <String, List<Map<String, Object?>>>{};
    for (final row in rows) {
      rowsByEntry.putIfAbsent(row['entry_id'] as String, () => []).add(row);
    }
    final splits = <String, LedgerPaymentSplit>{};
    for (final entry in rowsByEntry.entries) {
      final first = entry.value.first;
      final units = first['effective_minor_units'] as int?;
      final currency = first['effective_currency_code'] as String?;
      final precision = first['effective_currency_precision'] as int?;
      if (units == null || currency == null || precision == null) {
        throw StateError('Ledger entry has no payment amount.');
      }
      final amount = MinorUnitMoney(
        minorUnits: units,
        currencyCode: currency,
        currencyPrecision: precision,
      );
      splits[entry.key] = LedgerPaymentSplit(
        observedAmount: amount,
        components: _paymentComponents(entry.value, amount),
      );
    }
    return Map.unmodifiable(splits);
  }

  Future<void> replacePaymentSplit({
    required String entryId,
    required MinorUnitMoney expectedAmount,
    required List<LedgerPaymentComponent> expectedComponents,
    required List<LedgerPaymentComponent> components,
  }) {
    final expectedByKind = {
      for (final component in expectedComponents)
        component.kind: _moneyValue(component.amount),
    };
    final expectedCount = expectedComponents.length;
    final replacement = List<LedgerPaymentComponent>.of(components);
    return _atomic((transaction) async {
      final amount = await _effectivePaymentAmount(transaction, entryId);
      if (_moneyValue(amount) != _moneyValue(expectedAmount)) {
        throw StateError('Ledger payment amount has changed.');
      }
      final rows = await _paymentComponentRows(transaction, entryId);
      final current = _paymentComponents(rows, amount);
      if (expectedByKind.length != expectedCount ||
          current.length != expectedCount ||
          current.any(
            (component) =>
                expectedByKind[component.kind] != _moneyValue(component.amount),
          )) {
        throw StateError('Ledger payment components have changed.');
      }
      final split = LedgerPaymentSplit(
        observedAmount: amount,
        components: replacement,
      );
      final refundLinks = await _refundLinksForEntry(transaction, entryId);
      if (split.components.isNotEmpty &&
          refundLinks.any((link) => link.refundEntryId == entryId)) {
        throw StateError('Unlink the refund before adding payment components.');
      }
      final refundedKinds = {
        for (final link in refundLinks)
          if (link.expenseEntryId == entryId) link.componentKind,
      };
      for (final kind in refundedKinds) {
        final capacity = _refundCapacity(amount, split.components, kind);
        if (capacity == null) {
          throw StateError('The selected expense or payment charge is not available.');
        }
        final allocated = await _allocatedRefundUnits(transaction, entryId, kind);
        if (allocated > capacity) {
          throw StateError('Payment components would invalidate a linked refund.');
        }
      }
      if (rows.isNotEmpty) {
        await transaction.delete(
          'ledger_payment_components',
          where: 'entry_id = ?',
          whereArgs: [entryId],
        );
      }
      for (final component in split.components) {
        await transaction.insert('ledger_payment_components', {
          'entry_id': entryId,
          'kind': component.kind.name,
          'minor_units': component.amount.minorUnits,
        });
      }
    });
  }

  Future<void> updateSelections({
    required String id,
    required LedgerSelections expected,
    required LedgerSelections updated,
    LedgerCorrections? expectedCorrections,
    LedgerCorrections? updatedCorrections,
    bool? expectedCategoryOverride,
    bool? updatedCategoryOverride,
    ({String? categoryId})? expectedAutomaticCategory,
    bool? expectedCategoryNeedsReview,
    bool resolveCategoryReview = false,
  }) async {
    if (resolveCategoryReview && expectedCategoryNeedsReview == null) {
      throw ArgumentError('Resolving category review requires its expected state.');
    }
    if ((expectedCorrections == null) != (updatedCorrections == null)) {
      throw ArgumentError('Expected and updated corrections must be supplied together.');
    }
    if ((expectedCategoryOverride == null) != (updatedCategoryOverride == null)) {
      throw ArgumentError('Expected and updated category overrides must be supplied together.');
    }
    if (updatedCategoryOverride == false && updated.categoryId != null) {
      throw ArgumentError('A disabled override cannot select a category.');
    }
    final expectedValues = expectedCorrections == null
        ? <String, Object?>{} : _correctionValues(expectedCorrections);
    final correctionWhere = expectedValues.entries.map((entry) =>
        ' AND ${entry.key} ${entry.value == null ? 'IS NULL' : '= ?'}').join();
    final changesTransferEvidence = expected.accountId != updated.accountId ||
        expected.treatment != updated.treatment;
    final changesAccount = expected.accountId != updated.accountId;
    final updatedAmount = updatedCorrections?.amount;
    final changesConfirmedAmount =
        _moneyValue(expectedCorrections?.amount) != _moneyValue(updatedAmount);
    final sameEffectiveAmount = '''
      ${updatedAmount == null ? 'minor_units' : '?'} IS COALESCE(confirmed_amount_minor_units, minor_units)
      AND ${updatedAmount == null ? 'currency_code' : '?'} IS COALESCE(confirmed_currency_code, currency_code)
      AND ${updatedAmount == null ? 'currency_precision' : '?'} IS COALESCE(confirmed_currency_precision, currency_precision)''';
    const noRefundLinks = '''NOT EXISTS (
      SELECT 1 FROM ledger_refund_links
      WHERE refund_entry_id = ledger_entries.id OR expense_entry_id = ledger_entries.id
    )''';
    final unchangedPaymentAmount = '''
      AND ((NOT EXISTS (
        SELECT 1 FROM ledger_payment_components WHERE entry_id = ledger_entries.id
      ) AND $noRefundLinks) OR ($sameEffectiveAmount))''';
    final changesRefundStatus = expected.treatment != updated.treatment ||
        (!expected.needsReview && updated.needsReview) ||
        (!expected.possibleDuplicate && updated.possibleDuplicate);
    final clearsConfirmedDate = expectedCorrections?.reportDate != null &&
        updatedCorrections?.reportDate == null;
    final changesSavingsDate = expectedCorrections != null &&
        _calendarDateOrNull(expectedCorrections.reportDate) !=
            _calendarDateOrNull(updatedCorrections!.reportDate);
    final changesSavingsEvidence = changesTransferEvidence || changesRefundStatus ||
        changesConfirmedAmount || changesSavingsDate;
    final changed = await _db.update('ledger_entries', {
      'selected_account_id': updated.accountId,
      'selected_treatment': updated.treatment?.name,
      'selected_category_id': updated.categoryId,
      if (updatedCategoryOverride != null)
        'category_override': updatedCategoryOverride ? 1 : 0
      else if (expected.categoryId != updated.categoryId)
        'category_override': 1,
      'needs_review': updated.needsReview ? 1 : 0,
      'possible_duplicate': updated.possibleDuplicate ? 1 : 0,
      if (resolveCategoryReview || (expected.treatment != updated.treatment &&
          updated.treatment != LedgerEntryTreatment.expense)) 'category_needs_review': 0,
      if (updatedCorrections != null) ..._correctionValues(updatedCorrections),
    }, where: 'id = ? AND selected_account_id ${expected.accountId == null ? 'IS NULL' : '= ?'} '
        'AND selected_treatment ${expected.treatment == null ? 'IS NULL' : '= ?'} '
        'AND selected_category_id ${expected.categoryId == null ? 'IS NULL' : '= ?'} '
        'AND needs_review = ? AND possible_duplicate = ?'
        '${expectedCategoryOverride == null ? '' : ' AND category_override = ?'}$correctionWhere'
        '${expectedCategoryNeedsReview == null ? '' : ' AND category_needs_review = ?'}'
        '${expectedAutomaticCategory == null ? '' : expectedAutomaticCategory.categoryId == null ? ' AND automatic_category_id IS NULL' : ' AND automatic_category_id = ?'}'
        '${changesConfirmedAmount ? unchangedPaymentAmount : ''}'
        '${changesRefundStatus ? ' AND $noRefundLinks' : ''}'
        '${clearsConfirmedDate ? ' AND (source_date IS NOT NULL OR $noRefundLinks)' : ''}'
        '${changesSavingsEvidence ? ' AND confirmed_savings_counterparty_id IS NULL' : ''}'
        '${changesTransferEvidence ? ' AND NOT EXISTS (SELECT 1 FROM ledger_transfers WHERE outgoing_entry_id = ? OR incoming_entry_id = ?)' : ''}'
        '${changesAccount ? " AND NOT EXISTS (SELECT 1 FROM ledger_duplicate_reviews WHERE (candidate_entry_id = ? OR original_entry_id = ?) AND (decision IS NULL OR decision = 'duplicate'))" : ''}',
        whereArgs: [id, if (expected.accountId != null) expected.accountId,
          if (expected.treatment != null) expected.treatment!.name,
          if (expected.categoryId != null) expected.categoryId,
          expected.needsReview ? 1 : 0,
          expected.possibleDuplicate ? 1 : 0,
          if (expectedCategoryOverride != null) expectedCategoryOverride ? 1 : 0,
          ...expectedValues.values.where((value) => value != null),
          if (expectedCategoryNeedsReview != null) expectedCategoryNeedsReview ? 1 : 0,
          if (expectedAutomaticCategory?.categoryId != null) expectedAutomaticCategory!.categoryId,
          if (changesConfirmedAmount && updatedAmount != null) ...[
            updatedAmount.minorUnits,
            updatedAmount.currencyCode,
            updatedAmount.currencyPrecision,
          ],
          if (changesTransferEvidence) ...[id, id],
          if (changesAccount) ...[id, id]]);
    if (changed != 1) throw StateError('Ledger selections or links have changed.');
  }

  Future<DeletedLedgerEntry> deleteEntry({required String id, required LedgerSelections expected,
    LedgerCorrections? expectedCorrections}) => _atomic((transaction) async {
    final entries = await transaction.query('ledger_entries', where: 'id = ?', whereArgs: [id]);
    if (entries.length != 1) throw StateError('Ledger entry is no longer available.');
    final entry = entries.single;
    final corrections = expectedCorrections == null
        ? <String, Object?>{} : _correctionValues(expectedCorrections);
    if (entry['selected_account_id'] != expected.accountId ||
        entry['selected_treatment'] != expected.treatment?.name ||
        entry['selected_category_id'] != expected.categoryId ||
        entry['needs_review'] != (expected.needsReview ? 1 : 0) ||
        entry['possible_duplicate'] != (expected.possibleDuplicate ? 1 : 0) ||
        corrections.entries.any((value) => entry[value.key] != value.value)) {
      throw StateError('Ledger entry has changed.');
    }
    const duplicateWhere = 'candidate_entry_id = ? OR original_entry_id = ?';
    const transferWhere = 'outgoing_entry_id = ? OR incoming_entry_id = ?';
    final duplicates = await transaction.query('ledger_duplicate_reviews',
        where: duplicateWhere, whereArgs: [id, id]);
    final transfers = await transaction.query('ledger_transfers',
        where: transferWhere, whereArgs: [id, id]);
    final paymentComponents = await _paymentComponentRows(transaction, id);
    final refundLinks = await _refundLinksForEntry(transaction, id);
    final peerIds = <String>{
      for (final row in duplicates)
        if (row['decision'] != 'keepBoth') row['candidate_entry_id'] as String,
      for (final row in duplicates)
        if (row['decision'] != 'keepBoth') row['original_entry_id'] as String,
      for (final row in transfers) row['outgoing_entry_id'] as String,
      for (final row in transfers) row['incoming_entry_id'] as String,
    }..remove(id);
    final transferPeers = <String>{
      for (final row in transfers) row['outgoing_entry_id'] as String,
      for (final row in transfers) row['incoming_entry_id'] as String,
    }..remove(id);
    await transaction.delete('ledger_duplicate_reviews', where: duplicateWhere, whereArgs: [id, id]);
    await transaction.delete('ledger_transfers', where: transferWhere, whereArgs: [id, id]);
    final deleted = await transaction.delete('ledger_entries', where: 'id = ?', whereArgs: [id]);
    if (deleted != 1) throw StateError('Ledger entry is no longer available.');
    final peers = <String, _PeerState>{};
    for (final peerId in peerIds) {
      peers[peerId] = await _peerState(transaction, peerId, transferPeers.contains(peerId));
    }
    return DeletedLedgerEntry._(
      entry, duplicates, transfers, paymentComponents, refundLinks, peers,
    );
  });

  Future<void> restoreDeletedEntry(DeletedLedgerEntry snapshot) => _atomic((transaction) async {
    for (final peer in snapshot._peers.entries) {
      final expected = peer.value;
      final current = await _peerState(transaction, peer.key, expected.checkTreatment);
      if (current.accountId != expected.accountId ||
          (expected.checkTreatment && current.treatment != expected.treatment)) {
        throw StateError('Linked ledger entry has changed.');
      }
    }
    await transaction.insert('ledger_entries', snapshot._entry);
    for (final row in snapshot._duplicates) {
      if (row['decision'] != DuplicateReviewDecision.keepBoth.name) {
        await _requireRefundUnlinkedForDuplicateReview(
          transaction, row['candidate_entry_id'] as String,
        );
        await _requireSavingsUnconfirmed(transaction, row['candidate_entry_id'] as String);
      }
      await transaction.insert('ledger_duplicate_reviews', row);
    }
    for (final row in snapshot._transfers) {
      await _addTransferLink(transaction, (
        outgoingEntryId: row['outgoing_entry_id'] as String,
        incomingEntryId: row['incoming_entry_id'] as String,
      ));
    }
    for (final row in snapshot._paymentComponents) {
      await transaction.insert('ledger_payment_components', row);
    }
    for (final link in snapshot._refundLinks) {
      await _addRefundLink(transaction, link);
    }
    final counterparty = snapshot._entry['confirmed_savings_counterparty_id'] as String?;
    if (counterparty != null) {
      await _validateSavingsCounterparty(transaction, snapshot._entry, counterparty);
    }
  });

  Future<void> seedCategories(BuiltInCategoryCatalog catalog) async {
    final executor = _db;
    if (executor is Database) {
      await executor.transaction((transaction) => seedLedgerCategories(transaction, catalog));
    } else {
      await seedLedgerCategories(executor, catalog);
    }
  }

  Future<int> categoryCount() async =>
      Sqflite.firstIntValue(await _db.rawQuery('SELECT COUNT(*) FROM ledger_categories'))!;

  Future<void> markCategoryNeedsReview(String id) async {
    final changed = await _db.update('ledger_entries', {'category_needs_review': 1},
      where: "id = ? AND selected_treatment = 'expense' AND category_override = 0",
      whereArgs: [id]);
    if (changed != 1) throw StateError('Category or entry has changed.');
  }

  Future<void> setAutomaticCategory({required String entryId,
    required String? expectedCategoryId, required String? categoryId}) async {
    final changed = await _db.update('ledger_entries', {'automatic_category_id': categoryId},
      where: "id = ? AND selected_treatment = 'expense' AND automatic_category_id ${expectedCategoryId == null ? 'IS NULL' : '= ?'}",
      whereArgs: [entryId, if (expectedCategoryId != null) expectedCategoryId]);
    if (changed != 1) throw StateError('Automatic category or entry has changed.');
  }

  Future<void> setCategoryOverride({required String entryId,
    required bool expectedOverride, required String? expectedCategoryId,
    required bool enabled, required String? categoryId}) async {
    if (!enabled && categoryId != null) {
      throw ArgumentError('A disabled override cannot select a category.');
    }
    final changed = await _db.update('ledger_entries', {
      'category_override': enabled ? 1 : 0, 'selected_category_id': categoryId,
    }, where: 'id = ? AND category_override = ? AND selected_category_id ${expectedCategoryId == null ? 'IS NULL' : '= ?'}',
      whereArgs: [entryId, expectedOverride ? 1 : 0, if (expectedCategoryId != null) expectedCategoryId]);
    if (changed != 1) throw StateError('Category override has changed.');
  }

  Future<List<LedgerCategoryRule>> categoryRules() => _readCategoryRules(_db);

  Future<void> createCategoryRule(LedgerCategoryRule rule) => _atomic((db) async {
    final existing = await _readCategoryRules(db);
    if (existing.any((item) => item.key == rule.key && item.accountId == rule.accountId)) {
      throw StateError('Category rule already exists.');
    }
    await db.insert('ledger_category_rules', {
      'normalized_key': rule.key, 'account_id': rule.accountId,
      'category_id': rule.categoryId, 'origin': rule.origin.name,
    });
  });

  Future<void> replaceCategoryRule({required LedgerCategoryRule expected,
    required LedgerCategoryRule replacement}) => _atomic((db) async {
    if (expected.key != replacement.key || expected.accountId != replacement.accountId) {
      throw ArgumentError('Rule replacement must keep its slot.');
    }
    final changed = await db.update('ledger_category_rules', {
      'category_id': replacement.categoryId, 'origin': replacement.origin.name,
    }, where: 'normalized_key = ? AND account_id ${expected.accountId == null ? 'IS NULL' : '= ?'} '
        'AND category_id = ? AND origin = ?',
      whereArgs: [expected.key, if (expected.accountId != null) expected.accountId,
        expected.categoryId, expected.origin.name]);
    if (changed != 1) throw StateError('Category rule has changed.');
  });

  Future<void> deleteCategoryRule(LedgerCategoryRule expected) async {
    final changed = await _db.delete('ledger_category_rules',
      where: 'normalized_key = ? AND account_id ${expected.accountId == null ? 'IS NULL' : '= ?'} '
          'AND category_id = ? AND origin = ?',
      whereArgs: [expected.key, if (expected.accountId != null) expected.accountId,
        expected.categoryId, expected.origin.name]);
    if (changed != 1) throw StateError('Category rule has changed.');
  }

  Future<List<LedgerCategory>> categories() async {
    final rows = await _db.query('ledger_categories');
    return rows.map((row) => (
      id: row['id'] as String,
      name: row['name'] as String,
      primaryLabel: row['primary_label'] as String,
      reportingLabelOverride: row['reporting_label_override'] as String?,
      isBuiltIn: row['is_builtin'] == 1,
    )).toList();
  }

  Future<String> createCustomCategory({required String name, required String primaryLabel}) async {
    final cleanName = _categoryText(name);
    final cleanLabel = _categoryText(primaryLabel);
    final id = newLocalId();
    await _db.insert('ledger_categories', {
      'id': id, 'name': cleanName, 'primary_label': cleanLabel, 'is_builtin': 0,
    });
    return id;
  }

  Future<void> updateCustomCategory({
    required String id, required String name, required String primaryLabel,
  }) async {
    final changed = await _db.update('ledger_categories', {
      'name': _categoryText(name), 'primary_label': _categoryText(primaryLabel),
    }, where: 'id = ? AND is_builtin = 0', whereArgs: [id]);
    if (changed != 1) throw StateError('Custom category not found.');
  }

  Future<void> deleteCustomCategory(String id) => _atomic((transaction) async {
    final changed = await transaction.delete(
      'ledger_categories',
      where: 'id = ? AND is_builtin = 0 AND NOT EXISTS '
          '(SELECT 1 FROM ledger_entries WHERE selected_category_id = ledger_categories.id) '
          'AND NOT EXISTS (SELECT 1 FROM ledger_entries WHERE automatic_category_id = ledger_categories.id) '
          'AND NOT EXISTS (SELECT 1 FROM ledger_category_rules WHERE category_id = ledger_categories.id)',
      whereArgs: [id],
    );
    if (changed == 1) return;
    final rows = await transaction.query(
      'ledger_categories', where: 'id = ? AND is_builtin = 0', whereArgs: [id],
    );
    if (rows.isNotEmpty) throw const CustomCategoryInUse();
    throw StateError('Custom category not found.');
  });

  Future<void> setCategoryReportingLabelOverride({required String id, required String? label}) async {
    final changed = await _db.update('ledger_categories', {
      'reporting_label_override': label == null ? null : _categoryText(label),
    }, where: 'id = ?', whereArgs: [id]);
    if (changed != 1) throw StateError('Category not found.');
  }

  Future<void> insertAccount(Account account) async {
    _validateAccountMetadata(account.institution);
    _validateAccountMetadata(account.alias);
    await _db.insert('ledger_accounts', {
      'id': account.id,
      'type': account.type.name,
      'currency': account.currency,
      'institution': account.institution,
      'alias': account.alias,
      'suffix': account.suffix,
    });
  }

  Future<void> insertInstrument(PaymentInstrument instrument) async {
    _validateAccountMetadata(instrument.institution);
    _validateAccountMetadata(instrument.alias);
    await _db.insert('ledger_instruments', {
      'id': instrument.id,
      'account_id': instrument.accountId,
      'kind': instrument.kind.name,
      'institution': instrument.institution,
      'alias': instrument.alias,
      'suffix': instrument.suffix,
    });
  }

  Future<void> updateAccountMetadata({
    required Account expected,
    required String? alias,
    required String? institution,
    required String? suffix,
  }) async {
    _validateAccountMetadata(alias);
    _validateAccountMetadata(institution);
    final updated = Account(id: expected.id, type: expected.type,
        currency: expected.currency, alias: alias, institution: institution, suffix: suffix);
    final changed = await _db.update('ledger_accounts', {
      'alias': updated.alias, 'institution': updated.institution, 'suffix': updated.suffix,
    }, where: 'id = ? AND type = ? AND currency = ? '
        'AND alias IS ? AND institution IS ? AND suffix IS ?',
        whereArgs: [expected.id, expected.type.name, expected.currency,
          expected.alias, expected.institution, expected.suffix]);
    if (changed != 1) throw StateError('Account has changed or is unavailable.');
  }

  Future<void> updateInstrumentMetadata({
    required PaymentInstrument expected,
    required String? alias,
    required String? institution,
    required String? suffix,
  }) async {
    _validateAccountMetadata(alias);
    _validateAccountMetadata(institution);
    final updated = PaymentInstrument(id: expected.id, accountId: expected.accountId,
        kind: expected.kind, alias: alias, institution: institution, suffix: suffix);
    final changed = await _db.update('ledger_instruments', {
      'alias': updated.alias, 'institution': updated.institution, 'suffix': updated.suffix,
    }, where: 'id = ? AND account_id = ? AND kind = ? '
        'AND alias IS ? AND institution IS ? AND suffix IS ?',
        whereArgs: [expected.id, expected.accountId, expected.kind.name,
          expected.alias, expected.institution, expected.suffix]);
    if (changed != 1) throw StateError('Payment instrument has changed or is unavailable.');
  }

  Future<List<Account>> accounts() async {
    final rows = await _db.query('ledger_accounts');
    return rows.map((row) => Account(
      id: row['id'] as String,
      type: AccountType.values.byName(row['type'] as String),
      currency: row['currency'] as String,
      institution: row['institution'] as String?,
      alias: row['alias'] as String?,
      suffix: row['suffix'] as String?,
    )).toList();
  }

  Future<List<PaymentInstrument>> instruments() async {
    final rows = await _db.query('ledger_instruments');
    return rows.map((row) => PaymentInstrument(
      id: row['id'] as String,
      accountId: row['account_id'] as String,
      kind: PaymentInstrumentKind.values.byName(row['kind'] as String),
      institution: row['institution'] as String?,
      alias: row['alias'] as String?,
      suffix: row['suffix'] as String?,
    )).toList();
  }

  Future<void> insertEntry(LedgerEntry entry) async {
    final observation = entry.observation;
    final provenance = observation.provenance;
    if (provenance.sourceReferenceKind != null &&
        (provenance.sourceReferenceKind != LedgerReferenceKind.impsRrn ||
         provenance.source != LedgerEntrySource.statement ||
         provenance.sourceReference == null ||
         provenance.sourceReference!.length != 12 ||
         !RegExp(r'^[0-9]{12}$').hasMatch(provenance.sourceReference!))) {
      throw ArgumentError('Invalid trusted source reference.');
    }
    _validateMetadata(observation.merchantLabel);
    final date = observation.sourceDate;
    final storedDate = date == null ? null : observation.sourceDatePrecision == LedgerEntryDatePrecision.instant
        ? date.toUtc().toIso8601String()
        : _calendarDate(date);
    await _db.insert('ledger_entries', {
      'id': entry.id,
      'minor_units': observation.amount?.minorUnits,
      'currency_code': observation.amount?.currencyCode,
      'currency_precision': observation.amount?.currencyPrecision,
      'source_date': storedDate,
      'source_date_precision': observation.sourceDatePrecision?.name,
      'source_civil_date': observation.sourceCivilDate == null
          ? null : _calendarDate(observation.sourceCivilDate!),
      'source': observation.provenance.source.name,
      'source_reference': observation.provenance.sourceReference,
      'source_reference_kind': observation.provenance.sourceReferenceKind?.name,
      'captured_at': observation.capturedAt?.toUtc().toIso8601String(),
      'merchant_label': observation.merchantLabel,
      'needs_review': entry.needsReview ? 1 : 0,
      'possible_duplicate': entry.possibleDuplicate ? 1 : 0,
      'selected_account_id': entry.userSelectedAccountId,
      'selected_treatment': entry.userSelectedTreatment?.name,
      'selected_category_id': entry.userSelectedCategoryId,
      'automatic_category_id': entry.automaticCategoryId,
      'category_override': entry.hasCategoryOverride ? 1 : 0,
      'category_needs_review': entry.categoryNeedsReview ? 1 : 0,
      ..._correctionValues((amount: entry.confirmedAmount, reportDate: entry.confirmedReportDate)),
    });
  }

  Future<List<LedgerEntry>> entries({Set<String>? ids}) async {
    if (ids != null && ids.isEmpty) return [];
    final rows = await _db.query('ledger_entries',
      where: ids == null ? null : 'id IN (${List.filled(ids.length, '?').join(',')})',
      whereArgs: ids?.toList());
    return rows.map((row) {
      final treatment = row['selected_treatment'] as String?;
      final sourceDate = row['source_date'] as String?;
      final datePrecision = row['source_date_precision'] as String?;
      final sourceCivilDate = row['source_civil_date'] as String?;
      final capturedAt = row['captured_at'] as String?;
      final minorUnits = row['minor_units'] as int?;
      final confirmedUnits = row['confirmed_amount_minor_units'] as int?;
      final confirmedDate = row['confirmed_report_date'] as String?;
      return LedgerEntry(
        id: row['id'] as String,
        observation: LedgerEntryObservation(
          amount: minorUnits == null ? null : MinorUnitMoney(
            minorUnits: minorUnits,
            currencyCode: row['currency_code'] as String,
            currencyPrecision: row['currency_precision'] as int,
          ),
          sourceDate: sourceDate == null ? null : DateTime.parse(sourceDate),
          sourceDatePrecision: datePrecision == null ? null :
              LedgerEntryDatePrecision.values.byName(datePrecision),
          sourceCivilDate: sourceCivilDate == null ? null : DateTime.parse(sourceCivilDate),
          capturedAt: capturedAt == null ? null : DateTime.parse(capturedAt),
          merchantLabel: row['merchant_label'] as String?,
          provenance: LedgerEntryProvenance(
            source: LedgerEntrySource.values.byName(row['source'] as String),
            sourceReference: row['source_reference'] as String?,
            sourceReferenceKind: row['source_reference_kind'] == null ? null :
                LedgerReferenceKind.values.byName(row['source_reference_kind'] as String),
          ),
        ),
        userSelectedAccountId: row['selected_account_id'] as String?,
        userSelectedTreatment: treatment == null
            ? null
            : LedgerEntryTreatment.values.byName(treatment),
        userSelectedCategoryId: row['selected_category_id'] as String?,
        automaticCategoryId: row['automatic_category_id'] as String?,
        hasCategoryOverride: row['category_override'] == 1,
        categoryNeedsReview: row['category_needs_review'] == 1,
        needsReview: row['needs_review'] == 1,
        possibleDuplicate: row['possible_duplicate'] == 1,
        confirmedAmount: confirmedUnits == null ? null : MinorUnitMoney(
          minorUnits: confirmedUnits,
          currencyCode: row['confirmed_currency_code'] as String,
          currencyPrecision: row['confirmed_currency_precision'] as int,
        ),
        confirmedReportDate: confirmedDate == null ? null : DateTime.parse(confirmedDate),
      );
    }).toList();
  }

  Future<void> recordDuplicateCandidate({
    required String candidateEntryId,
    required String originalEntryId,
  }) => _atomic((transaction) async {
    await _requireRefundUnlinkedForDuplicateReview(transaction, candidateEntryId);
    await _requireSavingsUnconfirmed(transaction, candidateEntryId);
    await transaction.insert('ledger_duplicate_reviews', {
      'candidate_entry_id': candidateEntryId,
      'original_entry_id': originalEntryId,
    });
  });

  Future<void> keepUnlinkedPossibleDuplicate(String entryId) async {
    final changed = await _db.update(
      'ledger_entries',
      {'possible_duplicate': 0},
      where: 'id = ? AND possible_duplicate = 1 AND NOT EXISTS '
          '(SELECT 1 FROM ledger_duplicate_reviews '
          'WHERE candidate_entry_id = ? OR original_entry_id = ?)',
      whereArgs: [entryId, entryId, entryId],
    );
    if (changed != 1) throw StateError('Duplicate review is no longer available.');
  }

  Future<List<DuplicateReview>> duplicateCandidates() async {
    final rows = await _db.query('ledger_duplicate_reviews');
    return rows.map((row) {
      final decision = row['decision'] as String?;
      return (
        candidateEntryId: row['candidate_entry_id'] as String,
        originalEntryId: row['original_entry_id'] as String,
        decision: decision == null
            ? null
            : DuplicateReviewDecision.values.byName(decision),
      );
    }).toList();
  }

  Future<void> resolveDuplicateCandidate({
    required String candidateEntryId,
    required String originalEntryId,
    required DuplicateReviewDecision decision,
  }) async {
    const eligibleOriginal = ''' AND EXISTS (
      SELECT 1 FROM ledger_entries AS original
      LEFT JOIN ledger_duplicate_reviews AS original_review
        ON original_review.candidate_entry_id = original.id
      WHERE original.id = ledger_duplicate_reviews.original_entry_id
        AND (original_review.decision = 'keepBoth'
          OR (original_review.candidate_entry_id IS NULL AND original.possible_duplicate = 0))
    )''';
    final changed = await _db.update(
      'ledger_duplicate_reviews',
      {'decision': decision.name},
      where: 'candidate_entry_id = ? AND original_entry_id = ? AND decision IS NULL'
          '${decision == DuplicateReviewDecision.duplicate ? eligibleOriginal : ''}',
      whereArgs: [candidateEntryId, originalEntryId],
    );
    if (changed != 1) throw StateError('Duplicate review is no longer pending.');
  }

  Future<void> reopenDuplicateCandidate({
    required String candidateEntryId,
    required String originalEntryId,
    required DuplicateReviewDecision decision,
  }) => _atomic((transaction) async {
    await _requireRefundUnlinkedForDuplicateReview(transaction, candidateEntryId);
    await _requireSavingsUnconfirmed(transaction, candidateEntryId);
    final changed = await transaction.update(
      'ledger_duplicate_reviews',
      {'decision': null},
      where: 'candidate_entry_id = ? AND original_entry_id = ? AND decision = ?',
      whereArgs: [candidateEntryId, originalEntryId, decision.name],
    );
    if (changed != 1) throw StateError('Duplicate review decision has changed.');
  });

  /// Links two observed legs after the caller validates the transfer evidence.
  Future<void> linkTransfer({
    required String outgoingEntryId,
    required String incomingEntryId,
  }) => _atomic((transaction) => _addTransferLink(transaction, (
    outgoingEntryId: outgoingEntryId,
    incomingEntryId: incomingEntryId,
  )));

  Future<List<TransferLink>> transferLinks() async {
    final rows = await _db.query('ledger_transfers');
    return rows.map((row) => (
      outgoingEntryId: row['outgoing_entry_id'] as String,
      incomingEntryId: row['incoming_entry_id'] as String,
    )).toList();
  }

  Future<Map<String, String>> savingsCounterparties() async {
    final rows = await _db.query('ledger_entries',
      columns: ['id', 'confirmed_savings_counterparty_id'],
      where: 'confirmed_savings_counterparty_id IS NOT NULL');
    return Map.unmodifiable({for (final row in rows)
      row['id'] as String: row['confirmed_savings_counterparty_id'] as String});
  }

  Future<void> confirmSavingsCounterparty({
    required String entryId,
    required String counterpartyAccountId,
    required LedgerSelections expected,
    required MinorUnitMoney expectedAmount,
    required DateTime expectedReportDate,
  }) => _atomic((db) async {
    final row = await _paymentEntryRow(db, entryId);
    if (row['selected_account_id'] != expected.accountId ||
        row['selected_treatment'] != expected.treatment?.name ||
        row['selected_category_id'] != expected.categoryId ||
        row['needs_review'] != (expected.needsReview ? 1 : 0) ||
        row['possible_duplicate'] != (expected.possibleDuplicate ? 1 : 0) ||
        row['confirmed_savings_counterparty_id'] != null ||
        _moneyValue(_paymentAmountFromRow(row)) != _moneyValue(expectedAmount) ||
        _reportDateFromRow(row) != _calendarDate(expectedReportDate)) {
      throw StateError('Savings entry has changed.');
    }
    await _validateSavingsCounterparty(db, row, counterpartyAccountId);
    final changed = await db.update('ledger_entries',
      {'confirmed_savings_counterparty_id': counterpartyAccountId},
      where: 'id = ? AND confirmed_savings_counterparty_id IS NULL', whereArgs: [entryId]);
    if (changed != 1) throw StateError('Savings entry has changed.');
  });

  Future<void> clearSavingsCounterparty({required String entryId,
    required String expectedCounterpartyAccountId}) async {
    final changed = await _db.update('ledger_entries',
      {'confirmed_savings_counterparty_id': null},
      where: 'id = ? AND confirmed_savings_counterparty_id = ?',
      whereArgs: [entryId, expectedCounterpartyAccountId]);
    if (changed != 1) throw StateError('Savings confirmation has changed.');
  }

  Future<void> unlinkTransfer({
    required String outgoingEntryId,
    required String incomingEntryId,
  }) async {
    final changed = await _db.delete(
      'ledger_transfers',
      where: 'outgoing_entry_id = ? AND incoming_entry_id = ?',
      whereArgs: [outgoingEntryId, incomingEntryId],
    );
    if (changed != 1) throw StateError('Transfer link has changed.');
  }

  Future<void> linkRefund({
    required String refundEntryId,
    required String expenseEntryId,
    LedgerPaymentComponentKind? componentKind,
    MinorUnitMoney? expectedRefundAmount,
  }) => _atomic((transaction) => _addRefundLink(
    transaction,
    (
      refundEntryId: refundEntryId,
      expenseEntryId: expenseEntryId,
      componentKind: componentKind,
    ),
    expectedRefundAmount: expectedRefundAmount,
  ));

  /// Confirms a reviewed pair after checking both observations again in the write transaction.
  Future<void> confirmManualTransfer({
    required LedgerEntry outgoing,
    required LedgerEntry incoming,
  }) => _atomic((db) async {
    if (outgoing.id == incoming.id) throw StateError('Transfer entries must be distinct.');
    final debit = await _paymentEntryRow(db, outgoing.id);
    final credit = await _paymentEntryRow(db, incoming.id);
    for (final pair in [(debit, outgoing), (credit, incoming)]) {
      final row = pair.$1;
      final expected = pair.$2;
      final amount = expected.confirmedAmount ?? expected.observation.amount;
      final expectedDay = expected.confirmedReportDate ??
          (expected.observation.sourceDatePrecision == LedgerEntryDatePrecision.instant
              ? expected.observation.sourceDate?.toLocal() : expected.observation.sourceDate);
      if (amount == null || expectedDay == null ||
          row['selected_account_id'] != expected.userSelectedAccountId ||
          row['selected_treatment'] != LedgerEntryTreatment.transfer.name ||
          expected.userSelectedTreatment != LedgerEntryTreatment.transfer ||
          row['needs_review'] != 0 || expected.needsReview ||
          row['possible_duplicate'] != (expected.possibleDuplicate ? 1 : 0) ||
          _moneyValue(_paymentAmountFromRow(row)) != _moneyValue(amount) ||
          _reportDateFromRow(row) != _calendarDate(expectedDay) ||
          row['source_reference_kind'] != expected.observation.provenance.sourceReferenceKind?.name ||
          row['source_reference'] != expected.observation.provenance.sourceReference) {
        throw StateError('Transfer entry has changed or needs review.');
      }
      final id = expected.id;
      final reviews = await db.query('ledger_duplicate_reviews', where: 'candidate_entry_id = ?', whereArgs: [id]);
      if (!_allowsRefundDuplicateStatus(hasReview: reviews.isNotEmpty,
          keptBoth: reviews.isNotEmpty && reviews.single['decision'] == DuplicateReviewDecision.keepBoth.name,
          possibleDuplicate: row['possible_duplicate'] == 1)) {
        throw StateError('Transfer entry needs duplicate review.');
      }
      if ((await db.query('ledger_transfers', where: 'outgoing_entry_id = ? OR incoming_entry_id = ?', whereArgs: [id, id])).isNotEmpty) {
        throw StateError('Transfer entry is already linked.');
      }
    }
    final from = debit['selected_account_id'] as String?;
    final to = credit['selected_account_id'] as String?;
    final debitAmount = _paymentAmountFromRow(debit);
    final creditAmount = _paymentAmountFromRow(credit);
    if (from == null || to == null || from == to ||
        debitAmount.minorUnits >= 0 || creditAmount.minorUnits <= 0 ||
        !_sameRefundCurrency(debitAmount, creditAmount) ||
        BigInt.from(debitAmount.minorUnits) + BigInt.from(creditAmount.minorUnits) != BigInt.zero) {
      throw StateError('Transfer entries are incompatible.');
    }
    for (final accountId in [from, to]) {
      final accounts = await db.query('ledger_accounts', where: 'id = ?', whereArgs: [accountId]);
      if (accounts.length != 1 || accounts.single['currency'] != debitAmount.currencyCode) {
        throw StateError('Transfer accounts are incompatible.');
      }
    }
    if (debit['source_reference_kind'] != null &&
        debit['source_reference_kind'] == credit['source_reference_kind'] &&
        debit['source_reference'] != null && credit['source_reference'] != null &&
        debit['source_reference'] != credit['source_reference']) {
      throw StateError('Transfer references conflict.');
    }
    await _addTransferLink(db, (outgoingEntryId: outgoing.id, incomingEntryId: incoming.id));
  });

  Future<List<RefundLink>> refundLinks() async {
    final rows = await _db.query('ledger_refund_links');
    return List.unmodifiable(rows.map(_refundLink));
  }

  /// Lists eligible targets for an existing unlinked refund. Linking rechecks
  /// eligibility and capacity against the ledger at the time of the write.
  Future<List<RefundTarget>> refundTargetsForEntry(String refundEntryId) =>
      _atomic((transaction) async {
        final reader = LedgerRepository._(transaction);
        final entries = {
          for (final entry in await reader.entries()) entry.id: entry,
        };
        final duplicateDecisions = {
          for (final review in await reader.duplicateCandidates())
            review.candidateEntryId: review.decision,
        };
        final transferIds = {
          for (final link in await reader.transferLinks())
            ...[link.outgoingEntryId, link.incomingEntryId],
        };
        final splits = await reader.paymentSplitsByEntryId();
        final links = await reader.refundLinks();

        bool isReviewed(LedgerEntry entry) => !entry.needsReview &&
            (entry.confirmedReportDate != null || entry.observation.sourceDate != null) &&
            _allowsRefundDuplicateStatus(
              hasReview: duplicateDecisions.containsKey(entry.id),
              keptBoth: duplicateDecisions[entry.id] == DuplicateReviewDecision.keepBoth,
              possibleDuplicate: entry.possibleDuplicate,
            );

        final refund = entries[refundEntryId];
        final credit = refund?.confirmedAmount ?? refund?.observation.amount;
        if (refund == null || credit == null || credit.minorUnits <= 0 ||
            refund.userSelectedTreatment != LedgerEntryTreatment.refund ||
            !isReviewed(refund) || transferIds.contains(refundEntryId) ||
            splits.containsKey(refundEntryId) ||
            links.any((link) => link.refundEntryId == refundEntryId)) {
          throw StateError('Refund must be a saved, reviewed, unlinked credit.');
        }

        final allocated = <(String, LedgerPaymentComponentKind?), BigInt>{};
        for (final link in links) {
          final entry = entries[link.refundEntryId];
          final amount = entry?.confirmedAmount ?? entry?.observation.amount;
          if (amount == null || amount.minorUnits <= 0) {
            throw StateError('A linked refund has no valid credit amount.');
          }
          final key = (link.expenseEntryId, link.componentKind);
          allocated.update(key, (sum) => sum + BigInt.from(amount.minorUnits),
              ifAbsent: () => BigInt.from(amount.minorUnits));
        }

        final targets = <RefundTarget>[];
        final requiredUnits = BigInt.from(credit.minorUnits);
        for (final entry in entries.values) {
          final amount = entry.confirmedAmount ?? entry.observation.amount;
          if (amount == null || amount.minorUnits >= 0 ||
              !_sameRefundCurrency(credit, amount) || !isReviewed(entry)) {
            continue;
          }
          final components = splits[entry.id]?.components ?? const [];
          final Iterable<LedgerPaymentComponentKind?> kinds = components.isEmpty
              ? <LedgerPaymentComponentKind?>[null]
              : components.where((component) => component.isExpense)
                  .map((component) => component.kind);
          for (final kind in kinds) {
            if (!_refundTargetTreatmentAllowed(entry.userSelectedTreatment?.name, kind) ||
                (kind == null && transferIds.contains(entry.id))) {
              continue;
            }
            final capacity = _refundCapacity(amount, components, kind);
            if (capacity == null) continue;
            final remaining = capacity - (allocated[(entry.id, kind)] ?? BigInt.zero);
            if (remaining >= requiredUnits) {
              targets.add((entry: entry, componentKind: kind, remainingMinorUnits: remaining));
            }
          }
        }
        return List.unmodifiable(targets);
      });

  Future<void> unlinkRefund({
    required String refundEntryId,
    required String expenseEntryId,
    LedgerPaymentComponentKind? componentKind,
  }) async {
    final changed = await _db.delete(
      'ledger_refund_links',
      where: 'refund_entry_id = ? AND expense_entry_id = ? AND '
          'component_kind ${componentKind == null ? 'IS NULL' : '= ?'}',
      whereArgs: [refundEntryId, expenseEntryId, if (componentKind != null) componentKind.name],
    );
    if (changed != 1) throw StateError('Refund link has changed.');
  }
}

RefundLink _refundLink(Map<String, Object?> row) {
  final kind = row['component_kind'] as String?;
  return (
    refundEntryId: row['refund_entry_id'] as String,
    expenseEntryId: row['expense_entry_id'] as String,
    componentKind: kind == null ? null : LedgerPaymentComponentKind.values.byName(kind),
  );
}

Future<List<RefundLink>> _refundLinksForEntry(DatabaseExecutor db, String id) async {
  final rows = await db.query(
    'ledger_refund_links',
    where: 'refund_entry_id = ? OR expense_entry_id = ?',
    whereArgs: [id, id],
  );
  return rows.map(_refundLink).toList();
}

Future<void> _addTransferLink(DatabaseExecutor db, TransferLink link) async {
  for (final id in [link.outgoingEntryId, link.incomingEntryId]) {
    await _requireSavingsUnconfirmed(db, id);
    final refunds = await _refundLinksForEntry(db, id);
    if (refunds.any((refund) =>
        refund.refundEntryId == id || refund.componentKind == null)) {
      throw StateError('Unlink the refund before linking the transfer.');
    }
  }
  await db.insert('ledger_transfers', {
    'outgoing_entry_id': link.outgoingEntryId,
    'incoming_entry_id': link.incomingEntryId,
  });
}

Future<void> _requireSavingsUnconfirmed(DatabaseExecutor db, String id) async {
  final row = await _paymentEntryRow(db, id);
  if (row['confirmed_savings_counterparty_id'] != null) {
    throw StateError('Clear the savings confirmation first.');
  }
}

Future<void> _validateSavingsCounterparty(DatabaseExecutor db, Map<String, Object?> row, String counterpartyId) async {
  final id = row['id'] as String;
  final accountId = row['selected_account_id'] as String?;
  if (accountId == null || accountId == counterpartyId ||
      row['selected_treatment'] != LedgerEntryTreatment.transfer.name || row['needs_review'] != 0 ||
      _reportDateFromRow(row) == null) {
    throw StateError('Savings entry is not eligible.');
  }
  final amount = _paymentAmountFromRow(row);
  if (amount.minorUnits == 0) throw StateError('Savings entry is not eligible.');
  final duplicates = await db.query('ledger_duplicate_reviews', where: 'candidate_entry_id = ?', whereArgs: [id]);
  if (duplicates.isEmpty ? row['possible_duplicate'] == 1 : duplicates.single['decision'] != DuplicateReviewDecision.keepBoth.name) {
    throw StateError('Savings entry is not eligible.');
  }
  final transfers = await db.query('ledger_transfers', where: 'outgoing_entry_id = ? OR incoming_entry_id = ?', whereArgs: [id, id]);
  if (transfers.isNotEmpty) throw StateError('Savings entry already has a transfer link.');
  final source = await db.query('ledger_accounts', where: 'id = ?', whereArgs: [accountId]);
  final destination = await db.query('ledger_accounts', where: 'id = ?', whereArgs: [counterpartyId]);
  if (source.length != 1 || destination.length != 1 ||
      source.single['currency'] != amount.currencyCode || destination.single['currency'] != amount.currencyCode) {
    throw StateError('Savings accounts are incompatible.');
  }
  bool savings(Map<String, Object?> account) => account['type'] == AccountType.fixedDeposit.name || account['type'] == AccountType.investment.name;
  if (savings(source.single) == savings(destination.single)) {
    throw StateError('Savings accounts are incompatible.');
  }
}

String? _reportDateFromRow(Map<String, Object?> row) {
  final confirmed = row['confirmed_report_date'] as String?;
  if (confirmed != null) return confirmed;
  final source = row['source_date'] as String?;
  if (source == null) return null;
  var date = DateTime.parse(source);
  if (row['source_date_precision'] == LedgerEntryDatePrecision.instant.name) date = date.toLocal();
  return _calendarDate(date);
}

String? _calendarDateOrNull(DateTime? date) => date == null ? null : _calendarDate(date);

Future<void> _requireRefundUnlinkedForDuplicateReview(
  DatabaseExecutor db,
  String candidateEntryId,
) async {
  if ((await _refundLinksForEntry(db, candidateEntryId)).isNotEmpty) {
    throw StateError('Unlink the refund before changing duplicate review.');
  }
}

Future<void> _addRefundLink(
  DatabaseExecutor db,
  RefundLink link, {
  MinorUnitMoney? expectedRefundAmount,
}) async {
  final (refundId, expenseId, kind) =
      (link.refundEntryId, link.expenseEntryId, link.componentKind);
  if (refundId == expenseId) throw StateError('A refund requires a separate expense.');
  final existing = await db.query(
    'ledger_refund_links', where: 'refund_entry_id = ?', whereArgs: [refundId],
  );
  if (existing.isNotEmpty) throw StateError('Refund is already linked.');

  final refund = await _eligibleRefundEndpoint(db, refundId, allowTransfer: false);
  final expense = await _eligibleRefundEndpoint(db, expenseId, allowTransfer: kind != null);
  final refundAmount = _paymentAmountFromRow(refund);
  if (expectedRefundAmount != null &&
      _moneyValue(refundAmount) != _moneyValue(expectedRefundAmount)) {
    throw StateError('Refund amount has changed.');
  }
  final expenseAmount = _paymentAmountFromRow(expense);
  if (refund['selected_treatment'] != LedgerEntryTreatment.refund.name ||
      refundAmount.minorUnits <= 0 ||
      expenseAmount.minorUnits >= 0 ||
      !_refundTargetTreatmentAllowed(expense['selected_treatment'] as String?, kind) ||
      !_sameRefundCurrency(refundAmount, expenseAmount)) {
    throw StateError('Refund and expense are incompatible.');
  }
  if ((await _paymentComponentRows(db, refundId)).isNotEmpty) {
    throw StateError('A refund credit cannot have a payment split.');
  }
  final expenseComponents = _paymentComponents(
    await _paymentComponentRows(db, expenseId), expenseAmount,
  );
  final capacity = _refundCapacity(expenseAmount, expenseComponents, kind);
  if (capacity == null) {
    throw StateError('The selected expense or payment charge is not available.');
  }
  final allocated = await _allocatedRefundUnits(db, expenseId, kind);
  if (allocated + BigInt.from(refundAmount.minorUnits) > capacity) {
    throw StateError('Refunds exceed the selected expense.');
  }
  await db.insert('ledger_refund_links', {
    'refund_entry_id': refundId,
    'expense_entry_id': expenseId,
    'component_kind': kind?.name,
  });
}

Future<Map<String, Object?>> _eligibleRefundEndpoint(
  DatabaseExecutor db,
  String id, {
  required bool allowTransfer,
}) async {
  final row = await _paymentEntryRow(db, id);
  final duplicates = await db.query(
    'ledger_duplicate_reviews', where: 'candidate_entry_id = ?', whereArgs: [id],
  );
  final eligibleDuplicate = _allowsRefundDuplicateStatus(
    hasReview: duplicates.isNotEmpty,
    keptBoth: duplicates.isNotEmpty &&
        duplicates.single['decision'] == DuplicateReviewDecision.keepBoth.name,
    possibleDuplicate: row['possible_duplicate'] == 1,
  );
  if (row['needs_review'] == 1 || !eligibleDuplicate ||
      (row['confirmed_report_date'] == null && row['source_date'] == null)) {
    throw StateError('Refund and expense must be dated and reviewed.');
  }
  if (!allowTransfer) {
    final transfers = await db.query(
      'ledger_transfers',
      where: 'outgoing_entry_id = ? OR incoming_entry_id = ?',
      whereArgs: [id, id],
    );
    if (transfers.isNotEmpty) throw StateError('A transfer cannot be used as a whole expense or refund.');
  }
  return row;
}

bool _allowsRefundDuplicateStatus({
  required bool hasReview,
  required bool keptBoth,
  required bool possibleDuplicate,
}) => hasReview ? keptBoth : !possibleDuplicate;

bool _refundTargetTreatmentAllowed(
  String? treatment,
  LedgerPaymentComponentKind? kind,
) => treatment == LedgerEntryTreatment.expense.name ||
    (kind != null && treatment == LedgerEntryTreatment.transfer.name);

bool _sameRefundCurrency(MinorUnitMoney first, MinorUnitMoney second) =>
    first.currencyCode == second.currencyCode &&
    first.currencyPrecision == second.currencyPrecision;

BigInt? _refundCapacity(
  MinorUnitMoney expense,
  List<LedgerPaymentComponent> components,
  LedgerPaymentComponentKind? kind,
) {
  if (kind == null && components.isEmpty) return -BigInt.from(expense.minorUnits);
  if (kind != null) {
    for (final component in components) {
      if (component.kind == kind && component.isExpense) {
        return -BigInt.from(component.amount.minorUnits);
      }
    }
  }
  return null;
}

Future<BigInt> _allocatedRefundUnits(
  DatabaseExecutor db,
  String expenseId,
  LedgerPaymentComponentKind? kind,
) async {
  final rows = await db.query(
    'ledger_refund_links',
    where: 'expense_entry_id = ? AND component_kind ${kind == null ? 'IS NULL' : '= ?'}',
    whereArgs: [expenseId, if (kind != null) kind.name],
  );
  var allocated = BigInt.zero;
  for (final row in rows) {
    final refundId = row['refund_entry_id'] as String;
    final amount = await _effectivePaymentAmount(db, refundId);
    allocated += BigInt.from(amount.minorUnits);
  }
  return allocated;
}

Future<List<Map<String, Object?>>> _paymentComponentRows(
  DatabaseExecutor db,
  String entryId,
) => db.query(
  'ledger_payment_components',
  where: 'entry_id = ?',
  whereArgs: [entryId],
);

Future<MinorUnitMoney> _effectivePaymentAmount(
  DatabaseExecutor db,
  String entryId,
) async => _paymentAmountFromRow(await _paymentEntryRow(db, entryId));

Future<Map<String, Object?>> _paymentEntryRow(DatabaseExecutor db, String entryId) async {
  final rows = await db.query(
    'ledger_entries',
    where: 'id = ?',
    whereArgs: [entryId],
  );
  if (rows.isEmpty) throw StateError('Ledger entry is no longer available.');
  return rows.single;
}

MinorUnitMoney _paymentAmountFromRow(Map<String, Object?> row) {
  final confirmed = row['confirmed_amount_minor_units'] != null;
  final units = row[confirmed ? 'confirmed_amount_minor_units' : 'minor_units'];
  if (units == null) throw StateError('Ledger entry has no payment amount.');
  return MinorUnitMoney(
    minorUnits: units as int,
    currencyCode: row[confirmed ? 'confirmed_currency_code' : 'currency_code'] as String,
    currencyPrecision:
        row[confirmed ? 'confirmed_currency_precision' : 'currency_precision'] as int,
  );
}

List<LedgerPaymentComponent> _paymentComponents(
  List<Map<String, Object?>> rows,
  MinorUnitMoney amount,
) => [
  for (final row in rows)
    LedgerPaymentComponent(
      kind: LedgerPaymentComponentKind.values.byName(row['kind'] as String),
      amount: MinorUnitMoney(
        minorUnits: row['minor_units'] as int,
        currencyCode: amount.currencyCode,
        currencyPrecision: amount.currencyPrecision,
      ),
    ),
];

(int, String, int)? _moneyValue(MinorUnitMoney? amount) => amount == null
    ? null
    : (amount.minorUnits, amount.currencyCode, amount.currencyPrecision);

Future<List<LedgerCategoryRule>> _readCategoryRules(DatabaseExecutor db) async {
  final rows = await db.query('ledger_category_rules');
  return rows.map((row) => LedgerCategoryRule(
    key: row['normalized_key'] as String,
    accountId: row['account_id'] as String?,
    categoryId: row['category_id'] as String,
    origin: LedgerCategoryRuleOrigin.values.byName(row['origin'] as String),
  )).toList();
}

String _categoryText(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) throw ArgumentError('Category text must not be blank.');
  if (containsExternalNumberInCategoryText(trimmed)) {
    throw ArgumentError('Category text must not contain an external number.');
  }
  return trimmed;
}

void _validateMetadata(String? value) {
  if (value != null && containsExternalNumber(value)) {
    throw ArgumentError('Metadata must not contain an external number.');
  }
}

void _validateAccountMetadata(String? value) {
  if (value != null && containsTooManyAccountDigits(value)) {
    throw ArgumentError('Account metadata must contain at most four digits.');
  }
}

String _calendarDate(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';
