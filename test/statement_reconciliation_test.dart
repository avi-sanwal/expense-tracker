import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/ingestion/statement_reconciliation.dart';
import 'package:flutter_test/flutter_test.dart';

LedgerEntry _entry(String id, String? account, int amount, {
  String currency = 'INR', int precision = 2, DateTime? day,
  DateTime? instant, String? impsRrn,
}) => LedgerEntry(
  id: id,
  userSelectedAccountId: account,
  observation: LedgerEntryObservation(
    amount: MinorUnitMoney(minorUnits: amount, currencyCode: currency, currencyPrecision: precision),
    sourceDate: instant ?? day ?? DateTime.utc(2026, 1, 2),
    sourceDatePrecision: instant == null
        ? LedgerEntryDatePrecision.calendarDate : LedgerEntryDatePrecision.instant,
    sourceCivilDate: instant == null ? null : (day ?? DateTime.utc(2026, 1, 2)),
    merchantLabel: 'Sample Shop',
    provenance: LedgerEntryProvenance(
      source: LedgerEntrySource.statement,
      sourceReference: impsRrn,
      sourceReferenceKind: impsRrn == null ? null : LedgerReferenceKind.impsRrn,
    ),
  ),
);

void main() {
  test('identical rows in one statement point to the first row only', () {
    const account = 'account';
    final items = [
      _entry('first', account, -100),
      _entry('second', account, -100),
      _entry('third', account, -100),
    ];

    expect(findPossibleStatementDuplicates(items, [], account), {
      'second': {'first'},
      'third': {'first'},
    });
  });

  test('different qualified IMPS references distinguish rows in one statement', () {
    const account = 'account';
    final items = [
      _entry('first', account, -100, impsRrn: '012345678901'),
      _entry('different', account, -100, impsRrn: '012345678902'),
      _entry('repeat', account, -100, impsRrn: '012345678901'),
    ];

    expect(findPossibleStatementDuplicates(items, [], account), {
      'repeat': {'first'},
    });
  });

  test('different exact instants on one source day distinguish statement rows', () {
    const account = 'account';
    final firstInstant = DateTime.utc(2026, 1, 2, 10);
    final items = [
      _entry('first', account, -100, instant: firstInstant),
      _entry('different', account, -100, instant: DateTime.utc(2026, 1, 2, 11)),
      _entry('repeat', account, -100, instant: firstInstant),
    ];

    expect(findPossibleStatementDuplicates(items, [], account), {
      'repeat': {'first'},
    });
  });

  test('conflicting historical IMPS reference does not hide an in-file repeat', () {
    const account = 'account';
    const reference = '012345678901';
    final items = [
      _entry('first', account, -100, impsRrn: reference),
      _entry('second', account, -100, impsRrn: reference),
    ];
    final history = [_entry('historical', account, -100, impsRrn: '012345678902')];

    expect(findPossibleStatementDuplicates(items, history, account), {
      'second': {'first'},
    });
  });

  test('different exact statement instants exclude a historical match', () {
    const account = 'account';
    final instant = DateTime.utc(2026, 1, 2, 10);
    final items = [
      _entry('first', account, -100, instant: instant),
      _entry('second', account, -100, instant: instant),
    ];
    final history = [
      _entry('historical', account, -100, instant: DateTime.utc(2026, 1, 2, 11)),
    ];

    expect(findPossibleStatementDuplicates(items, history, account), {
      'second': {'first'},
    });
  });

  test('historical row without comparable reference or instant remains in review', () {
    const account = 'account';
    final item = _entry('item', account, -100,
      instant: DateTime.utc(2026, 1, 2, 10), impsRrn: '012345678901',
    );
    final history = [_entry('historical', account, -100)];

    expect(findPossibleStatementDuplicates([item], history, account), {
      'item': {'historical'},
    });
  });

  test('unassigned statement compares matching rows only within its own file', () {
    final items = [_entry('first', null, -100), _entry('second', null, -100)];
    final history = [
      _entry('stored-unassigned', null, -100),
      _entry('stored-assigned', 'account', -100),
    ];

    expect(findPossibleStatementDuplicates(items, history, null), {
      'second': {'first'},
    });
  });

  test('finds possible duplicates only with same account, day and signed money', () {
    final item = _entry('item', 'account', -100);
    final matches = findPossibleStatementDuplicates([item], [
      item,
      _entry('match', 'account', -100),
      _entry('different-account', 'other', -100),
      _entry('different-sign', 'account', 100),
      _entry('different-currency', 'account', -100, currency: 'USD'),
      _entry('different-precision', 'account', -100, precision: 3),
      _entry('different-day', 'account', -100, day: DateTime.utc(2026, 1, 3)),
    ], 'account');
    expect(matches, {'item': {'match'}});
    expect(findPossibleStatementDuplicates([item], [_entry('match', 'account', -100)], null), isEmpty);
  });

  test('uses source civil day and never capture time for an instant', () {
    final item = LedgerEntry(
      id: 'instant',
      observation: LedgerEntryObservation(
        amount: MinorUnitMoney(minorUnits: -100, currencyCode: 'INR', currencyPrecision: 2),
        sourceDate: DateTime.utc(2026, 1, 1, 20),
        sourceCivilDate: DateTime.utc(2026, 1, 2),
        sourceDatePrecision: LedgerEntryDatePrecision.instant,
        capturedAt: DateTime.utc(2026, 1, 5),
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.statement),
      ),
    );
    expect(findPossibleStatementDuplicates([item], [_entry('match', 'account', -100)], 'account'),
        {'instant': {'match'}});
  });
}
