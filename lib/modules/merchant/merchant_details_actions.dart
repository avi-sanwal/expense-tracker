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
});
typedef MerchantShareCandidate = ({
  BundledMerchantMatch merchant,
  String categoryId,
});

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
      !entry.hasCategoryOverride && entry.effectiveCategoryId == null &&
      _admittedMerchant(entry) != null;

  Future<MerchantCategorySuggestion?> lookupSuggestion({
    required LedgerEntry entry,
    required MerchantChoice? choice,
    required Iterable<LedgerCategoryRule> approvedRules,
    TrustedSourceMcc? sourceMcc,
  }) async {
    if (choice != MerchantChoice.allow || !canOfferLookup(entry)) return null;
    final decision = await resolveExpenseCategoryWithMerchant(
      treatment: entry.userSelectedTreatment,
      merchantKey: entry.observation.merchantLabel,
      accountId: entry.userSelectedAccountId,
      approvedRules: approvedRules,
      merchantCatalog: _catalog,
      sourceMcc: sourceMcc,
      mccMap: _mccMap,
      lookupOptedIn: true,
      lookupAllowed: true,
      lookup: _lookup,
    );
    final category = decision.categoryId;
    final status = decision.liveStatus;
    return category == null || status == null
        ? null
        : (categoryId: category, status: status);
  }

  bool canOfferShare(LedgerEntry entry) => _shareCandidate(entry) != null;

  MerchantShareCandidate? shareCandidate({
    required LedgerEntry entry,
    required MerchantChoice? choice,
  }) => choice == MerchantChoice.allow ? _shareCandidate(entry) : null;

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
