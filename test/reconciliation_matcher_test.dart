import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/reconciliation/reconciliation_matcher.dart';
import 'package:flutter_test/flutter_test.dart';

ReconciliationEvidence evidence(
  String id,
  String? account,
  int amount, {
  String currency = 'INR',
  int precision = 2,
  String? reference = 'sample-ref',
  String namespace = 'bank-network',
  bool transaction = false,
  bool both = false,
  bool reliableDate = true,
  DateTime? date,
  LedgerEntryDatePrecision datePrecision = LedgerEntryDatePrecision.calendarDate,
  LedgerEntryTreatment? treatment,
}) => ReconciliationEvidence(
  entry: LedgerEntry(
    id: id,
    userSelectedAccountId: account,
    userSelectedTreatment: treatment,
    observation: LedgerEntryObservation(
      amount: MinorUnitMoney(
        minorUnits: amount, currencyCode: currency, currencyPrecision: precision,
      ),
      sourceDate: date ?? DateTime.utc(2026, 1, 2),
      sourceDatePrecision: datePrecision,
      provenance: const LedgerEntryProvenance(source: LedgerEntrySource.statement),
    ),
  ),
  sourceDateIsReliable: reliableDate,
  transactionReference: reference == null || (!transaction && !both)
      ? null
      : ReconciliationReference(namespace: namespace, value: reference),
  transferReference: reference == null || (transaction && !both)
      ? null
      : ReconciliationReference(namespace: namespace, value: reference),
);

