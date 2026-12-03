import '../../models/account_identity.dart';
import '../../core/privacy/metadata.dart';
import '../../models/ledger_entry.dart';
import 'alert_parser.dart';
import 'statement_importer.dart';

enum LedgerIntakeDirection { debit, credit }

/// Account matches are source hints, not user-selected account decisions.
class LedgerIntakeResult {
  const LedgerIntakeResult({required this.entry, required this.accountResolution});

  final LedgerEntry entry;
  final AccountSuffixResolution accountResolution;
}

/// The caller supplies a merchant label, not statement narration or alert text.
String? _safeLabel(String? label) {
  if (label == null) return null;
  final safe = label.replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f]'), '').trim();
  if (containsExternalNumber(safe)) return null;
  return safe.isEmpty ? null : safe;
}

void _validateId(String id) {
  if (id.trim().isEmpty) throw ArgumentError('Entry ID must not be empty.');
}

MinorUnitMoney _inr(int signedPaise) => MinorUnitMoney(
  minorUnits: signedPaise,
  currencyCode: 'INR',
  currencyPrecision: 2,
);

LedgerEntry manualLedgerEntry({
  required String id,
  required int amountPaise,
  required LedgerIntakeDirection direction,
  required DateTime sourceDate,
  required LedgerEntryDatePrecision sourceDatePrecision,
  required DateTime capturedAt,
  String? merchantLabel,
  String? selectedAccountId,
  LedgerEntryTreatment? treatment,
  String? categoryId,
  String? automaticCategoryId,
  bool? hasCategoryOverride,
}) {
  _validateId(id);
  if (amountPaise <= 0 || amountPaise > 0x7fffffffffffffff) {
    throw ArgumentError('Amount must be positive and fit in signed 64-bit paise.');
  }
  return LedgerEntry(
    id: id,
    observation: LedgerEntryObservation(
      amount: _inr(direction == LedgerIntakeDirection.debit ? -amountPaise : amountPaise),
      sourceDate: sourceDate,
      sourceDatePrecision: sourceDatePrecision,
      capturedAt: capturedAt,
      merchantLabel: _safeLabel(merchantLabel),
      provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual),
    ),
    userSelectedAccountId: selectedAccountId,
    userSelectedTreatment: treatment,
    userSelectedCategoryId: categoryId,
    automaticCategoryId: automaticCategoryId,
    hasCategoryOverride: hasCategoryOverride,
    needsReview: treatment == null,
  );
}

LedgerIntakeResult statementLedgerEntry({
  required String id,
  required StatementEvidence evidence,
  DateTime? capturedAt,
  String? merchantLabel,
  String? identifiedAccountSuffix,
  Iterable<Account> accounts = const [],
  Iterable<PaymentInstrument> instruments = const [],
}) {
  _validateId(id);
  final value = evidence.amountMinorUnits;
  final amount = value != null && evidence.currency == 'INR' &&
      ((value < 0 && evidence.direction == StatementDirection.debit) ||
       (value > 0 && evidence.direction == StatementDirection.credit))
      ? _inr(value) : null;
  final sourceDate = evidence.sourceDatePrecision == LedgerEntryDatePrecision.instant
      ? evidence.eventInstant : evidence.sourceDate;
  return LedgerIntakeResult(
    accountResolution: resolveAccountSuffix(identifiedAccountSuffix, accounts, instruments),
    entry: LedgerEntry(
      id: id,
      observation: LedgerEntryObservation(
        amount: amount,
        sourceDate: sourceDate,
        sourceDatePrecision: sourceDate == null ? null : evidence.sourceDatePrecision,
        sourceCivilDate: sourceDate != null && evidence.sourceDatePrecision == LedgerEntryDatePrecision.instant
            ? evidence.sourceDate : null,
        capturedAt: capturedAt,
        merchantLabel: _safeLabel(merchantLabel),
        provenance: LedgerEntryProvenance(
          source: LedgerEntrySource.statement,
          sourceReference: evidence.impsRrn,
          sourceReferenceKind: evidence.impsRrn == null ? null : LedgerReferenceKind.impsRrn,
        ),
      ),
      needsReview: true,
    ),
  );
}

LedgerIntakeResult alertLedgerEntry({
  required String id,
  required ParsedAlert alert,
  LedgerEntrySource source = LedgerEntrySource.notification,
  String? identifiedAccountSuffix,
  Iterable<Account> accounts = const [],
  Iterable<PaymentInstrument> instruments = const [],
}) {
  _validateId(id);
  if (source != LedgerEntrySource.notification &&
      source != LedgerEntrySource.pastedAlert) {
    throw ArgumentError.value(source, 'source', 'Unsupported alert source.');
  }
  final sourceAmount = alert.evidence?.exactInrAmount;
  final direction = alert.evidence?.direction;
  MinorUnitMoney? amount;
  if (sourceAmount != null && sourceAmount.currencyCode == 'INR' &&
      sourceAmount.currencyPrecision == 2 && sourceAmount.minorUnits > 0 &&
      sourceAmount.minorUnits <= 0x7fffffffffffffff && direction != null) {
    amount = _inr(direction == AlertMovementDirection.debit
        ? -sourceAmount.minorUnits : sourceAmount.minorUnits);
  }
  return LedgerIntakeResult(
    accountResolution: resolveAccountSuffix(identifiedAccountSuffix, accounts, instruments),
    entry: LedgerEntry(
      id: id,
      observation: LedgerEntryObservation(
        amount: amount,
        capturedAt: alert.timestamp,
        merchantLabel: _safeLabel(alert.merchant),
        provenance: LedgerEntryProvenance(source: source),
      ),
      needsReview: true,
    ),
  );
}
