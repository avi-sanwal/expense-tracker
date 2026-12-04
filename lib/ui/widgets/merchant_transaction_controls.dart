import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import '../../core/local_id.dart';
import '../../models/app_preferences.dart';
import '../../models/ledger_entry.dart';
import '../../modules/categories/built_in_category_catalog.dart';
import '../../modules/categorisation/merchant_live_lookup.dart';
import '../../modules/merchant/merchant_contribution_client.dart';
import '../../modules/merchant/merchant_details_actions.dart';
import 'merchant_share_preview.dart';

final class MerchantTransactionControls extends StatefulWidget {
  const MerchantTransactionControls({
    super.key,
    required this.entry,
    required this.actions,
    required this.categories,
    required this.readSaved,
    this.contribution,
    this.blocked = false,
    this.onLookupOutcome,
    this.markUnknownCategoryForReview,
  });

  final LedgerEntry entry;
  final MerchantDetailsActions actions;
  final BuiltInCategoryCatalog categories;
  final Future<MerchantTransactionSnapshot?> Function(bool forLookup) readSaved;
  final MerchantContributionClient? contribution;
  final bool blocked;
  final ValueChanged<MerchantDetailsLookupOutcome>? onLookupOutcome;
  final Future<bool> Function(MerchantLookupEvidence)? markUnknownCategoryForReview;

  @override
  State<MerchantTransactionControls> createState() => _MerchantTransactionControlsState();
}

final class _MerchantTransactionControlsState extends State<MerchantTransactionControls> {
  bool _busy = false;
  String? _message;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy || widget.blocked) return;
    setState(() { _busy = true; _message = null; });
    try {
      await action();
    } on DatabaseException {
      _show('Could not check this saved expense. Try again.');
    } on StateError {
      _show('Could not check this saved expense. Try again.');
    } on ArgumentError {
      _show('Could not check this saved expense. Try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _show(String message) {
    if (mounted) setState(() => _message = message);
  }

  bool _matchesOpenEntry(LedgerEntry entry) =>
      entry.id == widget.entry.id &&
      entry.observation.merchantLabel == widget.entry.observation.merchantLabel;

  Future<void> _lookup() => _run(() async {
    final saved = await widget.readSaved(true);
    if (!mounted || widget.blocked) return;
    if (saved == null || !_matchesOpenEntry(saved.entry) ||
        saved.preferences.merchantLookupChoice != MerchantChoice.allow) {
      _show('Merchant lookup is unavailable for this expense.');
      return;
    }
    final outcome = await widget.actions.lookupOutcome(
      saved: saved,
      readCurrent: () async {
        if (!mounted || widget.blocked) return null;
        final current = await widget.readSaved(true);
        return mounted && !widget.blocked ? current : null;
      },
    );
    if (!mounted || widget.blocked) return;
    if (outcome.status == MerchantDetailsLookupStatus.unknownCategory) {
      widget.onLookupOutcome?.call(outcome);
      final evidence = outcome.evidence;
      final mark = widget.markUnknownCategoryForReview;
      bool marked = false;
      if (evidence != null && mark != null) {
        try {
          marked = await mark(evidence);
        } on DatabaseException {
          marked = false;
        } on StateError {
          marked = false;
        }
      }
      if (!mounted) return;
      if (!marked) {
        _show('Could not mark this expense for category review. Reopen details and try again.');
        return;
      }
      _show('Review category: this merchant category is not available in this app version. Choose a category using the Category control above.');
      return;
    }
    widget.onLookupOutcome?.call(outcome);
    final suggestion = outcome.suggestion;
    final name = suggestion == null ? null : widget.categories.categories.where(
      (category) => category.uuid.toLowerCase() == suggestion.categoryId.toLowerCase(),
    ).firstOrNull?.primaryName;
    if (name == null || suggestion == null) {
      _show('No usable live category suggestion. Keep the saved category or choose one locally.');
      return;
    }
    final status = suggestion.status == MerchantMappingStatus.verified ? 'verified' : 'accepted';
    _show('Suggested category: $name ($status merchant mapping)');
  });

  Future<void> _share() => _run(() async {
    final client = widget.contribution;
    final saved = await widget.readSaved(false);
    if (!mounted || widget.blocked) return;
    final candidate = saved == null || !_matchesOpenEntry(saved.entry)
        ? null : widget.actions.shareCandidate(
      entry: saved.entry, preferences: saved.preferences,
    );
    if (client == null || candidate == null) {
      _show('Sharing is unavailable for this expense.');
      return;
    }
    final outcome = await showMerchantSharePreview(
      context,
      client: client,
      categories: widget.categories,
      match: candidate.merchant,
      categoryId: candidate.categoryId,
      requestId: newLocalId(),
      available: true,
      readSharingChoice: () async {
        final current = await widget.readSaved(false);
        if (!mounted || widget.blocked || current == null ||
            !_matchesOpenEntry(current.entry)) return null;
        final rechecked = widget.actions.shareCandidate(
          entry: current.entry, preferences: current.preferences,
        );
        return rechecked?.merchant.merchantId == candidate.merchant.merchantId &&
                rechecked?.categoryId == candidate.categoryId
            ? current.preferences.merchantShareChoice
            : null;
      },
    );
    if (outcome == MerchantSharePreviewOutcome.unavailable) {
      _show('Sharing is unavailable for this expense.');
    }
  });

  @override
  Widget build(BuildContext context) {
    final lookup = widget.actions.canOfferLookup(widget.entry);
    final share = widget.contribution != null && widget.actions.canOfferShare(widget.entry);
    if (!lookup && !share) return const SizedBox.shrink();
    final disabled = widget.blocked || _busy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (lookup)
          OutlinedButton(
            onPressed: disabled ? null : _lookup,
            child: const Text('Look up merchant category'),
          ),
        if (share)
          OutlinedButton(
            onPressed: disabled ? null : _share,
            child: const Text('Preview merchant correction'),
          ),
        if (!widget.blocked)
          if (_message case final message?)
            Semantics(liveRegion: true, child: Text(message)),
      ],
    );
  }
}
