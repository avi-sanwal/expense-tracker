import '../models/app_preferences.dart';
import '../models/ledger_entry.dart';
import '../modules/merchant/merchant_details_actions.dart';

final class LocalSuggestionEligibility {
  LocalSuggestionEligibility({
    required this.entry,
    required this.readCurrent,
    required this.remoteConfigured,
    required this.actions,
  });

  final LedgerEntry entry;
  final Future<MerchantTransactionSnapshot?> Function() readCurrent;
  final bool remoteConfigured;
  final MerchantDetailsActions? Function() actions;
  MerchantTransactionSnapshot? _baseline;
  MerchantLookupEvidence? _noLiveResult;

  void recordOutcome(MerchantDetailsLookupOutcome outcome) {
    _noLiveResult = outcome.status == MerchantDetailsLookupStatus.noUsableResult
        ? outcome.evidence : null;
  }

  Future<bool> allowsSuggestion() async {
    final current = await readCurrent();
    return allowsSnapshot(current);
  }

  bool allowsSnapshot(MerchantTransactionSnapshot? current) {
    if (current == null) return false;
    if (current.entry.categoryNeedsReview) return false;
    _baseline ??= (
      entry: entry,
      approvedRules: current.approvedRules,
      preferences: current.preferences,
      sourceMcc: current.sourceMcc,
    );
    if (!sameLookupEvidence(_baseline!, current)) return false;
    if (current.preferences.merchantLookupChoice != MerchantChoice.allow ||
        !remoteConfigured) return true;
    final policy = actions();
    if (policy == null) return false;
    if (!policy.canOfferLookup(current.entry)) return true;
    return _noLiveResult?.matches(current) ?? false;
  }
}
