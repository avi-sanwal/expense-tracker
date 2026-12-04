import '../../models/ledger_category_rule.dart';
import '../../models/ledger_entry.dart';
import '../categories/mcc_category_map.dart';
import 'bundled_merchant_catalog.dart';
import 'expense_category_resolver.dart';
import 'merchant_live_lookup.dart';

enum ExpenseCategoryReviewReason {
  ambiguousLocalEvidence,
  unknownVerifiedCategory,
  unknownLiveCategory,
  savedProposal,
  unresolved,
}

typedef ExpenseMerchantLookup = Future<MerchantLookupResult> Function(
  BundledMerchantMatch match, {
  required bool optedIn,
});

final class ExpenseCategoryDecision {
  const ExpenseCategoryDecision._({
    this.categoryId,
    this.localSource,
    this.liveStatus,
    this.proposalId,
    this.reviewReason,
  });

  final String? categoryId;
  final ExpenseCategorySource? localSource;
  final MerchantMappingStatus? liveStatus;
  final String? proposalId;
  final ExpenseCategoryReviewReason? reviewReason;

  bool get needsReview => reviewReason != null;
}

/// Uses local evidence before optional live assistance.
///
/// [lookupAllowed] is a caller's admission decision for an eligible single
/// transaction and merchant. Imports, scans, and history batches must pass false.
Future<ExpenseCategoryDecision> resolveExpenseCategoryWithMerchant({
  required LedgerEntryTreatment? treatment,
  required String? merchantKey,
  String? selectedCategoryId,
  String? accountId,
  Iterable<LedgerCategoryRule> approvedRules = const [],
  Iterable<String> applicableBundledCategoryIds = const [],
  BundledMerchantCatalog? merchantCatalog,
  TrustedSourceMcc? sourceMcc,
  MccCategoryMap? mccMap,
  bool lookupOptedIn = false,
  bool lookupAllowed = false,
  ExpenseMerchantLookup? lookup,
  String? savedProposalId,
}) async {
  if (treatment != LedgerEntryTreatment.expense) {
    return const ExpenseCategoryDecision._(
      localSource: ExpenseCategorySource.unresolved,
    );
  }

  final merchant = merchantKey == null ? null : merchantCatalog?.matchAlias(merchantKey);
  final unknownVerifiedCategory = merchant?.needsCategoryReview ?? false;
  final verifiedCategory = merchant?.verifiedCategoryId;
  final local = resolveExpenseCategory(
    treatment: treatment,
    selectedCategoryId: selectedCategoryId,
    merchantKey: merchantKey,
    accountId: accountId,
    approvedRules: approvedRules,
    applicableBundledCategoryIds: [
      ...applicableBundledCategoryIds,
      if (verifiedCategory != null) verifiedCategory,
    ],
    sourceMcc: mccMap == null ? null : sourceMcc,
    mccMap: mccMap,
  );

  final hasExplicitDecision = switch (local.source) {
    ExpenseCategorySource.correction ||
    ExpenseCategorySource.scopedRule ||
    ExpenseCategorySource.globalRule => true,
    _ => false,
  };
  if (unknownVerifiedCategory && !hasExplicitDecision &&
      local.source != ExpenseCategorySource.ambiguous) {
    return ExpenseCategoryDecision._(
      categoryId: local.categoryId,
      localSource: local.source,
      proposalId: local.categoryId == null ? savedProposalId : null,
      reviewReason: ExpenseCategoryReviewReason.unknownVerifiedCategory,
    );
  }

  if (local.source != ExpenseCategorySource.unresolved) {
    return ExpenseCategoryDecision._(
      categoryId: local.categoryId,
      localSource: local.source,
      reviewReason: local.source == ExpenseCategorySource.ambiguous
          ? ExpenseCategoryReviewReason.ambiguousLocalEvidence
          : null,
    );
  }

  if (mccMap != null && lookupOptedIn && lookupAllowed && lookup != null && merchant != null &&
      merchant.mode == MerchantCategoryMode.single) {
    final result = await lookup(merchant, optedIn: true);
    if (result.status == MerchantLookupStatus.unknownCategory) {
      return ExpenseCategoryDecision._(
        localSource: local.source,
        reviewReason: ExpenseCategoryReviewReason.unknownLiveCategory,
      );
    }
    if (result.status == MerchantLookupStatus.found && result.categoryId != null &&
        result.mappingStatus != null) {
      return ExpenseCategoryDecision._(
        categoryId: result.categoryId,
        liveStatus: result.mappingStatus,
      );
    }
  }

  return ExpenseCategoryDecision._(
    localSource: local.source,
    proposalId: savedProposalId,
    reviewReason: savedProposalId == null
        ? ExpenseCategoryReviewReason.unresolved
        : ExpenseCategoryReviewReason.savedProposal,
  );
}
