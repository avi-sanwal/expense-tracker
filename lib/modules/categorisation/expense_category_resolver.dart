import '../../models/ledger_category_rule.dart';
import '../../models/ledger_entry.dart';
import '../categories/mcc_category_map.dart';

enum ExpenseCategorySource { correction, scopedRule, globalRule, bundled, mcc, proposal, ambiguous, unresolved }

typedef ExpenseCategoryResolution = ({String? categoryId, String? proposalId, ExpenseCategorySource source, bool needsReview});

/// An MCC supplied by a trusted source, not inferred from transaction text.
final class TrustedSourceMcc {
  TrustedSourceMcc(this.value) {
    if (!RegExp(r'^[0-9]{4}$').hasMatch(value)) {
      throw ArgumentError('Invalid source MCC.');
    }
  }
  final String value;
}

ExpenseCategoryResolution resolveExpenseCategory({
  required LedgerEntryTreatment? treatment,
  required String? selectedCategoryId,
  required String? merchantKey,
  required String? accountId,
  required Iterable<LedgerCategoryRule> approvedRules,
  required Iterable<String> applicableBundledCategoryIds,
  required TrustedSourceMcc? sourceMcc,
  required MccCategoryMap mccMap,
  String? unverifiedSuggestionId,
}) {
  if (treatment != LedgerEntryTreatment.expense) {
    return (categoryId: null, proposalId: null, source: ExpenseCategorySource.unresolved, needsReview: false);
  }
  if (selectedCategoryId != null) {
    return (categoryId: selectedCategoryId, proposalId: null, source: ExpenseCategorySource.correction, needsReview: false);
  }
  final normalized = _observedRuleKey(merchantKey);
  if (normalized != null) {
    final rules = approvedRules.where((rule) => rule.key == normalized).toList();
    for (final scope in [if (accountId != null) accountId, null]) {
      final matches = rules.where((rule) => rule.accountId == scope).toList();
      if (matches.length > 1) throw StateError('Conflicting approved category rules.');
      if (matches.isNotEmpty) {
        return (categoryId: matches.single.categoryId, proposalId: null,
          source: scope == null ? ExpenseCategorySource.globalRule : ExpenseCategorySource.scopedRule,
          needsReview: false);
      }
    }
  }
  final hits = applicableBundledCategoryIds.toSet();
  if (hits.length > 1) {
    return (categoryId: null, proposalId: null, source: ExpenseCategorySource.ambiguous, needsReview: true);
  }
  if (hits.length == 1) {
    return (categoryId: hits.single, proposalId: null, source: ExpenseCategorySource.bundled, needsReview: false);
  }
  if (sourceMcc != null) {
    final category = mccMap.categoryUuidFor(sourceMcc.value);
    if (category != null) {
      return (categoryId: category, proposalId: null, source: ExpenseCategorySource.mcc, needsReview: false);
    }
  }
  if (unverifiedSuggestionId != null) {
    return (categoryId: null, proposalId: unverifiedSuggestionId, source: ExpenseCategorySource.proposal, needsReview: true);
  }
  return (categoryId: null, proposalId: null, source: ExpenseCategorySource.unresolved, needsReview: true);
}

String? _observedRuleKey(String? value) {
  if (value == null || value.length > 256 || value.trim().isEmpty) return null;
  try {
    return LedgerCategoryRule.normalizeKey(value);
  } on ArgumentError {
    return null;
  }
}
