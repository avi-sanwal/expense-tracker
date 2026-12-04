import '../../core/privacy/metadata.dart';
import '../../models/app_preferences.dart';
import '../../models/ledger_category_rule.dart';
import '../../models/ledger_entry.dart';
import '../categories/built_in_category_catalog.dart';
import '../categories/mcc_category_map.dart';
import '../categorisation/bundled_merchant_catalog.dart';
import '../categorisation/expense_category_orchestrator.dart';
import '../categorisation/expense_category_resolver.dart';
import '../categorisation/merchant_live_lookup.dart';

typedef MerchantCategorySuggestion = ({
  String categoryId,
  MerchantMappingStatus status,
  int revision,
});
enum MerchantDetailsLookupStatus { ineligible, resolvedLocally, noUsableResult, unknownCategory, found }

typedef MerchantDetailsLookupOutcome = ({
  MerchantDetailsLookupStatus status,
  MerchantCategorySuggestion? suggestion,
  MerchantLookupEvidence? evidence,
});
typedef MerchantTransactionSnapshot = ({
  LedgerEntry entry,
  List<LedgerCategoryRule> approvedRules,
  AppPreferences preferences,
  TrustedSourceMcc? sourceMcc,
});
typedef MerchantShareCandidate = ({
  BundledMerchantMatch merchant,
  String categoryId,
});

bool sameLookupEvidence(
  MerchantTransactionSnapshot saved,
  MerchantTransactionSnapshot current,
) {
  if (_lookupSignature(saved) != _lookupSignature(current) ||
      saved.preferences.merchantLookupChoice !=
          current.preferences.merchantLookupChoice) {
    return false;
  }
  final savedRules = _ruleSignatures(saved);
  final currentRules = _ruleSignatures(current);
  return savedRules.length == currentRules.length &&
      savedRules.containsAll(currentRules);
}

final class MerchantLookupEvidence {
  MerchantLookupEvidence._(
    this._saved,
    this._actions,
    BundledMerchantMatch merchant,
  ) : _merchantSignature = _mappingSignature(merchant);

  final MerchantTransactionSnapshot _saved;
  final MerchantDetailsActions _actions;
  final Object? _merchantSignature;

  bool matches(MerchantTransactionSnapshot current) =>
      sameLookupEvidence(_saved, current) &&
      _mappingSignature(_actions._admittedMerchant(current.entry)) ==
          _merchantSignature;
}

/// Evaluates explicit actions for one saved expense. Callers supply the current
/// saved entry and consent at the action boundary.
final class MerchantDetailsActions {
  MerchantDetailsActions({
    required BundledMerchantCatalog catalog,
    required BuiltInCategoryCatalog builtInCategories,
    Set<String> networkMerchantIds = const {},
    MccCategoryMap? mccMap,
    ExpenseMerchantLookup? lookup,
  }) : _catalog = catalog,
       _publicCategories = Set.unmodifiable(
         builtInCategories.categories.map((category) => category.uuid.toLowerCase()),
       ),
       _networkMerchantIds = Set.unmodifiable(networkMerchantIds),
       _mccMap = mccMap,
       _lookup = lookup;

  final BundledMerchantCatalog _catalog;
  final Set<String> _publicCategories;
  final Set<String> _networkMerchantIds;
  final MccCategoryMap? _mccMap;
  final ExpenseMerchantLookup? _lookup;

  BundledMerchantMatch? _admittedMerchant(LedgerEntry entry) {
    final label = entry.observation.merchantLabel;
    if (entry.userSelectedTreatment != LedgerEntryTreatment.expense ||
        entry.needsReview || entry.possibleDuplicate || label == null ||
        label.contains('@') || containsExternalNumber(label)) {
      return null;
    }
    final merchant = _catalog.matchAlias(label);
    if (merchant == null || merchant.mode != MerchantCategoryMode.single ||
        !_networkMerchantIds.contains(merchant.merchantId)) {
      return null;
    }
    return merchant;
  }

  bool canOfferLookup(LedgerEntry entry) =>
      _lookup != null && _mccMap != null &&
      !entry.categoryNeedsReview &&
      !entry.hasCategoryOverride && entry.effectiveCategoryId == null &&
      _admittedMerchant(entry) != null;

  Future<MerchantCategorySuggestion?> lookupSuggestion({
    required MerchantTransactionSnapshot saved,
    required Future<MerchantTransactionSnapshot?> Function() readCurrent,
  }) async => (await lookupOutcome(saved: saved, readCurrent: readCurrent)).suggestion;

