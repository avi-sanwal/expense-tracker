import 'dart:io';

import 'package:expense_log_app/models/account_identity.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:expense_log_app/modules/ingestion/alert_parser.dart';
import 'package:expense_log_app/modules/ingestion/ledger_intake.dart';
import 'package:expense_log_app/modules/ingestion/statement_importer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUpAll(() {
    final rules = File('assets/rules/categorisation_rules.json').readAsStringSync();
    HeuristicCategoriser.loadFromJsonString(rules);
  });

  test('manual entry uses explicit direction and user treatment', () {
    final entry = manualLedgerEntry(
      id: 'opaque', amountPaise: 125, direction: LedgerIntakeDirection.debit,
      sourceDate: DateTime.utc(2026, 1, 1),
      sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
      capturedAt: DateTime.utc(2026, 1, 2), merchantLabel: 'Cafe 12345678',
      treatment: LedgerEntryTreatment.expense,
    );
    expect(entry.id, 'opaque');
    expect(entry.observation.amount!.minorUnits, -125);
    expect(entry.observation.sourceDate, DateTime.utc(2026, 1, 1));
    expect(entry.observation.capturedAt, DateTime.utc(2026, 1, 2));
    expect(entry.observation.merchantLabel, isNull);
    expect(entry.needsReview, isFalse);
  });

  test('merchant labels preserve Unicode and brand digits and drop unsafe numbers', () {
    LedgerEntry entry(String label) => manualLedgerEntry(
      id: 'id', amountPaise: 100, direction: LedgerIntakeDirection.debit,
      sourceDate: DateTime.utc(2026),
      sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
      capturedAt: DateTime.utc(2026), merchantLabel: label,
    );
    expect(entry('7-Eleven Café\u0000').observation.merchantLabel, '7-Eleven Café');
    expect(entry('Shop 1234 5678 9012').observation.merchantLabel, isNull);
    expect(entry('Shop 12345').observation.merchantLabel, isNull);
    for (final label in ['Shop １２３４５６', 'Shop 1234\u00a05678', 'Shop 1234..--5678']) {
      expect(entry(label).observation.merchantLabel, isNull);
    }
  });

  test('manual entry rejects invalid identity and non-positive amount', () {
    LedgerEntry entry(String id, int amount) => manualLedgerEntry(
      id: id, amountPaise: amount, direction: LedgerIntakeDirection.credit,
      sourceDate: DateTime.utc(2026),
      sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
      capturedAt: DateTime.utc(2026),
    );
    expect(() => entry(' ', 1), throwsArgumentError);
    expect(() => entry('id', 0), throwsArgumentError);
    expect(() => entry('id', -1), throwsArgumentError);
  });

  test('statement instant and unique source suffix remain separate from decisions', () {
    final evidence = StatementEvidence.fromMappedFields(
      date: '2026-01-01T00:30:00+05:30', debit: '', credit: '1.20',
      hasDistinctCreditColumn: true, debitColumnIsExplicit: true, currency: 'INR',
    );
    final result = statementLedgerEntry(
      id: 'statement', evidence: evidence, capturedAt: DateTime.utc(2026, 1, 2),
      identifiedAccountSuffix: '0042', accounts: [
        Account(id: 'account', type: AccountType.bankSavings, currency: 'INR', suffix: '0042'),
      ],
    );
    expect(result.entry.observation.amount!.minorUnits, 120);
    expect(result.entry.observation.sourceDate, DateTime.utc(2025, 12, 31, 19));
    expect(result.entry.observation.sourceCivilDate, DateTime.utc(2026, 1, 1));
    expect(result.entry.observation.sourceDatePrecision, LedgerEntryDatePrecision.instant);
    expect(result.entry.observation.capturedAt, DateTime.utc(2026, 1, 2));
    expect(result.accountResolution.accountId, 'account');
    expect(result.entry.userSelectedAccountId, isNull);
    expect(result.entry.userSelectedTreatment, isNull);
    expect(result.entry.needsReview, isTrue);
    expect(result.entry.observation.provenance.sourceReference, isNull);
  });

  test('ambiguous suffix and uncertain statement amount stay unassigned and reviewable', () {
    final evidence = StatementEvidence.fromMappedFields(
      date: '2024-02-29', debit: '1', credit: '2',
      hasDistinctCreditColumn: true, debitColumnIsExplicit: true, currency: 'INR',
    );
    final result = statementLedgerEntry(id: 's', evidence: evidence,
      identifiedAccountSuffix: '0042', accounts: [
        Account(id: 'a', type: AccountType.wallet, currency: 'INR', suffix: '0042'),
        Account(id: 'b', type: AccountType.creditCard, currency: 'INR', suffix: '0042'),
      ]);
    expect(result.entry.observation.amount, isNull);
    expect(result.entry.observation.sourceDate, DateTime.utc(2024, 2, 29));
    expect(result.entry.observation.sourceCivilDate, isNull);
    expect(result.accountResolution.status, AccountSuffixMatchStatus.ambiguous);
    expect(result.accountResolution.accountId, isNull);
    expect(result.entry.needsReview, isTrue);
  });

  test('alert receipt time is capture time, not an invented source date', () {
    final alert = AlertParser.parseText('Rs. 500 paid at SHOP 123456789')!;
    final result = alertLedgerEntry(id: 'alert', alert: alert);
    expect(result.entry.observation.amount, isNull);
    expect(result.entry.observation.sourceDate, isNull);
    expect(result.entry.observation.capturedAt, alert.timestamp);
    expect(result.entry.needsReview, isTrue);
    expect(result.accountResolution.status, AccountSuffixMatchStatus.missing);
    expect(result.entry.observation.merchantLabel, isNot(contains('123456789')));
  });

  test('unsupported date and unknown currency are not manufactured', () {
    final evidence = StatementEvidence.fromMappedFields(
      date: '2024-02-29T12:30:00', debit: '1', credit: '',
      hasDistinctCreditColumn: true, debitColumnIsExplicit: true,
    );
    final entry = statementLedgerEntry(id: 's', evidence: evidence).entry;
    expect(entry.observation.amount, isNull);
    expect(entry.observation.sourceDate, isNull);
    expect(entry.observation.sourceDatePrecision, isNull);
    expect(entry.needsReview, isTrue);
  });

  test('alert credit and debit signs follow explicit source evidence', () {
    for (final pair in [
      ('Rs. 1.20 has been debited to SHOP', -120),
      ('Rs. 1.20 has been credited to SHOP', 120),
    ]) {
      final result = alertLedgerEntry(id: 'alert', alert: AlertParser.parseText(pair.$1)!);
      expect(result.entry.observation.amount!.minorUnits, pair.$2);
      expect(result.entry.needsReview, isTrue);
    }
  });
}