void main() {
  test('missing amount or event date cannot confirm a match', () {
    final reference = ReconciliationReference(namespace: 'bank-network', value: 'sample-ref');
    ReconciliationEvidence incomplete(String id, {MinorUnitMoney? amount, DateTime? date}) =>
        ReconciliationEvidence(
          entry: LedgerEntry(id: id, userSelectedAccountId: 'bank',
            observation: LedgerEntryObservation(
              amount: amount,
              sourceDate: date,
              sourceDatePrecision: date == null ? null : LedgerEntryDatePrecision.calendarDate,
              capturedAt: DateTime.utc(2026, 1, 2),
              provenance: const LedgerEntryProvenance(source: LedgerEntrySource.notification),
            )),
          sourceDateIsReliable: true,
          transactionReference: reference,
          transferReference: reference,
        );
    final existing = evidence('existing', 'bank', -100, transaction: true);
    expect(findDuplicateCandidates([existing, incomplete('missing-amount', date: DateTime.utc(2026, 1, 2))]), isEmpty);
    expect(findDuplicateCandidates([existing, incomplete('missing-date', amount: MinorUnitMoney(
      minorUnits: -100, currencyCode: 'INR', currencyPrecision: 2))]), isEmpty);
    expect(findTransferCandidates([evidence('credit', 'wallet', 100), incomplete('missing')]), isEmpty);
  });
  test('an observed transfer leg can also match a duplicate observation', () {
    final debit = evidence('debit', 'bank', -100, both: true);
    final duplicate = evidence('alert', 'bank', -100, transaction: true);
    final credit = evidence('credit', 'wallet', 100);
    expect(findDuplicateCandidates([debit, duplicate, credit]), {
      'debit': 'alert', 'alert': 'debit',
    });
    expect(findTransferCandidates([debit, credit]), {
      'debit': 'credit', 'credit': 'debit',
    });
    expect(findTransferCandidates([duplicate, credit]), isEmpty);
    expect(findDuplicateCandidates([debit, credit]), isEmpty);
  });

  test('same movement needs account, money, date and transaction reference', () {
    final original = evidence('one', 'bank', -100,
        transaction: true);
    final copy = evidence('two', 'bank', -100,
        transaction: true);
    expect(findDuplicateCandidates([original, copy]), {'one': 'two', 'two': 'one'});
    expect(findDuplicateCandidates([original, evidence('x', null, -100,
        transaction: true)]), isEmpty);
    expect(findDuplicateCandidates([original, evidence('x', 'bank', 100,
        transaction: true)]), isEmpty);
    expect(findDuplicateCandidates([original, evidence('x', 'bank', -100,
        transaction: true, reliableDate: false)]), isEmpty);
    expect(findDuplicateCandidates([original, evidence('x', 'bank', -100,
        transaction: true, reference: null)]), isEmpty);
  });

  test('transfer legs need matching scoped reference and compatible source day', () {
    final debit = evidence('debit', 'bank', -500, currency: 'USD');
    final credit = evidence('credit', 'cash', 500, currency: 'USD');
    expect(findTransferCandidates([debit, credit]), {'debit': 'credit', 'credit': 'debit'});
    expect(findDuplicateCandidates([debit, credit]), isEmpty);
    expect(findTransferCandidates([debit, evidence('x', 'cash', 500,
        currency: 'USD', namespace: 'another-network')]), isEmpty);
    expect(findTransferCandidates([debit, evidence('x', 'cash', 500,
        currency: 'USD', date: DateTime.utc(2026, 1, 3))]), isEmpty);
    expect(findTransferCandidates([debit, evidence('x', 'cash', 500,
        currency: 'USD', reliableDate: false)]), isEmpty);
    expect(findTransferCandidates([debit, evidence('x', 'cash', 500,
        currency: 'USD', reference: null)]), isEmpty);
    expect(findTransferCandidates([debit, evidence('x', 'cash', 500,
        currency: 'USD', datePrecision: LedgerEntryDatePrecision.instant)]), isEmpty);
  });

  test('currencies, scales, directions and account identities must agree', () {
    final debit = evidence('debit', 'bank', -100);
    for (final candidate in [
      evidence('same-account', 'bank', 100),
      evidence('currency', 'wallet', 100, currency: 'USD'),
      evidence('scale', 'wallet', 100, precision: 3),
      evidence('direction', 'wallet', -100),
      evidence('zero', 'wallet', 0),
      evidence('unknown', null, 100),
      evidence('refund', 'wallet', 100, treatment: LedgerEntryTreatment.refund),
      evidence('cashback', 'wallet', 100, treatment: LedgerEntryTreatment.cashback),
      evidence('ignored', 'wallet', 100, treatment: LedgerEntryTreatment.ignored),
      evidence('expense', 'wallet', 100, treatment: LedgerEntryTreatment.expense),
      evidence('income', 'wallet', 100, treatment: LedgerEntryTreatment.income),
    ]) {
      expect(findTransferCandidates([debit, candidate]), isEmpty);
    }
  });

  test('ambiguous candidates do not create non-reciprocal matches', () {
    final debit = evidence('debit', 'bank', -100);
    final first = evidence('first', 'cash', 100);
    final second = evidence('second', 'card', 100);
    expect(findTransferCandidates([debit, first, second]), isEmpty);
    final anotherDebit = evidence('other', 'bank', -100,
        transaction: true);
    final third = evidence('third', 'bank', -100,
        transaction: true);
    final fourth = evidence('fourth', 'bank', -100,
        transaction: true);
    expect(findDuplicateCandidates([anotherDebit, third, fourth]), isEmpty);
  });

  test('rejects duplicate observation IDs and avoids minimum integer overflow', () {
    expect(() => findTransferCandidates([
      evidence('same', 'bank', -1), evidence('same', 'cash', 1),
    ]), throwsArgumentError);
    expect(findTransferCandidates([
      evidence('one', 'bank', -9223372036854775807 - 1),
      evidence('two', 'cash', 9223372036854775807),
    ]), isEmpty);
  });

  test('unrelated and unreferenced observations do not change a unique pair', () {
    final observations = <ReconciliationEvidence>[
      evidence('debit', 'bank', -100),
      evidence('credit', 'wallet', 100),
      for (var i = 0; i < 1000; i++)
        evidence('unrelated-$i', 'other', 100, reference: 'reference-$i'),
      for (var i = 0; i < 1000; i++)
        evidence('unreferenced-$i', 'other', 100, reference: null),
    ];
    expect(findTransferCandidates(observations), {
      'debit': 'credit',
      'credit': 'debit',
    });
    expect(() => findTransferCandidates([
      ...observations,
      evidence('unreferenced-1', 'other', 100, reference: null),
    ]), throwsArgumentError);
  });
}
