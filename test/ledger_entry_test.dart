import 'package:flutter_test/flutter_test.dart';
import 'package:expense_log_app/models/ledger_entry.dart';

void main() {
  group('MinorUnitMoney', () {
    test('preserves signed minor units with explicit currency precision', () {
      final money = MinorUnitMoney(
        minorUnits: -12345,
        currencyCode: 'KWD',
        currencyPrecision: 3,
      );

      expect(money.minorUnits, -12345);
      expect(money.currencyCode, 'KWD');
      expect(money.currencyPrecision, 3);
    });

    test('accepts currency precision from zero through four', () {
      for (final precision in [0, 4]) {
        final money = MinorUnitMoney(
          minorUnits: 100,
          currencyCode: 'USD',
          currencyPrecision: precision,
        );

        expect(money.currencyPrecision, precision);
      }
    });

    test('rejects a currency code that is not three uppercase letters', () {
      expect(
        () => MinorUnitMoney(
          minorUnits: 100,
          currencyCode: 'usd',
          currencyPrecision: 2,
        ),
        throwsArgumentError,
      );
    });

    test('rejects negative currency precision', () {
      expect(
        () => MinorUnitMoney(
          minorUnits: 100,
          currencyCode: 'USD',
          currencyPrecision: -1,
        ),
        throwsArgumentError,
      );
    });

    test('rejects currency precision above four', () {
      expect(
        () => MinorUnitMoney(
          minorUnits: 100,
          currencyCode: 'USD',
          currencyPrecision: 5,
        ),
        throwsArgumentError,
      );
    });

    test('rejects non-ASCII currency letters', () {
      expect(
        () => MinorUnitMoney(
          minorUnits: 100,
          currencyCode: 'ÅBC',
          currencyPrecision: 2,
        ),
        throwsArgumentError,
      );
    });

    test('rejects a trailing line break in the currency code', () {
      expect(
        () => MinorUnitMoney(
          minorUnits: 100,
          currencyCode: 'USD\n',
          currencyPrecision: 2,
        ),
        throwsArgumentError,
      );
    });
  });

  group('LedgerEntry', () {
    test('allows capture-only evidence and rejects inconsistent source dates', () {
      final capture = DateTime.utc(2026, 1, 2, 3);
      final observation = LedgerEntryObservation(
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.notification),
        capturedAt: capture,
      );
      expect(observation.amount, isNull);
      expect(observation.sourceDate, isNull);
      expect(observation.sourceDatePrecision, isNull);
      expect(observation.capturedAt, capture);
      expect(() => LedgerEntryObservation(
        sourceDate: DateTime.utc(2026),
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.notification),
      ), throwsArgumentError);
      expect(() => LedgerEntryObservation(
        sourceDatePrecision: LedgerEntryDatePrecision.instant,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.notification),
      ), throwsArgumentError);
    });
    test('separates observation from user selections', () {
      final sourceDate = DateTime.utc(2026, 12, 1);
      final entry = LedgerEntry(
        id: 'entry-1',
        observation: LedgerEntryObservation(
          amount: MinorUnitMoney(
            minorUnits: -12345,
            currencyCode: 'KWD',
            currencyPrecision: 3,
          ),
          sourceDate: sourceDate,
          sourceDatePrecision: LedgerEntryDatePrecision.instant,
          provenance: const LedgerEntryProvenance(
            source: LedgerEntrySource.statement,
            sourceReference: 'statement-row-8',
          ),
        ),
        userSelectedAccountId: 'account-1',
        userSelectedTreatment: LedgerEntryTreatment.expense,
        userSelectedCategoryId: 'category-1',
      );

      expect(entry.observation.amount!.minorUnits, -12345);
      expect(entry.observation.amount!.currencyCode, 'KWD');
      expect(entry.observation.amount!.currencyPrecision, 3);
      expect(entry.observation.sourceDate, sourceDate);
      expect(entry.observation.sourceDate!.isUtc, isTrue);
      expect(
        entry.observation.sourceDatePrecision,
        LedgerEntryDatePrecision.instant,
      );
      expect(entry.observation.provenance.source, LedgerEntrySource.statement);
      expect(
        entry.observation.provenance.sourceReference,
        'statement-row-8',
      );
      expect(entry.userSelectedAccountId, 'account-1');
      expect(entry.userSelectedTreatment, LedgerEntryTreatment.expense);
      expect(entry.userSelectedCategoryId, 'category-1');
    });

    test('allows user selections to remain unresolved', () {
      final entry = LedgerEntry(
        id: 'entry-2',
        observation: LedgerEntryObservation(
          amount: MinorUnitMoney(
            minorUnits: 500,
            currencyCode: 'USD',
            currencyPrecision: 2,
          ),
          sourceDate: DateTime(2026, 12, 1),
          sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
          provenance: const LedgerEntryProvenance(
            source: LedgerEntrySource.notification,
          ),
        ),
      );

      expect(entry.userSelectedAccountId, isNull);
      expect(entry.userSelectedTreatment, isNull);
      expect(entry.userSelectedCategoryId, isNull);
      expect(entry.observation.sourceDate!.isUtc, isFalse);
      expect(
        entry.observation.sourceDatePrecision,
        LedgerEntryDatePrecision.calendarDate,
      );
      expect(entry.observation.provenance.sourceReference, isNull);
    });

    test('offers explicit cashback and ignored treatments', () {
      expect(LedgerEntryTreatment.cashback.name, 'cashback');
      expect(LedgerEntryTreatment.ignored.name, 'ignored');
    });
  });
}
