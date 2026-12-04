/// The source from which an observed entry was captured.
enum LedgerEntrySource { manual, notification, pastedAlert, statement, restore }

/// A user's treatment of an observed movement for reporting.
enum LedgerEntryTreatment {
  expense,
  income,
  transfer,
  refund,
  cashback,
  ignored,
}

/// Whether a source date represents a calendar date or a specific instant.
enum LedgerEntryDatePrecision { calendarDate, instant }

enum LedgerReferenceKind { impsRrn }

/// A signed amount stored as integer minor units with explicit currency scale.
final class MinorUnitMoney {
  const MinorUnitMoney._({
    required this.minorUnits,
    required this.currencyCode,
    required this.currencyPrecision,
  });

  factory MinorUnitMoney({
    required int minorUnits,
    required String currencyCode,
    required int currencyPrecision,
  }) {
    if (currencyCode.length != 3 ||
        currencyCode.codeUnits.any((unit) => unit < 0x41 || unit > 0x5a)) {
      throw ArgumentError.value(
        currencyCode,
        'currencyCode',
        'Must be a three-letter uppercase currency code.',
      );
    }
    if (currencyPrecision < 0 || currencyPrecision > 4) {
      throw ArgumentError.value(
        currencyPrecision,
        'currencyPrecision',
        'Must be between 0 and 4 for v1.',
      );
    }

    return MinorUnitMoney._(
      minorUnits: minorUnits,
      currencyCode: currencyCode,
      currencyPrecision: currencyPrecision,
    );
  }

  final int minorUnits;
  final String currencyCode;
  final int currencyPrecision;
}

/// Source kind and an optional source-provided reference for an observation.
final class LedgerEntryProvenance {
  const LedgerEntryProvenance({
    required this.source,
    this.sourceReference,
    this.sourceReferenceKind,
  });

  final LedgerEntrySource source;
  final String? sourceReference;
  final LedgerReferenceKind? sourceReferenceKind;
}

/// The captured facts about a movement, before user classification choices.
final class LedgerEntryObservation {
  LedgerEntryObservation({
    this.amount,
    this.sourceDate,
    this.sourceDatePrecision,
    this.sourceCivilDate,
    required this.provenance,
    this.capturedAt,
    this.merchantLabel,
  }) {
    if ((sourceDate == null) != (sourceDatePrecision == null)) {
      throw ArgumentError('Source date and precision must be supplied together.');
    }
    if (sourceCivilDate != null && sourceDatePrecision != LedgerEntryDatePrecision.instant) {
      throw ArgumentError('A separate source civil date requires an instant.');
    }
  }

  final MinorUnitMoney? amount;
  final DateTime? sourceDate;
  final LedgerEntryDatePrecision? sourceDatePrecision;
  final DateTime? sourceCivilDate;
  final LedgerEntryProvenance provenance;
  final DateTime? capturedAt;
  final String? merchantLabel;
}

/// An observed movement and any choices a user has made about how to treat it.
final class LedgerEntry {
  const LedgerEntry({
    required this.id,
    required this.observation,
    this.userSelectedAccountId,
    this.userSelectedTreatment,
    this.userSelectedCategoryId,
    this.automaticCategoryId,
    bool? hasCategoryOverride,
    this.categoryNeedsReview = false,
    this.needsReview = false,
    this.possibleDuplicate = false,
    this.confirmedAmount,
    this.confirmedReportDate,
  }) : hasCategoryOverride = hasCategoryOverride ?? (userSelectedCategoryId != null);

  final String id;
  final LedgerEntryObservation observation;
  final String? userSelectedAccountId;
  final LedgerEntryTreatment? userSelectedTreatment;
  final String? userSelectedCategoryId;
  final String? automaticCategoryId;
  final bool hasCategoryOverride;
  final bool categoryNeedsReview;
  String? get effectiveCategoryId =>
      hasCategoryOverride ? userSelectedCategoryId : automaticCategoryId;
  final bool needsReview;
  final bool possibleDuplicate;
  final MinorUnitMoney? confirmedAmount;
  final DateTime? confirmedReportDate;
}