  Future<MerchantDetailsLookupOutcome> lookupOutcome({
    required MerchantTransactionSnapshot saved,
    required Future<MerchantTransactionSnapshot?> Function() readCurrent,
  }) async {
    const ineligible = (
      status: MerchantDetailsLookupStatus.ineligible,
      suggestion: null,
      evidence: null,
    );
    final entry = saved.entry;
    final lookup = _lookup;
    final merchant = _admittedMerchant(entry);
    if (merchant == null || lookup == null ||
        saved.preferences.merchantLookupChoice != MerchantChoice.allow ||
        !canOfferLookup(entry)) return ineligible;
    final frozen = (
      entry: entry,
      approvedRules: List<LedgerCategoryRule>.unmodifiable(saved.approvedRules),
      preferences: saved.preferences,
      sourceMcc: saved.sourceMcc,
    );
    final evidence = MerchantLookupEvidence._(frozen, this, merchant);
    bool stillEligible(MerchantTransactionSnapshot? current) =>
        current != null && evidence.matches(current);

    final local = await resolveExpenseCategoryWithMerchant(
      treatment: entry.userSelectedTreatment,
      merchantKey: entry.observation.merchantLabel,
      accountId: entry.userSelectedAccountId,
      approvedRules: frozen.approvedRules,
      merchantCatalog: _catalog,
      sourceMcc: saved.sourceMcc,
      mccMap: _mccMap,
    );
    if (local.reviewReason != ExpenseCategoryReviewReason.unresolved) {
      return (
        status: MerchantDetailsLookupStatus.resolvedLocally,
        suggestion: null,
        evidence: null,
      );
    }
    if (!stillEligible(await readCurrent())) return ineligible;

    final result = await lookup(merchant, optedIn: true);
    final category = result.categoryId;
    final status = result.mappingStatus;
    final revision = result.revision;
    if (!stillEligible(await readCurrent())) return ineligible;
    if (result.status == MerchantLookupStatus.unknownCategory ||
        (result.status == MerchantLookupStatus.found && category != null &&
         status != null && revision != null &&
         !_publicCategories.contains(category.toLowerCase()))) {
      return (status: MerchantDetailsLookupStatus.unknownCategory,
        suggestion: null, evidence: evidence);
    }
    if (result.status != MerchantLookupStatus.found || category == null ||
        !_publicCategories.contains(category.toLowerCase()) ||
        status == null || revision == null) {
      return (
        status: MerchantDetailsLookupStatus.noUsableResult,
        suggestion: null,
        evidence: evidence,
      );
    }
    return (
      status: MerchantDetailsLookupStatus.found,
      suggestion: (categoryId: category, status: status, revision: revision),
      evidence: evidence,
    );
  }

  bool canOfferShare(LedgerEntry entry) => _shareCandidate(entry) != null;

  MerchantShareCandidate? shareCandidate({
    required LedgerEntry entry,
    required AppPreferences preferences,
  }) => preferences.merchantShareChoice == MerchantChoice.allow
      ? _shareCandidate(entry) : null;

  MerchantShareCandidate? _shareCandidate(LedgerEntry entry) {
    final category = entry.userSelectedCategoryId?.toLowerCase();
    if (!entry.hasCategoryOverride || category == null ||
        !_publicCategories.contains(category)) {
      return null;
    }
    final merchant = _admittedMerchant(entry);
    return merchant == null ? null : (merchant: merchant, categoryId: category);
  }
}

Object? _mappingSignature(BundledMerchantMatch? merchant) => merchant == null
    ? null
    : (
        merchant.merchantId,
        merchant.digest,
        merchant.mode,
        merchant.verifiedCategoryId,
        merchant.verifiedRevision,
        merchant.needsCategoryReview,
      );

Object _lookupSignature(MerchantTransactionSnapshot snapshot) {
  final entry = snapshot.entry;
  final amount = entry.confirmedAmount ?? entry.observation.amount;
  return (
    id: entry.id,
    treatment: entry.userSelectedTreatment,
    reviewed: !entry.needsReview,
    possibleDuplicate: entry.possibleDuplicate,
    categoryNeedsReview: entry.categoryNeedsReview,
    categoryOverride: entry.hasCategoryOverride,
    category: entry.effectiveCategoryId,
    label: entry.observation.merchantLabel,
    account: entry.userSelectedAccountId,
    minorUnits: amount?.minorUnits,
    currency: amount?.currencyCode,
    precision: amount?.currencyPrecision,
    sourceDate: entry.observation.sourceDate,
    reportDate: entry.confirmedReportDate,
    sourceMcc: snapshot.sourceMcc?.value,
  );
}

typedef _RuleSignature = (String, String?, String, LedgerCategoryRuleOrigin);

Set<_RuleSignature> _ruleSignatures(MerchantTransactionSnapshot snapshot) {
  final label = snapshot.entry.observation.merchantLabel;
  if (label == null || label.length > 256) return const {};
  final String key;
  try {
    key = LedgerCategoryRule.normalizeKey(label);
  } on ArgumentError {
    return const {};
  }
  return {
    for (final rule in snapshot.approvedRules)
      if (rule.key == key &&
          (rule.accountId == null || rule.accountId == snapshot.entry.userSelectedAccountId))
        (rule.key, rule.accountId, rule.categoryId, rule.origin),
  };
}
