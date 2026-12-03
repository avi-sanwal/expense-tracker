import 'package:sqflite/sqflite.dart';

import '../../models/account_identity.dart';
import '../../models/ledger_entry.dart';
import '../../modules/categories/built_in_category_catalog.dart';

Future<void> createLedgerSchema(DatabaseExecutor db) async {
  await db.execute('''CREATE TABLE ledger_categories (
    id TEXT PRIMARY KEY NOT NULL,
    name TEXT NOT NULL,
    primary_label TEXT NOT NULL
  )''');
  await db.execute('''CREATE TABLE ledger_accounts (
    id TEXT PRIMARY KEY NOT NULL,
    type TEXT NOT NULL,
    currency TEXT NOT NULL,
    institution TEXT,
    alias TEXT,
    suffix TEXT CHECK(suffix IS NULL OR (length(suffix) = 4 AND suffix NOT GLOB '*[^0-9]*'))
  )''');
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
    minor_units INTEGER NOT NULL,
    currency_code TEXT NOT NULL,
    currency_precision INTEGER NOT NULL CHECK(currency_precision BETWEEN 0 AND 4),
    source_date TEXT NOT NULL,
    source_date_precision TEXT NOT NULL,
    source TEXT NOT NULL,
    source_reference TEXT,
    selected_account_id TEXT REFERENCES ledger_accounts(id),
    selected_treatment TEXT,
    selected_category_id TEXT REFERENCES ledger_categories(id)
  )''');
}

/// Persistence for the new ledger. Callers provide the app's existing connection.
class LedgerRepository {
  LedgerRepository(this._db);

  final Database _db;

  Future<void> seedCategories(BuiltInCategoryCatalog catalog) async {
    await _db.transaction((transaction) async {
      for (final category in catalog.categories) {
        await transaction.insert('ledger_categories', {
          'id': category.uuid,
          'name': category.primaryName,
          'primary_label': category.primaryLabel,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
    });
  }

  Future<int> categoryCount() async =>
      Sqflite.firstIntValue(await _db.rawQuery('SELECT COUNT(*) FROM ledger_categories'))!;

  Future<void> insertAccount(Account account) async {
    _validateMetadata(account.institution);
    _validateMetadata(account.alias);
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
    _validateMetadata(instrument.institution);
    _validateMetadata(instrument.alias);
    await _db.insert('ledger_instruments', {
      'id': instrument.id,
      'account_id': instrument.accountId,
      'kind': instrument.kind.name,
      'institution': instrument.institution,
      'alias': instrument.alias,
      'suffix': instrument.suffix,
    });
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
    final date = observation.sourceDate;
    final storedDate = observation.sourceDatePrecision == LedgerEntryDatePrecision.instant
        ? date.toUtc().toIso8601String()
        : '${date.year.toString().padLeft(4, '0')}-'
            '${date.month.toString().padLeft(2, '0')}-'
            '${date.day.toString().padLeft(2, '0')}';
    await _db.insert('ledger_entries', {
      'id': entry.id,
      'minor_units': observation.amount.minorUnits,
      'currency_code': observation.amount.currencyCode,
      'currency_precision': observation.amount.currencyPrecision,
      'source_date': storedDate,
      'source_date_precision': observation.sourceDatePrecision.name,
      'source': observation.provenance.source.name,
      'source_reference': observation.provenance.sourceReference,
      'selected_account_id': entry.userSelectedAccountId,
      'selected_treatment': entry.userSelectedTreatment?.name,
      'selected_category_id': entry.userSelectedCategoryId,
    });
  }

  Future<List<LedgerEntry>> entries() async {
    final rows = await _db.query('ledger_entries');
    return rows.map((row) {
      final treatment = row['selected_treatment'] as String?;
      return LedgerEntry(
        id: row['id'] as String,
        observation: LedgerEntryObservation(
          amount: MinorUnitMoney(
            minorUnits: row['minor_units'] as int,
            currencyCode: row['currency_code'] as String,
            currencyPrecision: row['currency_precision'] as int,
          ),
          sourceDate: DateTime.parse(row['source_date'] as String),
          sourceDatePrecision: LedgerEntryDatePrecision.values.byName(
            row['source_date_precision'] as String,
          ),
          provenance: LedgerEntryProvenance(
            source: LedgerEntrySource.values.byName(row['source'] as String),
            sourceReference: row['source_reference'] as String?,
          ),
        ),
        userSelectedAccountId: row['selected_account_id'] as String?,
        userSelectedTreatment: treatment == null
            ? null
            : LedgerEntryTreatment.values.byName(treatment),
        userSelectedCategoryId: row['selected_category_id'] as String?,
      );
    }).toList();
  }
}

void _validateMetadata(String? value) {
  if (value != null && RegExp(r'\d(?:[ -]?\d){4}').hasMatch(value)) {
    throw ArgumentError('Metadata must not contain an external number.');
  }
}
